import { readFile } from 'node:fs/promises';
import { basename } from 'node:path';
import meow from 'meow';
import { exit, helpFlag } from './cli';
import { collectAttachments } from './email';
import {
	buildMime,
	escapeHtml,
	extractBodies,
	getHeader,
	parseAddressFlags,
	plainBody,
	prefixSubject,
	quoteText,
	referencesFor,
	replyRecipients,
	splitAddresses,
	type MimeAttachment
} from './gmail-mime';
import * as api from './gmail-write';

/** Max chars of body text in JSON output; -F disables. */
const BODY_MAX = 4000;
const PREVIEW_MAX = 200;

// ---------- shared flags & helpers ----------

const base = {
	...helpFlag,
	json: { type: 'boolean', shortFlag: 'j', default: false },
	dryRun: { type: 'boolean', shortFlag: 'n', default: false },
	yes: { type: 'boolean', shortFlag: 'y', default: false }
} as const;

const compose = {
	...base,
	to: { type: 'string', shortFlag: 't', isMultiple: true },
	cc: { type: 'string', isMultiple: true },
	bcc: { type: 'string', isMultiple: true },
	from: { type: 'string' },
	subject: { type: 'string', shortFlag: 's' },
	body: { type: 'string', shortFlag: 'b' },
	bodyFile: { type: 'string' },
	html: { type: 'boolean', shortFlag: 'H', default: false },
	attach: { type: 'string', shortFlag: 'a', isMultiple: true },
	draft: { type: 'boolean', default: false },
	// meow parses --no-quote as quote=false
	quote: { type: 'boolean', default: true },
	thread: { type: 'boolean', default: false },
	originalAttachments: { type: 'boolean', default: true }
} as const;

const labelFlags = {
	addLabel: { type: 'string', isMultiple: true },
	removeLabel: { type: 'string', isMultiple: true },
	read: { type: 'boolean', default: false },
	unread: { type: 'boolean', default: false },
	star: { type: 'boolean', default: false },
	unstar: { type: 'boolean', default: false },
	archive: { type: 'boolean', default: false },
	unarchive: { type: 'boolean', default: false },
	spam: { type: 'boolean', default: false },
	notSpam: { type: 'boolean', default: false }
} as const;

type ComposeFlags = {
	to?: string[];
	cc?: string[];
	bcc?: string[];
	from?: string;
	subject?: string;
	body?: string;
	bodyFile?: string;
	html: boolean;
	attach?: string[];
	quote: boolean;
	thread: boolean;
	originalAttachments: boolean;
};

const out = (value: unknown, json: boolean, text: string) =>
	console.log(json ? JSON.stringify(value) : text);

const SCOPE_HINT =
	'Re-authorize with the needed scope, e.g.: gws auth login --scopes https://www.googleapis.com/auth/gmail.modify,https://www.googleapis.com/auth/gmail.compose,https://www.googleapis.com/auth/gmail.send,https://mail.google.com/ (permanent delete needs https://mail.google.com/; --scopes replaces the whole scope set, so keep your other services). Headless hosts: then run gws-auth-store.';

async function wrap(label: string, fn: () => Promise<void>) {
	try {
		await fn();
	} catch (err) {
		const msg = err instanceof Error ? err.message : String(err);
		const hint = /insufficient authentication scopes/i.test(msg) ? `\n${SCOPE_HINT}` : '';
		exit(`${label} failed: ${msg}${hint}`);
	}
}

/** Sending / irreversible ops need --yes, unless previewing with --dry-run. */
function requireYes(f: { yes: boolean; dryRun: boolean }, what: string) {
	if (!f.yes && !f.dryRun) exit(`Refusing to ${what} without --yes (use --dry-run to preview)`);
}

/** meow leaves a bare "-" value positional; fold `--body -` into `--body=-`. */
export function foldStdinArgs(argv: string[]): string[] {
	const longOf: Record<string, string> = {
		'--body': '--body',
		'-b': '--body',
		'--body-file': '--body-file'
	};
	const out: string[] = [];
	for (let i = 0; i < argv.length; i++) {
		const long = longOf[argv[i]!];
		if (long && argv[i + 1] === '-') {
			out.push(`${long}=-`);
			i++;
		} else out.push(argv[i]!);
	}
	return out;
}

async function readStdin(): Promise<string> {
	return new Response(Bun.stdin.stream()).text();
}

async function resolveBody(f: { body?: string; bodyFile?: string }): Promise<string | undefined> {
	if (f.body !== undefined && f.bodyFile) exit('Pass only one of --body / --body-file');
	if (f.body !== undefined) return f.body === '-' ? readStdin() : f.body;
	if (f.bodyFile) return f.bodyFile === '-' ? readStdin() : readFile(f.bodyFile, 'utf8');
	return undefined;
}

const MIME_BY_EXT: Record<string, string> = {
	pdf: 'application/pdf',
	png: 'image/png',
	jpg: 'image/jpeg',
	jpeg: 'image/jpeg',
	gif: 'image/gif',
	webp: 'image/webp',
	txt: 'text/plain',
	md: 'text/markdown',
	csv: 'text/csv',
	html: 'text/html',
	json: 'application/json',
	zip: 'application/zip',
	doc: 'application/msword',
	docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
	xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
};

async function readAttachFiles(paths: string[] = []): Promise<MimeAttachment[]> {
	return Promise.all(
		paths.map(async (path) => {
			const file = Bun.file(path);
			if (!(await file.exists())) throw new Error(`Attachment not found: ${path}`);
			const ext = path.split('.').pop()?.toLowerCase() ?? '';
			return {
				filename: basename(path),
				mimeType:
					file.type && file.type !== 'application/octet-stream'
						? file.type.split(';')[0]!
						: (MIME_BY_EXT[ext] ?? 'application/octet-stream'),
				data: new Uint8Array(await file.arrayBuffer())
			};
		})
	);
}

/** Raw bytes cap: base64 adds ~33%, Gmail rejects messages over ~25 MB. */
const MAX_RAW_ATTACH = 17 * 1024 * 1024;

/** Total raw size guard. */
function checkSize(atts: MimeAttachment[]) {
	const total = atts.reduce((n, a) => n + a.data.byteLength, 0);
	if (total > MAX_RAW_ATTACH)
		throw new Error(
			`Attachments total ${(total / 1048576).toFixed(1)} MB; Gmail limit is ~25 MB after encoding`
		);
}

const trunc = (s: string, full: boolean) =>
	full || s.length <= BODY_MAX
		? { text: s }
		: { text: `${s.slice(0, BODY_MAX)}…`, truncated: true, length: s.length };

type Summary = {
	action: string;
	threadId?: string;
	from?: string;
	to: string[];
	cc: string[];
	bcc: string[];
	subject: string;
	bodyChars: number;
	preview: string;
	attachments: { filename: string; size: number }[];
};

function summarize(action: string, o: Parameters<typeof buildMime>[0], threadId?: string): Summary {
	const body = o.text ?? plainBody({ html: o.html });
	return {
		action,
		...(threadId && { threadId }),
		...(o.from && { from: o.from }),
		to: o.to,
		cc: o.cc ?? [],
		bcc: o.bcc ?? [],
		subject: o.subject,
		bodyChars: body.length,
		preview: body.slice(0, PREVIEW_MAX),
		attachments: (o.attachments ?? []).map((a) => ({
			filename: a.filename,
			size: a.data.byteLength
		}))
	};
}

function printSummary(s: Summary) {
	console.log(`DRY RUN: would ${s.action}`);
	if (s.threadId) console.log(`Thread: ${s.threadId}`);
	console.log(`To: ${s.to.join(', ')}`);
	if (s.cc.length) console.log(`Cc: ${s.cc.join(', ')}`);
	if (s.bcc.length) console.log(`Bcc: ${s.bcc.join(', ')}`);
	console.log(`Subject: ${s.subject}`);
	for (const a of s.attachments) console.log(`Attach: ${a.filename} (${a.size} bytes)`);
	console.log(`Body (${s.bodyChars} chars): ${s.preview}`);
}

// ---------- compose engine ----------

type Kind = 'new' | 'reply' | 'reply-all' | 'forward';

type Built = { mime: Parameters<typeof buildMime>[0]; threadId?: string };

async function build(kind: Kind, sourceId: string | undefined, f: ComposeFlags): Promise<Built> {
	const userBody = await resolveBody(f);
	const extra = await readAttachFiles(f.attach);
	const explicitTo = parseAddressFlags(f.to ?? []);
	const cc = parseAddressFlags(f.cc ?? []);
	const bcc = parseAddressFlags(f.bcc ?? []);
	const from = f.from?.trim() || undefined;

	if (kind === 'new') {
		if (!explicitTo.length && !cc.length && !bcc.length) exit('Provide --to');
		if (f.subject === undefined) exit('Provide --subject');
		if (userBody === undefined) exit('Provide --body, --body-file, or "-" for stdin');
		checkSize(extra);
		return {
			mime: {
				from,
				to: explicitTo,
				cc,
				bcc,
				subject: f.subject,
				...(f.html ? { html: userBody, text: plainBody({ html: userBody }) } : { text: userBody }),
				attachments: extra
			}
		};
	}

	if (!sourceId) exit(`Provide the message id to ${kind}`);
	const orig = await api.getMessage(sourceId);
	const pl = orig.payload;
	const h = (n: string) => getHeader(pl, n);
	const bodies = extractBodies(pl);
	const origText = plainBody(bodies);
	const origDate = h('date');
	const origFrom = h('from');
	const origSubject = h('subject');
	const mid = h('message-id');
	if (userBody === undefined) exit('Provide --body, --body-file, or "-" for stdin');

	let to = explicitTo;
	let ccOut = cc;
	let subject = f.subject ?? '';
	let text = userBody;
	let html: string | undefined = f.html ? userBody : undefined;
	let attachments = extra;
	let threadId: string | undefined;
	let inReplyTo: string | undefined;
	let references: string | undefined;

	if (kind === 'forward') {
		if (!explicitTo.length && !cc.length && !bcc.length) exit('Provide --to');
		subject ||= prefixSubject(origSubject, 'Fwd');
		const head = [
			'---------- Forwarded message ---------',
			`From: ${origFrom}`,
			`Date: ${origDate}`,
			`Subject: ${origSubject}`,
			`To: ${h('to')}`,
			...(h('cc') ? [`Cc: ${h('cc')}`] : [])
		];
		const own = f.html ? plainBody({ html: userBody }) : userBody;
		text = `${own}\n\n${head.join('\n')}\n\n${origText}`;
		if (f.html)
			html = `${userBody}<br><br><div class="gmail_quote">${head.map(escapeHtml).join('<br>')}<br><br>${
				bodies.html ?? escapeHtml(origText).replaceAll('\n', '<br>')
			}</div>`;
		if (f.originalAttachments)
			attachments = [...(await api.fetchAttachments(orig, { includeInline: true })), ...extra];
		if (f.thread) {
			threadId = orig.threadId;
			inReplyTo = mid || undefined;
			references = mid ? referencesFor({ messageId: mid, references: h('references') }) : undefined;
		}
	} else {
		const rec = replyRecipients(
			{ from: origFrom, replyTo: h('reply-to'), to: h('to'), cc: h('cc') },
			await api.myEmail(),
			kind === 'reply-all'
		);
		to = explicitTo.length ? explicitTo : rec.to;
		ccOut = cc.length ? cc : rec.cc;
		if (!to.length) exit('No recipients for reply; pass --to');
		subject ||= prefixSubject(origSubject, 'Re');
		threadId = orig.threadId;
		inReplyTo = mid || undefined;
		references = mid ? referencesFor({ messageId: mid, references: h('references') }) : undefined;
		if (f.quote && origText.trim()) {
			const lead = `On ${origDate}, ${origFrom} wrote:`;
			const own = f.html ? plainBody({ html: userBody }) : userBody;
			text = `${own}\n\n${lead}\n${quoteText(origText)}`;
			if (f.html)
				html = `${userBody}<br><br><div class="gmail_quote">${escapeHtml(lead)}<br><blockquote style="margin:0 0 0 .8ex;border-left:1px solid #ccc;padding-left:1ex">${
					bodies.html ?? escapeHtml(origText).replaceAll('\n', '<br>')
				}</blockquote></div>`;
		} else if (f.html) text = plainBody({ html: userBody });
	}
	checkSize(attachments);
	return {
		mime: {
			from,
			to,
			cc: ccOut,
			bcc,
			subject,
			text,
			...(html !== undefined && { html }),
			attachments,
			inReplyTo,
			references
		},
		threadId
	};
}

async function deliver(
	label: string,
	kind: Kind,
	sourceId: string | undefined,
	f: ComposeFlags & { json: boolean; dryRun: boolean; yes: boolean; draft: boolean }
) {
	if (!f.draft) requireYes(f, 'send email');
	const { mime, threadId } = await build(kind, sourceId, f);
	const action = f.draft ? `create draft (${label})` : `SEND (${label})`;
	const raw = buildMime(mime); // validates headers even for --dry-run
	if (f.dryRun) {
		const s = summarize(action, mime, threadId);
		if (f.json) console.log(JSON.stringify({ dryRun: true, ...s }));
		else printSummary(s);
		return;
	}
	if (f.draft) {
		const d = await api.createDraft(raw, threadId);
		out(
			{ draft: d.id, messageId: d.message?.id, threadId: d.message?.threadId },
			f.json,
			`Draft ${d.id} created (message ${d.message?.id}, thread ${d.message?.threadId})`
		);
	} else {
		const m = await api.sendMime(raw, threadId);
		out(
			{ sent: true, id: m.id, threadId: m.threadId },
			f.json,
			`Sent ${m.id} (thread ${m.threadId})`
		);
	}
}

const composeHelp = `
Compose options
  --to, -t <addr>      Recipient (repeatable or comma-separated)
  --cc <addr>          Cc (repeatable)   --bcc <addr>  Bcc (repeatable)
  --subject, -s <txt>  Subject (reply/forward default: Re:/Fwd: original)
  --body, -b <txt>     Body text; "-" reads stdin
  --body-file <path>   Body from file; "-" reads stdin
  --html, -H           Body is HTML (a plain-text alternative is added)
  --attach, -a <path>  Attach file (repeatable)
  --from <addr>        Send-as alias (default: account address)
  --draft              Save as draft instead of sending (no --yes needed)
  --yes, -y            Required to actually send
  --dry-run, -n        Print what would be sent; no API write
  --json, -j           Compact JSON
`;

async function runCompose(argv: string[], kind: Kind) {
	const needsId = kind !== 'new';
	const cmd = kind;
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gmail-api ${cmd}${needsId ? ' <message-id>' : ''} [options]

${
	{
		new: 'Send a new email (needs --yes; try --dry-run or --draft first).',
		reply: 'Reply to the sender in the same thread (quotes original unless --no-quote).',
		'reply-all': 'Reply to sender + all To/Cc (minus yourself) in the same thread.',
		forward:
			'Forward a message with its attachments (inline images included). New thread by default; --thread keeps it in the original thread (adds In-Reply-To/References).'
	}[kind]
}
${composeHelp}  --no-quote          reply: do not quote the original
  --thread            forward: keep original thread + reply headers
  --no-original-attachments  forward: do not re-attach original files

Examples
  $ gmail-api ${cmd}${needsId ? ' 18c2f1a2b3c4d5e6' : ''} ${kind === 'forward' || kind === 'new' ? '--to a@b.com ' : ''}--body "Thanks" --dry-run
		`.trimStart(),
		{ importMeta: import.meta, allowUnknownFlags: false, argv: foldStdinArgs(argv), flags: compose }
	);
	if (flags.help) showHelp(0);
	if (needsId && !input[0]) showHelp(1);
	if (!needsId && input.length) exit(`Unexpected argument "${input[0]}"; use flags`);
	await wrap(cmd, () => deliver(kind, kind, input[0], flags));
}

export const composeFlags = compose;

export const runSend = (argv: string[]) => runCompose(argv, 'new');
export const runReply = (argv: string[]) => runCompose(argv, 'reply');
export const runReplyAll = (argv: string[]) => runCompose(argv, 'reply-all');
export const runForward = (argv: string[]) => runCompose(argv, 'forward');

// ---------- drafts ----------

type DraftView = {
	id: string;
	messageId: string;
	threadId: string;
	to: string;
	cc: string;
	bcc: string;
	subject: string;
	snippet: string;
};

const headerView = (m: api.ApiMessage) => ({
	to: getHeader(m.payload, 'to'),
	cc: getHeader(m.payload, 'cc'),
	bcc: getHeader(m.payload, 'bcc'),
	subject: getHeader(m.payload, 'subject')
});

async function draftEdit(
	draftId: string,
	f: ComposeFlags & { clearAttachments: boolean; dryRun: boolean; json: boolean }
) {
	const d = await api.getDraft(draftId);
	const m = d.message;
	if (!m) throw new Error(`Draft ${draftId} has no message`);
	const h = (n: string) => getHeader(m.payload, n);
	const bodies = extractBodies(m.payload);
	const newBody = await resolveBody(f);
	const keepAtt = f.clearAttachments ? [] : await api.fetchAttachments(m, { includeInline: true });
	const added = await readAttachFiles(f.attach);
	const attachments = [...keepAtt, ...added];
	checkSize(attachments);

	// New body replaces whichever representation(s) the draft had.
	let text = bodies.text;
	let html = bodies.html;
	if (newBody !== undefined) {
		if (f.html) {
			html = newBody;
			text = plainBody({ html: newBody });
		} else {
			text = newBody;
			html = undefined;
		}
	}
	const mime = {
		from: f.from?.trim() || undefined,
		to: f.to?.length ? parseAddressFlags(f.to) : splitAddresses(h('to')),
		cc: f.cc?.length ? parseAddressFlags(f.cc) : splitAddresses(h('cc')),
		bcc: f.bcc?.length ? parseAddressFlags(f.bcc) : splitAddresses(h('bcc')),
		subject: f.subject ?? h('subject'),
		text: text ?? (html === undefined ? '' : undefined),
		...(html !== undefined && { html }),
		attachments,
		inReplyTo: h('in-reply-to') || undefined,
		references: h('references') || undefined
	};
	const raw = buildMime(mime);
	if (f.dryRun) {
		const s = summarize(`update draft ${draftId}`, mime, m.threadId);
		if (f.json) console.log(JSON.stringify({ dryRun: true, ...s }));
		else printSummary(s);
		return;
	}
	const u = await api.updateDraft(draftId, raw, m.threadId);
	out(
		{ draft: u.id, messageId: u.message?.id, threadId: u.message?.threadId },
		f.json,
		`Draft ${u.id} updated (message ${u.message?.id})`
	);
}

export async function runDraft(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gmail-api draft list [-m <n>] [-q <query>] [-j]
  $ gmail-api draft get <draft-id> [-j] [-F] [-H]
  $ gmail-api draft create [compose options] [--reply <id> | --reply-all <id> | --forward <id>]
  $ gmail-api draft update <draft-id> [compose options] [--clear-attachments]
  $ gmail-api draft delete <draft-id> --yes
  $ gmail-api draft send <draft-id> --yes

Draft ids differ from message ids; take them from "draft list" / "draft create".
update replaces only the fields you pass (to/cc/bcc/subject/body); --body
replaces the whole body (use --html for HTML); existing attachments are kept,
--attach adds more, --clear-attachments drops them.
${composeHelp}
Options
  --max, -m <n>        list: max drafts (default 20)
  --query, -q <q>      list: Gmail query
  --full, -F           get: do not truncate body (${BODY_MAX} chars)
  --html-body          get: include bodyHtml
  --clear-attachments  update: drop existing attachments
  --reply|--reply-all|--forward <message-id>   create: build from a message
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv: foldStdinArgs(argv),
			flags: {
				...compose,
				max: { type: 'number', shortFlag: 'm', default: 20 },
				query: { type: 'string', shortFlag: 'q', default: '' },
				full: { type: 'boolean', shortFlag: 'F', default: false },
				htmlBody: { type: 'boolean', default: false },
				clearAttachments: { type: 'boolean', default: false },
				reply: { type: 'string' },
				replyAll: { type: 'string' },
				forward: { type: 'string' }
			}
		}
	);
	if (flags.help) showHelp(0);
	const [sub, id] = input;
	await wrap(`draft ${sub ?? ''}`.trim(), async () => {
		if (sub === 'list') {
			const drafts = await api.listDrafts(flags.max, flags.query || undefined);
			const rows: DraftView[] = [];
			for (const d of drafts) {
				const m = await api.getMessage(d.messageId, 'metadata');
				rows.push({
					id: d.id,
					messageId: d.messageId,
					threadId: d.threadId,
					...headerView(m),
					snippet: m.snippet ?? ''
				});
			}
			if (flags.json)
				console.log(
					JSON.stringify({
						drafts: rows.map(({ cc, bcc, ...r }) => ({
							...r,
							...(cc && { cc }),
							...(bcc && { bcc })
						}))
					})
				);
			else if (!rows.length) console.log('No drafts.');
			else
				for (const r of rows)
					console.log(`${r.id} to:${r.to || '-'} ${r.subject || '(no subject)'}`);
		} else if (sub === 'get') {
			if (!id) exit('Provide draft id');
			const d = await api.getDraft(id);
			const m = d.message;
			if (!m) throw new Error('Draft has no message');
			const bodies = extractBodies(m.payload);
			const atts = collectAttachments(m.payload).map((a) => ({
				filename: a.filename,
				mimeType: a.mimeType,
				size: a.size
			}));
			const body = trunc(plainBody(bodies), flags.full);
			const v = {
				id: d.id,
				messageId: m.id,
				threadId: m.threadId,
				...headerView(m),
				bodyText: body.text,
				...('truncated' in body && { truncated: true, bodyLength: body.length }),
				...(flags.htmlBody && bodies.html && { bodyHtml: bodies.html }),
				...(atts.length && { attachments: atts })
			};
			if (flags.json) console.log(JSON.stringify(v));
			else {
				console.log(`Draft: ${v.id} (message ${v.messageId}, thread ${v.threadId})`);
				console.log(`To: ${v.to}`);
				if (v.cc) console.log(`Cc: ${v.cc}`);
				if (v.bcc) console.log(`Bcc: ${v.bcc}`);
				console.log(`Subject: ${v.subject}`);
				for (const a of atts) console.log(`Attach: ${a.filename} (${a.mimeType}, ${a.size} bytes)`);
				console.log();
				console.log(v.bodyText);
			}
		} else if (sub === 'create') {
			if (input.length > 1) exit(`Unexpected argument "${id}"`);
			const given = [flags.reply, flags.replyAll, flags.forward].filter(Boolean);
			if (given.length > 1) exit('Pass only one of --reply / --reply-all / --forward');
			const kind: Kind = flags.reply
				? 'reply'
				: flags.replyAll
					? 'reply-all'
					: flags.forward
						? 'forward'
						: 'new';
			await deliver('draft', kind, flags.reply ?? flags.replyAll ?? flags.forward, {
				...flags,
				draft: true
			});
		} else if (sub === 'update') {
			if (!id) exit('Provide draft id');
			await draftEdit(id, flags);
		} else if (sub === 'delete') {
			if (!id) exit('Provide draft id');
			requireYes(flags, 'delete draft');
			if (flags.dryRun)
				return out(
					{ dryRun: true, wouldDelete: id },
					flags.json,
					`DRY RUN: would delete draft ${id}`
				);
			await api.deleteDraft(id);
			out({ deleted: id }, flags.json, `Deleted draft ${id}`);
		} else if (sub === 'send') {
			if (!id) exit('Provide draft id');
			requireYes(flags, 'send draft');
			if (flags.dryRun) {
				const d = await api.getDraft(id);
				const m = d.message;
				const v = { dryRun: true, wouldSend: id, ...(m && headerView(m)) };
				return out(
					v,
					flags.json,
					`DRY RUN: would SEND draft ${id} to ${v.to ?? '?'} subject "${v.subject ?? ''}"`
				);
			}
			const m = await api.sendDraft(id);
			out(
				{ sent: true, id: m.id, threadId: m.threadId },
				flags.json,
				`Sent ${m.id} (thread ${m.threadId})`
			);
		} else showHelp(1);
	});
}

// ---------- edit existing message ----------

export async function runEdit(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gmail-api edit <message-id> [compose options]
  $ gmail-api edit <message-id> --replace [--trash-original] [compose options]

Gmail messages are IMMUTABLE. What this does:
  - Draft message id: edits the draft in place (same as "draft update").
  - Sent/received message: refuses unless --replace. --replace inserts a NEW
    modified copy (messages.insert; same thread, same labels, original Date
    header, original attachments incl. inline images) and optionally trashes the
    original (--trash-original, recoverable from Trash).
  Limits: the copy is a new message (new id; not the sender's signed
  original; nothing is delivered; other recipients keep the unedited
  mail). Inline images are copied with their Content-ID. Only subject/body/attachments
  are edited; From/To/Cc stay as in the original unless overridden.
${composeHelp}
Options
  --replace            Required for non-draft messages
  --trash-original     Move the original to Trash after inserting the copy
  --clear-attachments  Drop original attachments in the copy
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv: foldStdinArgs(argv),
			flags: {
				...compose,
				replace: { type: 'boolean', default: false },
				trashOriginal: { type: 'boolean', default: false },
				clearAttachments: { type: 'boolean', default: false }
			}
		}
	);
	if (flags.help) showHelp(0);
	const id = input[0];
	if (!id) showHelp(1);
	await wrap('edit', async () => {
		const orig = await api.getMessage(id!);
		if (orig.labelIds?.includes('DRAFT')) {
			const draftId = await api.draftIdForMessage(id!);
			if (!draftId) throw new Error('Draft not found for this message');
			return draftEdit(draftId, flags);
		}
		if (!flags.replace)
			exit(
				'Message is not a draft; Gmail messages are immutable. Pass --replace to insert a modified copy (see edit -h)'
			);
		const h = (n: string) => getHeader(orig.payload, n);
		const bodies = extractBodies(orig.payload);
		const newBody = await resolveBody(flags);
		let text = bodies.text;
		let html = bodies.html;
		if (newBody !== undefined) {
			if (flags.html) {
				html = newBody;
				text = plainBody({ html: newBody });
			} else {
				text = newBody;
				html = undefined;
			}
		}
		const keep = flags.clearAttachments
			? []
			: await api.fetchAttachments(orig, { includeInline: true });
		const attachments = [...keep, ...(await readAttachFiles(flags.attach))];
		checkSize(attachments);
		const mime = {
			from: flags.from?.trim() || h('from'),
			to: flags.to?.length ? parseAddressFlags(flags.to) : splitAddresses(h('to')),
			cc: flags.cc?.length ? parseAddressFlags(flags.cc) : splitAddresses(h('cc')),
			bcc: flags.bcc?.length ? parseAddressFlags(flags.bcc) : splitAddresses(h('bcc')),
			subject: flags.subject ?? h('subject'),
			text: text ?? (html === undefined ? '' : undefined),
			...(html !== undefined && { html }),
			attachments,
			inReplyTo: h('in-reply-to') || undefined,
			references: h('references') || undefined,
			headers: h('date') ? { Date: h('date') } : undefined
		};
		if (!mime.to.length && !mime.cc.length && !mime.bcc.length) mime.to = [h('from')];
		const raw = buildMime(mime);
		if (flags.dryRun) {
			const s = summarize(
				`insert modified copy of ${id}${flags.trashOriginal ? ' and trash original' : ''}`,
				mime,
				orig.threadId
			);
			if (flags.json) console.log(JSON.stringify({ dryRun: true, ...s }));
			else printSummary(s);
			return;
		}
		const labels = (orig.labelIds ?? []).filter((l) => l !== 'DRAFT');
		const copy = await api.insertMime(raw, {
			labelIds: labels,
			threadId: orig.threadId
		});
		if (flags.trashOriginal) await api.trashMessage(id!);
		out(
			{
				inserted: copy.id,
				threadId: copy.threadId,
				original: id,
				originalTrashed: flags.trashOriginal
			},
			flags.json,
			`Inserted ${copy.id} (thread ${copy.threadId}); original ${id}${flags.trashOriginal ? ' trashed' : ' kept'}`
		);
	});
}

// ---------- modify / trash / delete / batch ----------

type ModFlags = {
	addLabel?: string[];
	removeLabel?: string[];
	read: boolean;
	unread: boolean;
	star: boolean;
	unstar: boolean;
	archive: boolean;
	unarchive: boolean;
	spam: boolean;
	notSpam: boolean;
};

/** Translate label flags into add/remove label id lists. */
export async function labelDelta(f: ModFlags): Promise<{ add: string[]; remove: string[] }> {
	const add: string[] = [];
	const remove: string[] = [];
	// read = remove UNREAD; unread = add UNREAD
	if (f.read && f.unread) throw new Error('--read and --unread conflict');
	if (f.read) remove.push('UNREAD');
	if (f.unread) add.push('UNREAD');
	if (f.star && f.unstar) throw new Error('--star and --unstar conflict');
	if (f.star) add.push('STARRED');
	if (f.unstar) remove.push('STARRED');
	if (f.archive && f.unarchive) throw new Error('--archive and --unarchive conflict');
	if (f.archive) remove.push('INBOX');
	if (f.unarchive) add.push('INBOX');
	if (f.spam && f.notSpam) throw new Error('--spam and --not-spam conflict');
	if (f.spam) (add.push('SPAM'), remove.push('INBOX'));
	if (f.notSpam) (remove.push('SPAM'), add.push('INBOX'));
	if (f.addLabel?.length || f.removeLabel?.length) {
		const labels = await api.listLabels();
		add.push(...api.resolveLabelRefs(f.addLabel ?? [], labels));
		remove.push(...api.resolveLabelRefs(f.removeLabel ?? [], labels));
	}
	const addSet = new Set(add);
	const clash = remove.filter((l) => addSet.has(l));
	if (clash.length)
		throw new Error(
			`Conflicting label changes (add and remove): ${[...new Set(clash)].join(', ')}`
		);
	return { add: [...addSet], remove: [...new Set(remove)] };
}

const modHelp = `
Label options
  --add-label <name|id>     Add label (repeatable)
  --remove-label <name|id>  Remove label (repeatable)
  --read / --unread         Remove / add UNREAD
  --star / --unstar         Add / remove STARRED
  --archive / --unarchive   Remove / add INBOX
  --spam / --not-spam       Move to / out of Spam
`;

const idsFromInput = (input: string[]) =>
	input
		.flatMap((s) => s.split(','))
		.map((s) => s.trim())
		.filter(Boolean);

type Action = 'modify' | 'trash' | 'untrash' | 'delete';

/** Run one action over ids (batchModify for label changes). */
async function applyToIds(
	action: Action,
	ids: string[],
	delta: { add: string[]; remove: string[] },
	f: { json: boolean; dryRun: boolean }
) {
	if (!ids.length) throw new Error('No messages matched');
	const preview = {
		action,
		count: ids.length,
		ids: ids.slice(0, 20),
		...(action === 'modify' && delta)
	};
	if (f.dryRun) {
		return out(
			{ dryRun: true, ...preview },
			f.json,
			`DRY RUN: would ${action} ${ids.length} message(s): ${ids.slice(0, 20).join(' ')}${ids.length > 20 ? ' …' : ''}${action === 'modify' ? ` +[${delta.add}] -[${delta.remove}]` : ''}`
		);
	}
	if (action === 'modify') {
		if (!delta.add.length && !delta.remove.length)
			throw new Error('No label changes given (see -h)');
		if (ids.length === 1) await api.modifyMessage(ids[0]!, delta.add, delta.remove);
		else await api.batchModify(ids, delta.add, delta.remove);
	} else {
		let done = 0;
		try {
			for (const id of ids) {
				if (action === 'trash') await api.trashMessage(id);
				else if (action === 'untrash') await api.untrashMessage(id);
				else await api.deleteMessage(id);
				done++;
			}
		} catch (err) {
			const msg = err instanceof Error ? err.message : String(err);
			throw new Error(
				`${msg} (${done} of ${ids.length} already ${action}${action === 'delete' ? 'd' : 'ed'}; stopped at ${ids[done]})`
			);
		}
	}
	const past = { modify: 'modified', trash: 'trashed', untrash: 'untrashed', delete: 'deleted' }[
		action
	];
	out(
		{ [past]: ids.length, ids: ids.length <= 20 ? ids : undefined },
		f.json,
		`${past} ${ids.length} message(s)`
	);
}

async function runMessageOp(argv: string[], action: Action) {
	const permanent = action === 'delete';
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gmail-api ${action} <id...> [options]
  $ gmail-api ${action} --query "<gmail query>" [--max <n>] --yes [options]

${
	{
		modify: 'Change labels on messages (read/unread, star, archive, labels).',
		trash: 'Move messages to Trash (recoverable for 30 days).',
		untrash: 'Restore messages from Trash.',
		delete: 'PERMANENTLY delete messages (not recoverable). Requires --yes.'
	}[action]
}
Ids may be space or comma separated. With --query, matching message ids are
resolved first (default --max 100); that bulk mode requires --yes or --dry-run.
${action === 'modify' ? modHelp : ''}
Options
  --query, -q <q>   Select messages by Gmail search instead of ids
  --max, -m <n>     Cap for --query (default 100)
  --yes, -y         ${permanent ? 'Required' : 'Required for --query mode'}
  --dry-run, -n     Show what would change
  --json, -j        Compact JSON
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv: foldStdinArgs(argv),
			flags: {
				...base,
				...labelFlags,
				query: { type: 'string', shortFlag: 'q', default: '' },
				max: { type: 'number', shortFlag: 'm', default: 100 }
			}
		}
	);
	if (flags.help) showHelp(0);
	if (action !== 'modify') {
		const used = Object.keys(labelFlags).filter((k) => {
			const v = (flags as Record<string, unknown>)[k];
			return Array.isArray(v) ? v.length > 0 : Boolean(v);
		});
		if (used.length)
			exit(`${action} does not take label flags (--${used.join(', --')}); use "modify"`);
	}
	await wrap(action, async () => {
		if (permanent) requireYes(flags, 'permanently delete');
		let ids = idsFromInput(input);
		if (flags.query) {
			if (ids.length) exit('Pass either ids or --query');
			requireYes(flags, `${action} by query`);
			ids = await api.searchIds(flags.query, flags.max);
		}
		if (!ids.length) showHelp(1);
		const delta = action === 'modify' ? await labelDelta(flags) : { add: [], remove: [] };
		await applyToIds(action, ids, delta, flags);
	});
}

export const runModify = (a: string[]) => runMessageOp(a, 'modify');
export const runTrash = (a: string[]) => runMessageOp(a, 'trash');
export const runUntrash = (a: string[]) => runMessageOp(a, 'untrash');
export const runDelete = (a: string[]) => runMessageOp(a, 'delete');

/** `batch <modify|trash|untrash|delete> ...` alias for bulk operations. */
export async function runBatch(argv: string[]) {
	const [sub, ...rest] = argv;
	const map: Record<string, (a: string[]) => Promise<void>> = {
		modify: runModify,
		trash: runTrash,
		untrash: runUntrash,
		delete: runDelete
	};
	const fn = sub && map[sub];
	if (!fn) {
		console.error(
			'Usage: gmail-api batch <modify|trash|untrash|delete> (<ids...> | --query <q>) [options]'
		);
		process.exit(sub === '-h' || sub === '--help' ? 0 : 1);
	}
	await fn(rest);
}

// ---------- threads ----------

export async function runThread(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gmail-api thread modify <thread-id> [label options]
  $ gmail-api thread trash <thread-id> [--dry-run]
  $ gmail-api thread untrash <thread-id> [--dry-run]
${modHelp}
Options
  --dry-run, -n  Show what would change
  --json, -j     Compact JSON
		`.trimStart(),
		{ importMeta: import.meta, allowUnknownFlags: false, argv, flags: { ...base, ...labelFlags } }
	);
	if (flags.help) showHelp(0);
	const [sub, id] = input;
	if (!sub || !id) showHelp(1);
	await wrap(`thread ${sub}`, async () => {
		if (!['modify', 'trash', 'untrash'].includes(sub!)) exit(`Unknown thread subcommand "${sub}"`);
		const delta = sub === 'modify' ? await labelDelta(flags) : { add: [], remove: [] };
		if (flags.dryRun)
			return out(
				{ dryRun: true, thread: id, action: sub, ...delta },
				flags.json,
				`DRY RUN: would ${sub} thread ${id} +[${delta.add}] -[${delta.remove}]`
			);
		if (sub === 'modify') {
			if (!delta.add.length && !delta.remove.length) throw new Error('No label changes given');
			await api.modifyThread(id!, delta.add, delta.remove);
		} else if (sub === 'trash') await api.trashThread(id!);
		else await api.untrashThread(id!);
		out({ thread: id, done: sub }, flags.json, `Thread ${id}: ${sub} ok`);
	});
}

// ---------- labels ----------

/** Gmail only accepts colors from its fixed palette; the API reports invalid ones. */
export function parseColor(v: string): string {
	const s = v.trim().toLowerCase();
	if (!/^#[0-9a-f]{6}$/.test(s))
		throw new Error(`Bad color "${v}" (use #rrggbb from Gmail's palette)`);
	return s;
}

export async function runLabels(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ gmail-api labels [-j] [--all]
  $ gmail-api labels create <name> [--bg #rrggbb --text #rrggbb]
  $ gmail-api labels rename <label> <new name>
  $ gmail-api labels color <label> --bg #rrggbb --text #rrggbb
  $ gmail-api labels delete <label> --yes

<label> is a name (case-insensitive) or id; quote multi-word names.
Lists user labels only (--all adds system labels). Colors must come from
Gmail's fixed palette (e.g. bg #16a766 text #ffffff); others are rejected.
Deleting a label removes it from all messages (messages are kept).

Options
  --bg <hex> --text <hex>  Label colors
  --yes, -y                Required for delete
  --dry-run, -n            Preview create/rename/color/delete
  --json, -j               Compact JSON
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv: foldStdinArgs(argv),
			flags: {
				...base,
				all: { type: 'boolean', default: false },
				bg: { type: 'string' },
				text: { type: 'string' }
			}
		}
	);
	if (flags.help) showHelp(0);
	const [sub, ...rest] = input;
	await wrap('labels', async () => {
		const dry = (what: string, v: unknown) =>
			out({ dryRun: true, ...(v as object) }, flags.json, `DRY RUN: would ${what}`);
		const resolveOne = async (ref: string) => {
			const labels = await api.listLabels();
			const [id] = api.resolveLabelRefs([ref], labels);
			const l = labels.find((x) => x.id === id);
			if (!l || l.type === 'system')
				throw new Error(`"${ref}" is a system label; cannot change it`);
			return l;
		};
		const getColor = () => {
			if (!flags.bg && !flags.text) return undefined;
			if (!flags.bg || !flags.text) throw new Error('Pass both --bg and --text');
			return { backgroundColor: parseColor(flags.bg), textColor: parseColor(flags.text) };
		};
		if ((flags.bg || flags.text) && sub !== 'create' && sub !== 'color')
			exit('--bg/--text only apply to "labels create" and "labels color"');
		if (!sub) {
			const labels = (await api.listLabels()).filter((l) => flags.all || l.type !== 'system');
			if (flags.json)
				console.log(
					JSON.stringify({
						labels: labels.map((l) => ({
							id: l.id,
							name: l.name,
							...(l.type === 'system' && { system: true }),
							...(l.color && { bg: l.color.backgroundColor, text: l.color.textColor })
						}))
					})
				);
			else for (const l of labels) console.log(`${l.id} ${l.name}`);
		} else if (sub === 'create') {
			const name = rest.join(' ').trim();
			if (!name) exit('Provide a label name');
			if (flags.dryRun) return dry(`create label "${name}"`, { create: name, color: getColor() });
			const l = await api.createLabel(name, getColor());
			out({ id: l.id, name: l.name }, flags.json, `Created ${l.id} ${l.name}`);
		} else if (sub === 'rename') {
			const name = rest.slice(1).join(' ').trim();
			if (!rest[0] || !name) exit('Usage: labels rename "<label>" <new name>');
			const cur = await resolveOne(rest[0]);
			if (flags.dryRun)
				return dry(`rename "${cur.name}" to "${name}"`, { id: cur.id, rename: name });
			const l = await api.patchLabel(cur.id, { name });
			out({ id: l.id, name: l.name }, flags.json, `Renamed ${l.id} ${l.name}`);
		} else if (sub === 'color') {
			if (!rest[0] || rest.length > 1)
				exit('Usage: labels color "<label>" --bg #rrggbb --text #rrggbb');
			const color = getColor();
			if (!color) exit('Provide --bg and --text');
			const cur = await resolveOne(rest[0]);
			if (flags.dryRun) return dry(`recolor "${cur.name}"`, { id: cur.id, color });
			const l = await api.patchLabel(cur.id, { color });
			out({ id: l.id, name: l.name, color: l.color }, flags.json, `Colored ${l.id} ${l.name}`);
		} else if (sub === 'delete') {
			if (!rest[0] || rest.length > 1) exit('Usage: labels delete "<label>" --yes');
			requireYes(flags, 'delete label');
			const cur = await resolveOne(rest[0]);
			if (flags.dryRun) return dry(`delete label "${cur.name}"`, { id: cur.id, delete: cur.name });
			await api.deleteLabel(cur.id);
			out({ deleted: cur.id }, flags.json, `Deleted label ${cur.id} ${cur.name}`);
		} else exit(`Unknown labels subcommand "${sub}"`);
	});
}
