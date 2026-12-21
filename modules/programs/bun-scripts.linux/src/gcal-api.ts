#! bun
import meow from 'meow';
import { z } from 'zod';
import { exit, helpFlag, rejectLeadingUnknownFlags } from './utils/cli';
import { gwsJson } from './utils/gws';

/** Default max chars of description in output; use -F to disable. */
const DESC_MAX = 2000;
const MAX_CAP = 250;
const SYSTEM_TZ = Intl.DateTimeFormat().resolvedOptions().timeZone;
let tz = SYSTEM_TZ;
const DAY_MS = 86_400_000;

const whenSchema = z.object({
	date: z.string().optional(),
	dateTime: z.string().optional()
});
const eventSchema = z.object({
	id: z.string(),
	summary: z.string().optional(),
	description: z.string().optional(),
	location: z.string().optional(),
	status: z.string().optional(),
	start: whenSchema.optional(),
	end: whenSchema.optional(),
	recurringEventId: z.string().optional(),
	recurrence: z.array(z.string()).optional(),
	hangoutLink: z.string().optional(),
	attendees: z
		.array(
			z.object({
				email: z.string().optional(),
				responseStatus: z.string().optional(),
				self: z.boolean().optional()
			})
		)
		.optional()
});
type ApiEvent = z.infer<typeof eventSchema>;

const calSchema = z.object({
	id: z.string(),
	summary: z.string().optional(),
	primary: z.boolean().optional(),
	selected: z.boolean().optional(),
	accessRole: z.string().optional()
});
type ApiCal = z.infer<typeof calSchema>;

export type OutEvent = {
	id: string;
	title: string;
	start: string;
	end?: string;
	allDay?: true;
	loc?: string;
	cal?: string;
	rec?: true;
	desc?: string;
	truncated?: true;
	attendees?: string[];
	meet?: string;
	repeat?: string[];
};

const LIST_FIELDS = 'items(id,summary,location,status,start,end,recurringEventId)';
const GET_FIELDS =
	'id,summary,description,location,status,start,end,recurringEventId,recurrence,hangoutLink,attendees(email,responseStatus,self)';

// ---------- dates / time zones ----------

/** Display/input tz: --tz flag (exits if invalid), TZ env if valid IANA, else system zone. */
export function useTz(flag?: string): void {
	const valid = (n: string) => {
		try {
			new Intl.DateTimeFormat('en-CA', { timeZone: n });
			return true;
		} catch {
			return false;
		}
	};
	const f = flag?.trim();
	if (f && !valid(f)) exit(`Invalid --tz "${f}" (use IANA, e.g. Australia/Sydney)`);
	const env = process.env.TZ?.trim();
	tz = f || (env && valid(env) ? env : SYSTEM_TZ);
}

/** Local {date: YYYY-MM-DD, time: HH:MM} of an instant in `zone`. */
export function partsInTz(d: Date, zone = tz): { date: string; time: string } {
	const p = Object.fromEntries(
		new Intl.DateTimeFormat('en-CA', {
			timeZone: zone,
			hourCycle: 'h23',
			year: 'numeric',
			month: '2-digit',
			day: '2-digit',
			hour: '2-digit',
			minute: '2-digit'
		})
			.formatToParts(d)
			.map((x) => [x.type, x.value])
	);
	return { date: `${p.year}-${p.month}-${p.day}`, time: `${p.hour}:${p.minute}` };
}

/** Wall-clock date+time in `zone` to a UTC ISO instant. */
export function zonedToIso(date: string, time: string, zone = tz): string {
	const guess = Date.parse(`${date}T${time}:00Z`);
	const p = partsInTz(new Date(guess), zone);
	const off = Date.parse(`${p.date}T${p.time}:00Z`) - guess;
	return new Date(guess - off).toISOString();
}

const todayInTz = (now = new Date()) => partsInTz(now).date;

export function addDays(date: string, n: number): string {
	return new Date(Date.parse(`${date}T00:00:00Z`) + n * DAY_MS).toISOString().slice(0, 10);
}

/** Accepts YYYY-MM-DD, today, tomorrow, yesterday, +Nd, -Nd. */
export function parseDate(input: string, now = new Date()): string {
	const s = input.trim().toLowerCase();
	const today = todayInTz(now);
	if (s === 'today') return today;
	if (s === 'tomorrow') return addDays(today, 1);
	if (s === 'yesterday') return addDays(today, -1);
	const rel = /^([+-])(\d+)d$/.exec(s);
	if (rel) return addDays(today, (rel[1] === '-' ? -1 : 1) * Number(rel[2]));
	if (/^\d{4}-\d{2}-\d{2}$/.test(s)) {
		const d = new Date(`${s}T00:00:00Z`);
		if (!Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === s) return s;
	}
	throw new Error(`Bad date "${input}" (use YYYY-MM-DD, today, tomorrow, +Nd, -Nd)`);
}

/** "2026-12-02 09:30", "tomorrow 14:00", "09:30" (time only), "2026-12-02". */
export function parseWhen(input: string, now = new Date()): { date?: string; time?: string } {
	const tokens = input
		.trim()
		.replace(/^(\d{4}-\d{2}-\d{2})T/i, '$1 ')
		.split(/\s+/)
		.filter(Boolean);
	let time: string | undefined;
	if (tokens.length && /^\d{1,2}:\d{2}$/.test(tokens[tokens.length - 1]!)) {
		const [h, m] = tokens.pop()!.split(':');
		if (Number(h) > 23 || Number(m) > 59) throw new Error(`Bad time "${input}"`);
		time = `${h!.padStart(2, '0')}:${m}`;
	}
	if (tokens.length > 1) throw new Error(`Bad time "${input}" (use "<date> HH:MM")`);
	return { date: tokens[0] ? parseDate(tokens[0], now) : undefined, time };
}

// ---------- API ----------

async function fetchCalendars(): Promise<ApiCal[]> {
	const page = await gwsJson(
		[
			'calendar',
			'calendarList',
			'list',
			'--params',
			JSON.stringify({
				maxResults: 250,
				fields: 'items(id,summary,primary,selected,accessRole)'
			})
		],
		z.object({ items: z.array(calSchema).optional() })
	);
	return page.items ?? [];
}

/** Resolve calendar id or (case-insensitive) title. Default `primary`. */
export async function resolveCal(ref: string | undefined): Promise<string> {
	const r = (ref ?? '').trim();
	if (!r || r.toLowerCase() === 'primary') return 'primary';
	// Emails / group ids are used as-is (skips the calendarList lookup).
	if (r.includes('@')) return r;
	const cals = await fetchCalendars();
	const byId = cals.find((c) => c.id === r);
	if (byId) return byId.id;
	const lc = r.toLowerCase();
	let matches = cals.filter((c) => (c.summary ?? '').toLowerCase() === lc);
	if (!matches.length) matches = cals.filter((c) => (c.summary ?? '').toLowerCase().includes(lc));
	if (matches.length === 1) return matches[0]!.id;
	if (!matches.length)
		throw new Error(`No calendar "${r}". Have: ${cals.map((c) => c.summary).join(', ')}`);
	throw new Error(
		`Ambiguous calendar "${r}": ${matches.map((c) => `${c.summary} (${c.id})`).join(', ')}`
	);
}

type Range = { from: string; to: string };

/** Inclusive local-date range to RFC3339 params. */
const rangeParams = (r: Range) => ({
	timeMin: zonedToIso(r.from, '00:00'),
	timeMax: zonedToIso(addDays(r.to, 1), '00:00')
});

async function fetchEvents(
	cal: string,
	range: Range,
	cap: number,
	q?: string
): Promise<ApiEvent[]> {
	const page = await gwsJson(
		[
			'calendar',
			'events',
			'list',
			'--params',
			JSON.stringify({
				calendarId: cal,
				...rangeParams(range),
				singleEvents: true,
				orderBy: 'startTime',
				maxResults: Math.min(cap, MAX_CAP),
				fields: LIST_FIELDS,
				...(q && { q })
			})
		],
		z.object({ items: z.array(eventSchema).optional() })
	);
	return (page.items ?? []).filter((e) => e.status !== 'cancelled');
}

const getEvent = (cal: string, id: string) =>
	gwsJson(
		[
			'calendar',
			'events',
			'get',
			'--params',
			JSON.stringify({ calendarId: cal, eventId: id, fields: GET_FIELDS })
		],
		eventSchema
	);

// ---------- shaping ----------

const RSVP: Record<string, string> = {
	accepted: 'y',
	declined: 'n',
	tentative: 'm',
	needsAction: '?'
};

function endpoint(w: { date?: string; dateTime?: string } | undefined): string {
	if (!w) return '';
	if (w.dateTime) {
		const p = partsInTz(new Date(w.dateTime));
		return `${p.date}T${p.time}`;
	}
	return w.date ?? '';
}

export function toOut(e: ApiEvent, full: boolean, cal?: string, detail = false): OutEvent {
	const allDay = !!e.start?.date && !e.start.dateTime;
	const start = endpoint(e.start);
	let end = endpoint(e.end);
	// All-day end is exclusive; show inclusive last day, drop if single day.
	if (allDay && end) end = addDays(end, -1);
	const o: OutEvent = { id: e.id, title: e.summary?.trim() || '(no title)', start };
	if (end && end !== start) o.end = end;
	if (allDay) o.allDay = true;
	if (e.location) o.loc = e.location;
	if (cal) o.cal = cal;
	if (e.recurringEventId) o.rec = true;
	if (detail) {
		let desc = e.description?.trim() || undefined;
		if (desc && !full && desc.length > DESC_MAX) {
			desc = `${desc.slice(0, DESC_MAX)}…`;
			o.truncated = true;
		}
		if (desc) o.desc = desc;
		const att = (e.attendees ?? []).map((a) => `${a.email}:${RSVP[a.responseStatus ?? ''] ?? '?'}`);
		if (att.length) o.attendees = att;
		if (e.hangoutLink) o.meet = e.hangoutLink;
		if (e.recurrence?.length) o.repeat = e.recurrence;
	}
	return o;
}

function when(e: OutEvent): string {
	if (e.allDay) {
		return `${e.start}${e.end ? `..${e.end}` : ''} all-day`;
	}
	const [sd, st] = e.start.split('T');
	if (!e.end) return `${sd} ${st}`;
	const [ed, et] = e.end.split('T');
	return ed === sd ? `${sd} ${st}-${et}` : `${e.start}..${e.end}`;
}

function line(e: OutEvent): string {
	return `${e.id} ${when(e)} ${e.title}${e.loc ? ` @${e.loc}` : ''}${e.cal ? ` (${e.cal})` : ''}${e.rec ? ' ↻' : ''}`;
}

function printEvents(events: OutEvent[], json: boolean, extra: { more?: boolean } = {}) {
	if (json) {
		console.log(JSON.stringify({ events, ...extra }));
		return;
	}
	if (!events.length) console.log('No events');
	for (const e of events) console.log(line(e));
	if (extra.more) console.log('… (more; raise --max or narrow the range)');
}

function printOne(e: OutEvent, json: boolean) {
	if (json) {
		console.log(JSON.stringify(e));
		return;
	}
	console.log(line(e));
	if (e.attendees) console.log(`attendees: ${e.attendees.join(', ')}`);
	if (e.meet) console.log(`meet: ${e.meet}`);
	if (e.repeat) console.log(`repeat: ${e.repeat.join('; ')}`);
	if (e.desc) console.log(e.desc);
}

const out = (value: unknown, json: boolean, text: string) =>
	console.log(json ? JSON.stringify(value) : text);

function requireYes(yes: boolean, what: string) {
	if (!yes) exit(`Refusing ${what} without --yes`);
}

const wrap = async (label: string, fn: () => Promise<void>) => {
	try {
		await fn();
	} catch (err) {
		exit(`${label} failed: ${err instanceof Error ? err.message : err}`);
	}
};

// ---------- flag helpers ----------

const common = {
	...helpFlag,
	json: { type: 'boolean', shortFlag: 'j', default: false },
	full: { type: 'boolean', shortFlag: 'F', default: false },
	cal: { type: 'string', shortFlag: 'c', default: '' },
	tz: { type: 'string', default: '' }
} as const;

const dryFlag = {
	dryRun: { type: 'boolean', shortFlag: 'n', default: false }
} as const;

/** Run a mutating gws call, or with --dry-run print the request and make no call. */
async function mutate<S extends z.ZodType>(
	dry: boolean,
	json: boolean,
	args: string[],
	schema: S,
	preview: Record<string, unknown>
): Promise<z.infer<S> | undefined> {
	if (!dry) return gwsJson(args, schema);
	console.log(
		json
			? JSON.stringify({ dryRun: true, ...preview })
			: `Dry run (no API call made):\n${JSON.stringify(preview, null, 2)}`
	);
	return undefined;
}

const rangeFlags = {
	from: { type: 'string', default: '' },
	to: { type: 'string', default: '' },
	today: { type: 'boolean', default: false },
	tomorrow: { type: 'boolean', default: false },
	week: { type: 'boolean', default: false },
	days: { type: 'number', shortFlag: 'd', default: 0 }
} as const;

type RangeFlags = {
	from: string;
	to: string;
	today: boolean;
	tomorrow: boolean;
	week: boolean;
	days: number;
};

/** Resolve range flags to inclusive local dates. `defDays`: window when nothing given. */
export function resolveRange(f: RangeFlags, defDays: number, now = new Date()): Range {
	const today = todayInTz(now);
	if (f.today) return { from: today, to: today };
	if (f.tomorrow) {
		const t = addDays(today, 1);
		return { from: t, to: t };
	}
	if (f.week) return { from: today, to: addDays(today, 6) };
	const from = f.from ? parseDate(f.from, now) : today;
	if (f.to) return { from, to: parseDate(f.to, now) };
	return { from, to: addDays(from, (f.days || defDays) - 1) };
}

const mergeSort = (events: OutEvent[]) =>
	events.sort((a, b) => a.start.localeCompare(b.start) || a.title.localeCompare(b.title));

async function targets(
	all: boolean,
	ref: string
): Promise<{ id: string; title?: string; primary?: boolean }[]> {
	if (all) {
		const cals = await fetchCalendars();
		return cals
			.filter((c) => c.primary || c.selected)
			.map((c) => ({ id: c.id, title: c.summary, primary: c.primary }));
	}
	return [{ id: await resolveCal(ref) }];
}

const minutes = (a: { dateTime?: string; date?: string } | undefined, b: typeof a): number => {
	const ms = (w: typeof a) => Date.parse(w?.dateTime ?? `${w?.date}T00:00:00Z`);
	return Math.round((ms(b) - ms(a)) / 60_000);
};

type TimeFlags = { start: string; end: string; dur?: number; allDay: boolean };

/** Build start/end API fields; `fallbackMin` = duration when neither --end nor --dur given. */
export function buildTimes(
	f: TimeFlags,
	fallbackMin: number,
	now = new Date()
): { start: object; end: object } {
	const s = f.start ? parseWhen(f.start, now) : {};
	const date = s.date ?? todayInTz(now);
	if (f.dur !== undefined && !(f.dur > 0))
		throw new Error('--dur must be a positive number of minutes');
	if (f.allDay) {
		if (f.dur !== undefined)
			throw new Error('--dur does not apply to all-day events (use --end <last-date>)');
		const endDate = f.end ? (parseWhen(f.end, now).date ?? date) : date;
		if (endDate < date) throw new Error('--end is before --start');
		return {
			start: { date },
			end: { date: addDays(endDate, 1) }
		};
	}
	if (!s.time) throw new Error('Timed event needs --start "<date> HH:MM" (or pass --all-day)');
	let endDate: string;
	let endTime: string;
	if (f.end) {
		const e = parseWhen(f.end, now);
		endDate = e.date ?? date;
		endTime = e.time ?? s.time;
	} else {
		const instant = Date.parse(zonedToIso(date, s.time)) + (f.dur ?? fallbackMin) * 60_000;
		const p = partsInTz(new Date(instant));
		endDate = p.date;
		endTime = p.time;
	}
	if (Date.parse(zonedToIso(endDate, endTime)) <= Date.parse(zonedToIso(date, s.time)))
		throw new Error('--end must be after --start');
	const wall = (d: string, t: string) => ({ dateTime: `${d}T${t}:00`, timeZone: tz });
	return { start: wall(date, s.time), end: wall(endDate, endTime) };
}

const timeFlags = {
	start: { type: 'string', default: '' },
	end: { type: 'string', default: '' },
	dur: { type: 'number' },
	allDay: { type: 'boolean', default: false }
} as const;

const detailFlags = {
	location: { type: 'string', default: '' },
	desc: { type: 'string', default: '' },
	attendee: { type: 'string', isMultiple: true, shortFlag: 'a' },
	reminder: { type: 'string', isMultiple: true },
	repeat: { type: 'string', default: '' },
	count: { type: 'number', default: 0 },
	until: { type: 'string', default: '' },
	rrule: { type: 'string', default: '' },
	meet: { type: 'boolean', default: false },
	notify: { type: 'boolean', default: true }
} as const;

function reminderBody(list: readonly string[] | undefined) {
	if (!list?.length) return undefined;
	const overrides = list
		.filter((r) => r !== 'none')
		.map((r) => {
			const m = Number(r);
			if (!Number.isInteger(m) || m < 0)
				throw new Error(`Bad --reminder "${r}" (minutes or "none")`);
			return { method: 'popup', minutes: m };
		});
	return { useDefault: false, overrides };
}

const FREQ = ['daily', 'weekly', 'monthly', 'yearly'];

export function recurrenceBody(
	f: { repeat: string; count: number; until: string; rrule: string },
	allDay: boolean
) {
	if ((f.count || f.until) && (!f.repeat || f.rrule))
		throw new Error('--count/--until need --repeat (and cannot combine with --rrule)');
	if (f.count && f.until) throw new Error('Pass --count or --until, not both');
	if (f.rrule) return [f.rrule.startsWith('RRULE:') ? f.rrule : `RRULE:${f.rrule}`];
	if (!f.repeat) return undefined;
	if (!FREQ.includes(f.repeat)) throw new Error(`Bad --repeat "${f.repeat}" (${FREQ.join('|')})`);
	let r = `RRULE:FREQ=${f.repeat.toUpperCase()}`;
	if (f.count) r += `;COUNT=${f.count}`;
	else if (f.until) {
		const d = parseDate(f.until);
		// RFC 5545: UNTIL must be a UTC date-time for timed events, a date for all-day.
		r += allDay
			? `;UNTIL=${d.replaceAll('-', '')}`
			: `;UNTIL=${zonedToIso(d, '23:59').replace(/[-:]|\.\d+/g, '')}`;
	}
	return [r];
}

// ---------- commands ----------

async function runCalendars(argv: string[]) {
	const { flags, showHelp } = meow(
		`
Usage
  $ gcal-api calendars [-j]

Lists calendars: id, title, role (primary marked *).
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: { ...helpFlag, json: common.json }
		}
	);
	if (flags.help) showHelp(0);
	await wrap('Calendars', async () => {
		const cals = await fetchCalendars();
		if (flags.json) {
			console.log(
				JSON.stringify({
					calendars: cals.map((c) => ({
						id: c.id,
						title: c.summary,
						role: c.accessRole,
						...(c.primary && { primary: true })
					}))
				})
			);
		} else {
			for (const c of cals)
				console.log(`${c.primary ? '*' : ' '} ${c.id} ${c.summary ?? ''} [${c.accessRole ?? ''}]`);
		}
	});
}

const rangeHelp = `
  --today | --tomorrow | --week   Shortcuts (week = today + 6 days)
  --from <date> --to <date>       Inclusive range
  --days, -d <n>                  n days from --from/today
  Dates: YYYY-MM-DD, today, tomorrow, +Nd, -Nd (tz: --tz, else $TZ, else system: ${SYSTEM_TZ})`;

async function runList(argv: string[]) {
	const { flags, showHelp } = meow(
		`
Usage
  $ gcal-api list [options]

Events in a range (default today + 6 days), sorted, recurring expanded.

Options
  --cal, -c <cal>   Calendar id/title (default primary)
  --all-cals        All selected calendars (adds "cal")
  --max, -m <n>     Max events (default 50, max ${MAX_CAP - 1})
  --json, -j        Compact JSON${rangeHelp}
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: {
				...common,
				...rangeFlags,
				allCals: { type: 'boolean', default: false },
				max: { type: 'number', shortFlag: 'm', default: 50 }
			}
		}
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	await wrap('List', async () => {
		if (flags.allCals && flags.cal) throw new Error('--all-cals cannot be combined with --cal');
		if (flags.max >= MAX_CAP) throw new Error(`--max must be < ${MAX_CAP}`);
		const range = resolveRange(flags, 7);
		const cals = await targets(flags.allCals, flags.cal);
		const all: OutEvent[] = [];
		for (const c of cals) {
			const evs = await fetchEvents(c.id, range, flags.max + 1);
			all.push(
				...evs.map((e) => toOut(e, flags.full, flags.allCals && !c.primary ? c.title : undefined))
			);
		}
		const sorted = mergeSort(all);
		printEvents(
			sorted.slice(0, flags.max),
			flags.json,
			sorted.length > flags.max ? { more: true } : {}
		);
	});
}

async function runSearch(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gcal-api search <text...> [options]

Free-text match (title, description, location, attendees).
Default range: today + 365 days (past: --from -30d --to today; --from alone spans from..from+365d).

Options
  --cal, -c <cal>   Calendar id/title (default primary)
  --all-cals        All selected calendars
  --max, -m <n>     Max events (default 50)
  --json, -j${rangeHelp}
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: {
				...common,
				...rangeFlags,
				allCals: { type: 'boolean', default: false },
				max: { type: 'number', shortFlag: 'm', default: 50 }
			}
		}
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	const q = input.join(' ').trim();
	if (!q) {
		showHelp(1);
		exit('Provide search text');
	}
	await wrap('Search', async () => {
		if (flags.allCals && flags.cal) throw new Error('--all-cals cannot be combined with --cal');
		if (flags.max >= MAX_CAP) throw new Error(`--max must be < ${MAX_CAP}`);
		const range = resolveRange(flags, 365);
		const cals = await targets(flags.allCals, flags.cal);
		const all: OutEvent[] = [];
		for (const c of cals) {
			const evs = await fetchEvents(c.id, range, flags.max + 1, q);
			all.push(
				...evs.map((e) => toOut(e, flags.full, flags.allCals && !c.primary ? c.title : undefined))
			);
		}
		const sorted = mergeSort(all);
		printEvents(
			sorted.slice(0, flags.max),
			flags.json,
			sorted.length > flags.max ? { more: true } : {}
		);
	});
}

async function runGet(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gcal-api get <id> [--cal <cal>] [-j] [-F]

Adds description, attendees (email:y|n|m|?), meet link, recurrence.
		`.trimStart(),
		{ importMeta: import.meta, argv, allowUnknownFlags: false, flags: common }
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	const id = input[0]?.trim();
	if (!id) {
		showHelp(1);
		exit('Provide event id');
	}
	await wrap('Get', async () => {
		const cal = await resolveCal(flags.cal);
		printOne(toOut(await getEvent(cal, id), flags.full, undefined, true), flags.json);
	});
}

async function runAdd(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gcal-api add <title...> --start "<date> HH:MM" [options]
  $ gcal-api add <title...> --all-day --start <date> [--end <last-date>]

Options
  --cal, -c <cal>        Calendar (default primary)
  --start <when>         "2026-12-02 09:30", "tomorrow 14:00", or a date with --all-day
  --end <when>           "HH:MM" (same day) or "<date> HH:MM"; all-day: inclusive last day
  --dur <min>            Duration if no --end (default 60)
  --all-day
  --location <text>  --desc <text>
  --attendee, -a <email> Repeatable
  --reminder <min>       Popup minutes before (repeatable; "none" = no reminders)
  --repeat daily|weekly|monthly|yearly  [--count <n> | --until <date>]
  --rrule <RRULE>        Raw recurrence rule instead of --repeat
  --meet                 Add a Google Meet link
  --no-notify            Do not email attendees
  --dry-run, -n          Print the request; create nothing
  --tz <iana>  --json, -j
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: { ...common, ...timeFlags, ...detailFlags, ...dryFlag }
		}
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	const title = input.join(' ').trim();
	if (!title) {
		showHelp(1);
		exit('Provide title');
	}
	await wrap('Add', async () => {
		const cal = await resolveCal(flags.cal);
		const body: Record<string, unknown> = { summary: title, ...buildTimes(flags, 60) };
		if (flags.location) body.location = flags.location;
		if (flags.desc) body.description = flags.desc;
		if (flags.attendee?.length) body.attendees = flags.attendee.map((email) => ({ email }));
		const rem = reminderBody(flags.reminder);
		if (rem) body.reminders = rem;
		const rec = recurrenceBody(flags, flags.allDay);
		if (rec) body.recurrence = rec;
		if (flags.meet)
			body.conferenceData = {
				createRequest: {
					requestId: crypto.randomUUID(),
					conferenceSolutionKey: { type: 'hangoutsMeet' }
				}
			};
		const params = {
			calendarId: cal,
			sendUpdates: flags.notify ? 'all' : 'none',
			...(flags.meet && { conferenceDataVersion: 1 }),
			fields: GET_FIELDS
		};
		const e = await mutate(
			flags.dryRun,
			flags.json,
			[
				'calendar',
				'events',
				'insert',
				'--params',
				JSON.stringify(params),
				'--json',
				JSON.stringify(body)
			],
			eventSchema,
			{ wouldInsert: { params, body } }
		);
		if (e) printOne(toOut(e, false, undefined, true), flags.json);
	});
}

async function runQuick(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gcal-api quick <text...> [--cal <cal>] [--no-notify] [--dry-run] [-j]

Natural-language create, e.g. "Lunch with Sam tomorrow 12-1pm".
Parsed by Google (account tz); check the printed result.
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: { ...common, ...dryFlag, notify: detailFlags.notify }
		}
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	const text = input.join(' ').trim();
	if (!text) {
		showHelp(1);
		exit('Provide text');
	}
	await wrap('Quick', async () => {
		const cal = await resolveCal(flags.cal);
		const params = {
			calendarId: cal,
			text,
			sendUpdates: flags.notify ? 'all' : 'none',
			fields: GET_FIELDS
		};
		const e = await mutate(
			flags.dryRun,
			flags.json,
			['calendar', 'events', 'quickAdd', '--params', JSON.stringify(params)],
			eventSchema,
			{ wouldQuickAdd: { params } }
		);
		if (e) printOne(toOut(e, false, undefined, true), flags.json);
	});
}

async function runEdit(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gcal-api edit <id> [options]

Patches only what you pass. On a recurring instance id, edits that instance.

Options
  --cal, -c <cal>
  --title <text>
  --start <when>  --end <when>  --dur <min>  --all-day
      (--start alone keeps the current duration)
  --location <text>  --clear-location
  --desc <text>      --clear-desc
  --attendee, -a <email>        Add (repeatable)
  --remove-attendee <email>     Remove (repeatable)
  --reminder <min>              Replace reminders ("none" clears)
  --repeat/--count/--until/--rrule  Set recurrence (on a series master)
  --notify  Email attendees of the change (default: no)
  --dry-run, -n  Print the patch; change nothing (may still read the event)
  --tz <iana>  --json, -j
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: {
				...common,
				...timeFlags,
				...detailFlags,
				...dryFlag,
				notify: { type: 'boolean', default: false },
				title: { type: 'string', default: '' },
				clearLocation: { type: 'boolean', default: false },
				clearDesc: { type: 'boolean', default: false },
				removeAttendee: { type: 'string', isMultiple: true }
			}
		}
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	const id = input[0]?.trim();
	if (!id) {
		showHelp(1);
		exit('Provide event id');
	}
	await wrap('Edit', async () => {
		const cal = await resolveCal(flags.cal);
		const body: Record<string, unknown> = {};
		if (flags.title) body.summary = flags.title;
		if (flags.location) body.location = flags.location;
		else if (flags.clearLocation) body.location = '';
		if (flags.desc) body.description = flags.desc;
		else if (flags.clearDesc) body.description = '';
		const rem = reminderBody(flags.reminder);
		if (rem) body.reminders = rem;
		const needCur =
			flags.start ||
			flags.end ||
			flags.dur !== undefined ||
			flags.repeat ||
			flags.rrule ||
			flags.count ||
			flags.until ||
			flags.attendee?.length ||
			flags.removeAttendee?.length;
		if (needCur) {
			const cur = await getEvent(cal, id);
			const rec = recurrenceBody(flags, !cur.start?.dateTime);
			if (rec) body.recurrence = rec;
			if (flags.start || flags.end || flags.dur !== undefined) {
				const curMin = cur.start && cur.end ? minutes(cur.start, cur.end) : 60;
				const timed = !!cur.start?.dateTime;
				// Keep all-day if the event is all-day and no time given.
				const isAllDay = flags.allDay || (!timed && !/\d:\d\d/.test(`${flags.start} ${flags.end}`));
				if (isAllDay === timed)
					throw new Error('Cannot convert between all-day and timed with edit; delete and re-add');
				const curStart = partsStart(cur);
				// Time-only --start keeps the event's current date.
				const start = !flags.start
					? curStart
					: /^\d{1,2}:\d{2}$/.test(flags.start.trim())
						? `${curStart.slice(0, 10)} ${flags.start.trim()}`
						: flags.start;
				// All-day without --end keeps the current span in days.
				let end = flags.end;
				if (isAllDay && !end && cur.start?.date && cur.end?.date) {
					const span = Math.max(1, Math.round(minutes(cur.start, cur.end) / 1440));
					end = addDays(parseWhen(start).date ?? cur.start.date, span - 1);
				}
				const base = { ...flags, start, end };
				Object.assign(
					body,
					buildTimes({ ...base, allDay: isAllDay }, isAllDay ? 1440 : timed ? curMin : 60)
				);
			}
			if (flags.attendee?.length || flags.removeAttendee?.length) {
				const drop = new Set((flags.removeAttendee ?? []).map((s) => s.toLowerCase()));
				const keep = (cur.attendees ?? [])
					.filter((a) => a.email && !drop.has(a.email.toLowerCase()))
					.map((a) => ({ email: a.email! }));
				const have = new Set(keep.map((a) => a.email.toLowerCase()));
				for (const email of flags.attendee ?? [])
					if (!have.has(email.toLowerCase())) keep.push({ email });
				body.attendees = keep;
			}
		}
		if (!Object.keys(body).length)
			throw new Error('Nothing to change (use --title/--start/--location/--attendee/...)');
		const params = {
			calendarId: cal,
			eventId: id,
			sendUpdates: flags.notify ? 'all' : 'none',
			fields: GET_FIELDS
		};
		const e = await mutate(
			flags.dryRun,
			flags.json,
			[
				'calendar',
				'events',
				'patch',
				'--params',
				JSON.stringify(params),
				'--json',
				JSON.stringify(body)
			],
			eventSchema,
			{ wouldPatch: { params, body } }
		);
		if (e) printOne(toOut(e, false, undefined, true), flags.json);
	});
}

/** Current start as "<date> HH:MM" (or date for all-day) in display tz. */
function partsStart(e: ApiEvent): string {
	if (e.start?.dateTime) {
		const p = partsInTz(new Date(e.start.dateTime));
		return `${p.date} ${p.time}`;
	}
	return e.start?.date ?? '';
}

async function runDelete(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gcal-api delete <id> --yes [--cal <cal>] [--notify] [--dry-run]

On a recurring instance id, deletes that instance only.
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: {
				...common,
				...dryFlag,
				notify: { type: 'boolean', default: false },
				yes: { type: 'boolean', shortFlag: 'y', default: false }
			}
		}
	);
	if (flags.help) showHelp(0);
	const id = input[0]?.trim();
	if (!id) {
		showHelp(1);
		exit('Provide event id');
	}
	if (!flags.dryRun) requireYes(flags.yes, 'delete event');
	await wrap('Delete', async () => {
		const cal = await resolveCal(flags.cal);
		const params = {
			calendarId: cal,
			eventId: id,
			sendUpdates: flags.notify ? 'all' : 'none'
		};
		await mutate(
			flags.dryRun,
			flags.json,
			['calendar', 'events', 'delete', '--params', JSON.stringify(params)],
			z.unknown(),
			{ wouldDelete: { params } }
		);
		if (flags.dryRun) return;
		out({ deleted: id }, flags.json, `Deleted ${id}`);
	});
}

async function runFree(argv: string[]) {
	const { flags, showHelp } = meow(
		`
Usage
  $ gcal-api free [options]

Busy blocks (merged) in a range (default today + 6 days).

Options
  --cal, -c <cal>   Calendar id/title (default primary)
  --all-cals        All selected calendars
  --json, -j${rangeHelp}
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: { ...common, ...rangeFlags, allCals: { type: 'boolean', default: false } }
		}
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	await wrap('Free', async () => {
		if (flags.allCals && flags.cal) throw new Error('--all-cals cannot be combined with --cal');
		const range = resolveRange(flags, 7);
		const cals = await targets(flags.allCals, flags.cal);
		const res = await gwsJson(
			[
				'calendar',
				'freebusy',
				'query',
				'--json',
				JSON.stringify({
					...rangeParams(range),
					timeZone: tz,
					items: cals.map((c) => ({ id: c.id }))
				})
			],
			z.object({
				calendars: z
					.record(
						z.string(),
						z.object({
							busy: z.array(z.object({ start: z.string(), end: z.string() })).optional(),
							errors: z.array(z.object({ reason: z.string().optional() })).optional()
						})
					)
					.optional()
			})
		);
		const bad = Object.entries(res.calendars ?? {}).filter(([, c]) => c.errors?.length);
		if (bad.length)
			throw new Error(
				`Could not check: ${bad.map(([id, c]) => `${id} (${c.errors![0]!.reason ?? 'error'})`).join(', ')}`
			);
		const blocks = Object.values(res.calendars ?? {})
			.flatMap((c) => c.busy ?? [])
			.map((b) => ({ s: Date.parse(b.start), e: Date.parse(b.end) }))
			.sort((a, b) => a.s - b.s);
		const merged: { s: number; e: number }[] = [];
		for (const b of blocks) {
			const last = merged[merged.length - 1];
			if (last && b.s <= last.e) last.e = Math.max(last.e, b.e);
			else merged.push({ ...b });
		}
		const fmt = (ms: number) => {
			const p = partsInTz(new Date(ms));
			return { date: p.date, time: p.time };
		};
		const busy = merged.map((b) => {
			const s = fmt(b.s);
			const e = fmt(b.e);
			return { start: `${s.date}T${s.time}`, end: `${e.date}T${e.time}` };
		});
		if (flags.json) console.log(JSON.stringify({ busy }));
		else if (!busy.length) console.log('Free');
		else
			for (const b of busy) {
				const [sd, st] = b.start.split('T');
				const [ed, et] = b.end.split('T');
				console.log(ed === sd ? `${sd} ${st}-${et}` : `${b.start}..${b.end}`);
			}
	});
}

const runners: Record<string, (argv: string[]) => Promise<void>> = {
	calendars: runCalendars,
	list: runList,
	search: runSearch,
	get: runGet,
	free: runFree,
	add: runAdd,
	quick: runQuick,
	edit: runEdit,
	delete: runDelete
};

if (import.meta.main) {
	rejectLeadingUnknownFlags(process.argv.slice(2));
	const cli = meow(
		`
Usage
  $ gcal-api <command> ...

Reads
  calendars                  Calendars (id, title, role)
  list                       Events in a range (default today..+6d)
  search <text...>           Free-text match (default next 365d)
  get <id>                   One event incl. description/attendees
  free                       Merged busy blocks

Writes (all take --dry-run: print the request, change nothing)
  add <title...>             Create (--start --end/--dur --all-day --attendee ...)
  quick <text...>            Natural-language create
  edit <id>                  Patch (--title --start --location --attendee ...)
  delete <id> --yes          Delete

Examples
  $ gcal-api list --today -j
  $ gcal-api list --week --all-cals
  $ gcal-api search dentist -j
  $ gcal-api add "Dentist" --start "tomorrow 14:00" --dur 45 --location "Main St"
  $ gcal-api add "Holiday" --all-day --start 2026-12-24 --end 2026-12-26
  $ gcal-api list --help
		`.trimStart(),
		{
			importMeta: import.meta,
			commands: Object.keys(runners),
			flags: { ...helpFlag }
		}
	);

	if (!cli.command || cli.flags.help) cli.showHelp(0);
	await runners[cli.command!]!(cli.input);
}
