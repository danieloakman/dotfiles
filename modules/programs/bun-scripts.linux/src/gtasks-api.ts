#! bun
import meow from 'meow';
import { z } from 'zod';
import { dryFlag, exit, helpFlag, rejectLeadingUnknownFlags } from './utils/cli';
import { gwsJson, gwsMutate } from './utils/gws';

/** Default max chars of notes in output; use -F to disable. */
const NOTES_MAX = 4000;
const SYSTEM_TZ = Intl.DateTimeFormat().resolvedOptions().timeZone;
let tz = SYSTEM_TZ;
const DAY_MS = 86_400_000;

const taskSchema = z.object({
	id: z.string(),
	title: z.string().optional(),
	notes: z.string().optional(),
	due: z.string().optional(),
	status: z.string().optional(),
	parent: z.string().optional(),
	completed: z.string().optional()
});
type ApiTask = z.infer<typeof taskSchema>;

const taskListSchema = z.object({ id: z.string(), title: z.string().optional() });
type ApiList = z.infer<typeof taskListSchema>;

const tasksPageSchema = z.object({
	items: z.array(taskSchema).optional(),
	nextPageToken: z.string().optional()
});
const listsPageSchema = z.object({
	items: z.array(taskListSchema).optional(),
	nextPageToken: z.string().optional()
});

export type OutTask = {
	id: string;
	title: string;
	due?: string;
	status: 'open' | 'done';
	notes?: string;
	truncated?: true;
	parent?: string;
	list?: string;
	sub?: OutTask[];
};

// ---------- dates (configurable tz; API stores date only) ----------

/** Set the tz for relative dates: --tz flag (exits if invalid), else TZ env if valid IANA, else system zone. */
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
	if (f && !valid(f)) exit(`Invalid timezone "${f}" (use an IANA name, e.g. Australia/Sydney)`);
	// Env TZ may be POSIX-style (not IANA); fall back to the system zone instead of failing.
	const env = process.env.TZ?.trim();
	tz = f || (env && valid(env) ? env : SYSTEM_TZ);
}

function todayInTz(now = new Date()): string {
	return new Intl.DateTimeFormat('en-CA', {
		timeZone: tz,
		year: 'numeric',
		month: '2-digit',
		day: '2-digit'
	}).format(now);
}

function addDays(date: string, n: number): string {
	const d = new Date(`${date}T00:00:00Z`);
	return new Date(d.getTime() + n * DAY_MS).toISOString().slice(0, 10);
}

/** Accepts YYYY-MM-DD, today, tomorrow, +Nd. Returns YYYY-MM-DD. */
export function parseDue(input: string, now = new Date()): string {
	const s = input.trim().toLowerCase();
	const today = todayInTz(now);
	if (s === 'today') return today;
	if (s === 'tomorrow') return addDays(today, 1);
	const rel = /^\+(\d+)d$/.exec(s);
	if (rel) return addDays(today, Number(rel[1]));
	if (/^\d{4}-\d{2}-\d{2}$/.test(s)) {
		const d = new Date(`${s}T00:00:00Z`);
		if (!Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === s) return s;
	}
	throw new Error(`Bad date "${input}" (use YYYY-MM-DD, today, tomorrow, +Nd)`);
}

const TIME_SUFFIX = / @ \d{2}:\d{2}$/;

/** Accepts HH:MM (24h). Returns zero-padded HH:MM. */
export function parseTime(input: string): string {
	const m = /^(\d{1,2}):(\d{2})$/.exec(input.trim());
	if (!m || Number(m[1]) > 23 || Number(m[2]) > 59)
		throw new Error(`Bad time "${input}" (use HH:MM, 24h)`);
	return `${m[1]!.padStart(2, '0')}:${m[2]}`;
}

/** API cannot store due time; encode it as a trailing " @ HH:MM" in the title. */
export function withTime(title: string, time?: string): string {
	const base = title.replace(TIME_SUFFIX, '');
	return time ? `${base} @ ${time}` : base;
}

/** Title for edit: keeps the current (or new title's own) time suffix unless changed/cleared. */
export function editTitle(
	cur: string,
	o: { title?: string; time?: string; clearTime?: boolean; clearDue?: boolean }
): string {
	const keep = (t: string) => TIME_SUFFIX.exec(t)?.[0].slice(3);
	const time =
		o.time ?? (o.clearTime || o.clearDue ? undefined : (keep(o.title ?? '') ?? keep(cur)));
	return withTime(o.title ?? cur, time);
}

const toRfc = (date: string) => `${date}T00:00:00.000Z`;

// ---------- API ----------

async function fetchLists(): Promise<ApiList[]> {
	const out: ApiList[] = [];
	let pageToken: string | undefined;
	do {
		const page = await gwsJson(
			[
				'tasks',
				'tasklists',
				'list',
				'--params',
				JSON.stringify({ maxResults: 100, ...(pageToken && { pageToken }) })
			],
			listsPageSchema
		);
		out.push(...(page.items ?? []));
		pageToken = page.nextPageToken;
	} while (pageToken);
	return out;
}

/** Resolve id or (case-insensitive) title to a list id. Default `@default`. `exact`: id or full title only (destructive ops). */
export async function resolveList(
	ref: string | undefined,
	{ exact = false } = {}
): Promise<string> {
	const r = (ref ?? '').trim() || (exact ? '' : '@default');
	if (!r) throw new Error('Provide a list id or exact title');
	if (r === '@default' && !exact) return r;
	const lists = await fetchLists();
	const byId = lists.find((l) => l.id === r);
	if (byId) return byId.id;
	const lower = r.toLowerCase();
	let matches = lists.filter((l) => (l.title ?? '').toLowerCase() === lower);
	if (!matches.length && !exact)
		matches = lists.filter((l) => (l.title ?? '').toLowerCase().includes(lower));
	if (matches.length === 1) return matches[0]!.id;
	if (!matches.length) {
		throw new Error(`No list matching "${r}". Lists: ${lists.map((l) => l.title).join(', ')}`);
	}
	throw new Error(
		`Ambiguous list "${r}": ${matches.map((l) => `${l.title} (${l.id})`).join(', ')}`
	);
}

type ListOpts = { completed: boolean; open: boolean; dueBefore?: string; dueAfter?: string };

async function fetchTasks(list: string, opts: ListOpts, cap: number): Promise<ApiTask[]> {
	const out: ApiTask[] = [];
	let pageToken: string | undefined;
	const showCompleted = opts.completed;
	const keep = (t: ApiTask) => {
		const done = t.status === 'completed';
		if (done && !opts.completed) return false;
		if (!done && !opts.open) return false;
		const due = t.due?.slice(0, 10);
		// Date-only compare: --due-before is exclusive, --due-after inclusive.
		if (opts.dueBefore && !(due && due < opts.dueBefore)) return false;
		if (opts.dueAfter && !(due && due >= opts.dueAfter)) return false;
		return true;
	};
	do {
		const page = await gwsJson(
			[
				'tasks',
				'tasks',
				'list',
				'--params',
				JSON.stringify({
					tasklist: list,
					maxResults: 100,
					showCompleted,
					showHidden: showCompleted,
					...(opts.dueAfter && { dueMin: toRfc(opts.dueAfter) }),
					...(opts.dueBefore && { dueMax: toRfc(opts.dueBefore) }),
					...(pageToken && { pageToken })
				})
			],
			tasksPageSchema
		);
		// Count only matching tasks toward cap (showCompleted also returns open ones).
		out.push(...(page.items ?? []).filter(keep));
		pageToken = page.nextPageToken;
	} while (pageToken && out.length < cap);
	return out;
}

const getTask = (list: string, id: string) =>
	gwsJson(
		['tasks', 'tasks', 'get', '--params', JSON.stringify({ tasklist: list, task: id })],
		taskSchema
	);

const patchTask = (list: string, id: string, body: Record<string, unknown>, dry = false) =>
	gwsMutate(
		dry,
		[
			'tasks',
			'tasks',
			'patch',
			'--params',
			JSON.stringify({ tasklist: list, task: id }),
			'--json',
			JSON.stringify(body)
		],
		taskSchema
	);

/** PUT whole task with fields cleared; gws rejects null in PATCH bodies. */
async function clearFields(
	list: string,
	id: string,
	fields: string[],
	set: Record<string, unknown> = {},
	dry = false
): Promise<ApiTask | undefined> {
	const cur: Record<string, unknown> = { ...(await getTask(list, id)) };
	for (const f of fields) delete cur[f];
	Object.assign(cur, set);
	return gwsMutate(
		dry,
		[
			'tasks',
			'tasks',
			'update',
			'--params',
			JSON.stringify({ tasklist: list, task: id }),
			'--json',
			JSON.stringify(cur)
		],
		taskSchema
	);
}

// ---------- shaping ----------

export function toOut(t: ApiTask, full: boolean, list?: string): OutTask {
	let notes = t.notes?.trim() || undefined;
	let truncated: true | undefined;
	if (notes && !full && notes.length > NOTES_MAX) {
		notes = `${notes.slice(0, NOTES_MAX)}…`;
		truncated = true;
	}
	const o: OutTask = {
		id: t.id,
		title: t.title ?? '',
		status: t.status === 'completed' ? 'done' : 'open'
	};
	const due = t.due?.slice(0, 10);
	if (due) o.due = due;
	if (notes) o.notes = notes;
	if (truncated) o.truncated = true;
	if (t.parent) o.parent = t.parent;
	if (list) o.list = list;
	return o;
}

/** Nest children under parents (API returns parents before children). */
export function nest(tasks: OutTask[]): OutTask[] {
	const byId = new Map(tasks.map((t) => [t.id, t]));
	const roots: OutTask[] = [];
	for (const t of tasks) {
		const p = t.parent ? byId.get(t.parent) : undefined;
		if (p) {
			(p.sub ??= []).push(t);
			delete t.parent;
		} else roots.push(t);
	}
	return roots;
}

function line(t: OutTask, depth = 0): string[] {
	const mark = t.status === 'done' ? '[x]' : '[ ]';
	const head = `${'  '.repeat(depth)}${mark} ${t.id} ${t.due ?? '-'} ${t.title}${t.list ? ` (${t.list})` : ''}`;
	return [head, ...(t.sub ?? []).flatMap((s) => line(s, depth + 1))];
}

function printTasks(tasks: OutTask[], json: boolean, extra: Record<string, unknown> = {}) {
	if (json) {
		console.log(JSON.stringify({ ...extra, tasks }));
		return;
	}
	if (!tasks.length) console.log('No tasks.');
	for (const t of tasks) for (const l of line(t)) console.log(l);
	if (extra.more) console.log('… more (raise --max)');
}

function printOne(t: OutTask, json: boolean) {
	if (json) return console.log(JSON.stringify(t));
	console.log(line(t)[0]);
	if (t.notes) console.log(t.notes);
}

const out = (value: unknown, json: boolean, text: string) =>
	console.log(json ? JSON.stringify(value) : text);

function requireYes(yes: boolean, what: string) {
	if (!yes) exit(`Refusing to ${what} without --yes`);
}

const wrap = async (label: string, fn: () => Promise<void>) => {
	try {
		await fn();
	} catch (err) {
		exit(`${label} failed: ${err instanceof Error ? err.message : err}`);
	}
};

// ---------- commands ----------

const common = {
	...helpFlag,
	json: { type: 'boolean', shortFlag: 'j', default: false },
	full: { type: 'boolean', shortFlag: 'F', default: false },
	list: { type: 'string', shortFlag: 'l', default: '' },
	tz: { type: 'string', default: '' }
} as const;

const widen = {
	completed: { type: 'boolean', default: false },
	all: { type: 'boolean', default: false },
	dueBefore: { type: 'string', default: '' },
	dueAfter: { type: 'string', default: '' },
	allLists: { type: 'boolean', default: false },
	max: { type: 'number', shortFlag: 'm', default: 50 }
} as const;

function listOpts(f: {
	completed: boolean;
	all: boolean;
	dueBefore: string;
	dueAfter: string;
}): ListOpts {
	return {
		completed: f.completed || f.all,
		open: !f.completed || f.all,
		dueBefore: f.dueBefore ? parseDue(f.dueBefore) : undefined,
		dueAfter: f.dueAfter ? parseDue(f.dueAfter) : undefined
	};
}

async function targets(allLists: boolean, ref: string): Promise<{ id: string; title?: string }[]> {
	if (allLists) return fetchLists();
	return [{ id: await resolveList(ref) }];
}

async function runLists(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gtasks-api lists [-j]
  $ gtasks-api lists create <title>
  $ gtasks-api lists rename "<list>" <new title>
  $ gtasks-api lists delete "<list>" --yes

<list> is one arg (quote multi-word titles); exact id or full title only.

Options
  --json, -j   Compact JSON
  --yes, -y    Required for delete
  --dry-run, -n  create/rename/delete: print the gws call, change nothing
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: {
				...helpFlag,
				...dryFlag,
				json: common.json,
				yes: { type: 'boolean', shortFlag: 'y', default: false }
			}
		}
	);
	if (flags.help) showHelp(0);
	const [sub, ...rest] = input;
	await wrap('lists', async () => {
		if (!sub) {
			const lists = await fetchLists();
			if (flags.json)
				console.log(JSON.stringify({ lists: lists.map((l) => ({ id: l.id, title: l.title })) }));
			else for (const l of lists) console.log(`${l.id} ${l.title}`);
		} else if (sub === 'create') {
			const title = rest.join(' ').trim();
			if (!title) exit('Provide a title');
			const l = await gwsMutate(
				flags.dryRun,
				['tasks', 'tasklists', 'insert', '--json', JSON.stringify({ title })],
				taskListSchema
			);
			if (!l) return;
			out({ id: l.id, title: l.title }, flags.json, `Created ${l.id} ${l.title}`);
		} else if (sub === 'rename') {
			const title = rest.slice(1).join(' ').trim();
			if (!rest[0] || !title)
				exit('Usage: lists rename "<list>" <new title> (quote multi-word list)');
			const id = await resolveList(rest[0], { exact: true });
			const l = await gwsMutate(
				flags.dryRun,
				[
					'tasks',
					'tasklists',
					'patch',
					'--params',
					JSON.stringify({ tasklist: id }),
					'--json',
					JSON.stringify({ title })
				],
				taskListSchema
			);
			if (!l) return;
			out({ id: l.id, title: l.title }, flags.json, `Renamed ${l.id} ${l.title}`);
		} else if (sub === 'delete') {
			if (!rest[0] || rest.length > 1)
				exit('Usage: lists delete <list> --yes (quote multi-word list titles)');
			if (!flags.dryRun) requireYes(flags.yes, 'delete a list');
			const id = await resolveList(rest[0], { exact: true });
			await gwsMutate(
				flags.dryRun,
				['tasks', 'tasklists', 'delete', '--params', JSON.stringify({ tasklist: id })],
				z.unknown()
			);
			if (flags.dryRun) return;
			out({ deleted: id }, flags.json, `Deleted list ${id}`);
		} else exit(`Unknown lists subcommand "${sub}"`);
	});
}

async function runList(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gtasks-api list [list] [options]

List tasks (open only by default; subtasks nested). <list> is an id or
case-insensitive title; default @default.

Options
  --completed          Only completed tasks
  --all                Open and completed
  --due-before <date>  Due before date (exclusive)
  --due-after <date>   Due on/after date
  --all-lists          Every list
  --max, -m <n>        Max tasks (default 50)
  --json, -j           Compact JSON
  --full, -F           Do not truncate notes (${NOTES_MAX} chars)

Dates: YYYY-MM-DD, today, tomorrow, +Nd (tz: --tz, else $TZ, else system: ${SYSTEM_TZ})
		`.trimStart(),
		{ importMeta: import.meta, argv, allowUnknownFlags: false, flags: { ...common, ...widen } }
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	await wrap('List', async () => {
		const opts = listOpts(flags);
		const ref = input.join(' ') || flags.list;
		if (flags.allLists && ref) throw new Error('--all-lists cannot be combined with a list');
		const lists = await targets(flags.allLists, ref);
		const named = flags.allLists;
		const flat: OutTask[] = [];
		for (const l of lists) {
			const tasks = await fetchTasks(l.id, opts, flags.max + 1);
			flat.push(...tasks.map((t) => toOut(t, flags.full, named ? l.title : undefined)));
		}
		// Cap on the flat count (parents precede children), then nest.
		const more = flat.length > flags.max;
		const capped = nest(flat.slice(0, flags.max));
		printTasks(capped, flags.json, more ? { more: true } : {});
	});
}

async function runSearch(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gtasks-api search <text...> [options]

Case-insensitive match on title and notes. Open only by default.

Options
  --list, -l <list>    List id/title (default @default)
  --all-lists          Search every list
  --completed | --all  Widen status filter
  --due-before / --due-after <date>
  --max, -m <n>        Max results (default 50)
  --json, -j  --full, -F
		`.trimStart(),
		{ importMeta: import.meta, argv, allowUnknownFlags: false, flags: { ...common, ...widen } }
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	const q = input.join(' ').trim().toLowerCase();
	if (!q) {
		showHelp(1);
		exit('Provide search text');
	}
	await wrap('Search', async () => {
		const opts = listOpts(flags);
		if (flags.allLists && flags.list) throw new Error('--all-lists cannot be combined with --list');
		const lists = await targets(flags.allLists, flags.list);
		const hits: OutTask[] = [];
		for (const l of lists) {
			const tasks = await fetchTasks(l.id, opts, Number.POSITIVE_INFINITY);
			for (const t of tasks) {
				if (`${t.title ?? ''}\n${t.notes ?? ''}`.toLowerCase().includes(q)) {
					hits.push(toOut(t, flags.full, flags.allLists ? l.title : undefined));
				}
			}
		}
		printTasks(hits.slice(0, flags.max), flags.json, hits.length > flags.max ? { more: true } : {});
	});
}

async function runGet(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gtasks-api get <id> [--list <list>] [-j] [-F]
		`.trimStart(),
		{ importMeta: import.meta, argv, allowUnknownFlags: false, flags: common }
	);
	if (flags.help) showHelp(0);
	const id = input[0]?.trim();
	if (!id) {
		showHelp(1);
		exit('Provide a task id');
	}
	await wrap('Get', async () => {
		const list = await resolveList(flags.list);
		printOne(toOut(await getTask(list, id), flags.full), flags.json);
	});
}

async function runAdd(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gtasks-api add <title...> [options]

Options
  --list, -l <list>   Target list (default @default)
  --due <date>        YYYY-MM-DD, today, tomorrow, +Nd
  --time <HH:MM>      Due time (24h); stored as ' @ HH:MM' title suffix (API has no due time)
  --tz <iana>         Timezone for relative dates (default $TZ / system)
  --notes <text>      Notes
  --parent <id>       Create as subtask of this task
  --dry-run, -n       Print the gws call; create nothing
  --json, -j
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: {
				...common,
				...dryFlag,
				due: { type: 'string', default: '' },
				time: { type: 'string', default: '' },
				notes: { type: 'string', default: '' },
				parent: { type: 'string', default: '' }
			}
		}
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	const title = input.join(' ').trim();
	if (!title) {
		showHelp(1);
		exit('Provide a title');
	}
	if (flags.time && !flags.due) exit('--time requires --due');
	await wrap('Add', async () => {
		const list = await resolveList(flags.list);
		const body = {
			title: flags.time ? withTime(title, parseTime(flags.time)) : title,
			...(flags.notes && { notes: flags.notes }),
			...(flags.due && { due: toRfc(parseDue(flags.due)) })
		};
		const t = await gwsMutate(
			flags.dryRun,
			[
				'tasks',
				'tasks',
				'insert',
				'--params',
				JSON.stringify({ tasklist: list, ...(flags.parent && { parent: flags.parent }) }),
				'--json',
				JSON.stringify(body)
			],
			taskSchema
		);
		if (t) printOne(toOut(t, true), flags.json);
	});
}

async function runEdit(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gtasks-api edit <id> [options]

Options
  --list, -l <list>
  --title <text>
  --notes <text>      Replace notes ('' with --clear-notes to remove)
  --due <date>        YYYY-MM-DD, today, tomorrow, +Nd
  --time <HH:MM>      Due time (24h); stored as ' @ HH:MM' title suffix (API has no due time)
  --tz <iana>         Timezone for relative dates (default $TZ / system)
  --clear-due         Remove due date
  --clear-time        Remove ' @ HH:MM' title suffix
  --clear-notes       Remove notes
  --dry-run, -n       Print the gws call; change nothing (still reads the task)
  --json, -j
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: {
				...common,
				...dryFlag,
				title: { type: 'string', default: '' },
				notes: { type: 'string', default: '' },
				due: { type: 'string', default: '' },
				time: { type: 'string', default: '' },
				clearTime: { type: 'boolean', default: false },
				clearDue: { type: 'boolean', default: false },
				clearNotes: { type: 'boolean', default: false }
			}
		}
	);
	if (flags.help) showHelp(0);
	useTz(flags.tz);
	const id = input[0]?.trim();
	if (!id) {
		showHelp(1);
		exit('Provide a task id');
	}
	const body: Record<string, unknown> = {};
	if (flags.notes) body.notes = flags.notes;
	const clear = [...(flags.clearNotes ? ['notes'] : []), ...(flags.clearDue ? ['due'] : [])];
	if (flags.due) {
		try {
			body.due = toRfc(parseDue(flags.due));
		} catch (err) {
			exit(err instanceof Error ? err.message : String(err));
		}
	}
	let time: string | undefined;
	if (flags.time) {
		try {
			time = parseTime(flags.time);
		} catch (err) {
			exit(err instanceof Error ? err.message : String(err));
		}
	}
	if (time && flags.clearDue) exit('--time conflicts with --clear-due');
	if (time && flags.clearTime) exit('Pass either --time or --clear-time');
	const retitle = !!(flags.title || time || flags.clearTime || flags.clearDue);
	if (!Object.keys(body).length && !clear.length && !retitle)
		exit('Nothing to change (use --title/--notes/--due/--time/--clear-*)');
	await wrap('Edit', async () => {
		const list = await resolveList(flags.list);
		if (retitle) {
			const cur = await getTask(list, id);
			if (time && !flags.due && !cur.due) throw new Error('--time requires a due date (use --due)');
			body.title = editTitle(cur.title ?? '', {
				title: flags.title || undefined,
				time,
				clearTime: flags.clearTime,
				clearDue: flags.clearDue
			});
		}
		const t = clear.length
			? await clearFields(list, id, clear, body, flags.dryRun)
			: await patchTask(list, id, body, flags.dryRun);
		if (t) printOne(toOut(t, true), flags.json);
	});
}

function statusRunner(name: 'done' | 'undone') {
	return async (argv: string[]) => {
		const { flags, input, showHelp } = meow(
			`
Usage
  $ gtasks-api ${name} <id> [--list <list>] [--dry-run] [-j]
			`.trimStart(),
			{
				importMeta: import.meta,
				argv,
				allowUnknownFlags: false,
				flags: { ...common, ...dryFlag }
			}
		);
		if (flags.help) showHelp(0);
		const id = input[0]?.trim();
		if (!id) {
			showHelp(1);
			exit('Provide a task id');
		}
		await wrap(name, async () => {
			const list = await resolveList(flags.list);
			const t =
				name === 'done'
					? await patchTask(list, id, { status: 'completed' }, flags.dryRun)
					: await clearFields(list, id, ['completed'], { status: 'needsAction' }, flags.dryRun);
			if (t) printOne(toOut(t, false), flags.json);
		});
	};
}

async function runMove(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gtasks-api move <id> [options]

Options
  --list, -l <list>   Source list (default @default)
  --parent <id>       Make subtask of this task
  --top               Promote to top level (no parent)
  --after <id>        Place after this sibling
  --to-list <list>    Move to another list
  --dry-run, -n       Print the gws call; change nothing
  --json, -j
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: {
				...common,
				...dryFlag,
				parent: { type: 'string', default: '' },
				after: { type: 'string', default: '' },
				toList: { type: 'string', default: '' },
				top: { type: 'boolean', default: false }
			}
		}
	);
	if (flags.help) showHelp(0);
	const id = input[0]?.trim();
	if (!id) {
		showHelp(1);
		exit('Provide a task id');
	}
	if (flags.top && flags.parent) exit('Pass either --top or --parent');
	if (!flags.parent && !flags.after && !flags.toList && !flags.top)
		exit('Pass --parent, --top, --after or --to-list');
	await wrap('Move', async () => {
		const list = await resolveList(flags.list);
		const dest = flags.toList ? await resolveList(flags.toList) : undefined;
		const t = await gwsMutate(
			flags.dryRun,
			[
				'tasks',
				'tasks',
				'move',
				'--params',
				JSON.stringify({
					tasklist: list,
					task: id,
					...(flags.parent && { parent: flags.parent }),
					...(flags.after && { previous: flags.after }),
					...(dest && { destinationTasklist: dest })
				})
			],
			taskSchema
		);
		if (t) printOne(toOut(t, false), flags.json);
	});
}

async function runDelete(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gtasks-api delete <id> --yes [--list <list>] [--dry-run]
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: { ...common, ...dryFlag, yes: { type: 'boolean', shortFlag: 'y', default: false } }
		}
	);
	if (flags.help) showHelp(0);
	const id = input[0]?.trim();
	if (!id) {
		showHelp(1);
		exit('Provide a task id');
	}
	if (!flags.dryRun) requireYes(flags.yes, 'delete a task');
	await wrap('Delete', async () => {
		const list = await resolveList(flags.list);
		await gwsMutate(
			flags.dryRun,
			['tasks', 'tasks', 'delete', '--params', JSON.stringify({ tasklist: list, task: id })],
			z.unknown()
		);
		if (flags.dryRun) return;
		out({ deleted: id }, flags.json, `Deleted ${id}`);
	});
}

async function runClear(argv: string[]) {
	const { flags, showHelp } = meow(
		`
Usage
  $ gtasks-api clear-completed --yes [--list <list>] [--dry-run]

Hides all completed tasks in the list.
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: { ...common, ...dryFlag, yes: { type: 'boolean', shortFlag: 'y', default: false } }
		}
	);
	if (flags.help) showHelp(0);
	if (!flags.dryRun) requireYes(flags.yes, 'clear completed tasks');
	await wrap('Clear', async () => {
		const list = flags.list ? await resolveList(flags.list, { exact: true }) : '@default';
		await gwsMutate(
			flags.dryRun,
			['tasks', 'tasks', 'clear', '--params', JSON.stringify({ tasklist: list })],
			z.unknown()
		);
		if (flags.dryRun) return;
		out({ cleared: list }, flags.json, `Cleared completed tasks in ${list}`);
	});
}

const runners: Record<string, (argv: string[]) => Promise<void>> = {
	lists: runLists,
	list: runList,
	get: runGet,
	search: runSearch,
	add: runAdd,
	edit: runEdit,
	done: statusRunner('done'),
	undone: statusRunner('undone'),
	move: runMove,
	delete: runDelete,
	'clear-completed': runClear
};

if (import.meta.main) {
	rejectLeadingUnknownFlags(process.argv.slice(2));
	const cli = meow(
		`
Usage
  $ gtasks-api <command> ...

Reads
  lists                      Task lists
  list [list]                Tasks in a list (open only, nested)
  get <id>                   One task
  search <text...>           Match title/notes

Task writes
  add <title...>             Create (--due --notes --parent)
  edit <id>                  Patch (--title --notes --due --time --clear-due --clear-time)
  done <id> / undone <id>    Complete / reopen
  move <id>                  Reparent/reorder/move list
  delete <id> --yes          Delete
  clear-completed --yes      Hide completed tasks in a list

List writes
  lists create <title>
  lists rename <list> <title>
  lists delete <list> --yes

Writes all take --dry-run (-n): print the gws call, change nothing.

Examples
  $ gtasks-api list -j
  $ gtasks-api add "Pay rent" --due +3d -l Home
  $ gtasks-api search invoice --all-lists -j
  $ gtasks-api list --help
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
