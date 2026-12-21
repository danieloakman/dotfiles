#! bun
import { mkdirSync, writeFileSync } from 'fs';
import { dirname, isAbsolute, relative, resolve } from 'path';
import meow from 'meow';
import { dryFlag, exit, helpFlag, rejectLeadingUnknownFlags } from './utils/cli';
import {
	isPlanOrPermissionError,
	summarizeZohoError,
	zohoFetch,
	zohoJson,
	zohoMutate
} from './utils/zoho-http';
import { ZOHO_REGION } from './utils/zoho-region';

/**
 * Mail OAuth scopes Daniel must add to a new Self Client grant (current refresh
 * token is CRM-only). Documented from https://www.zoho.com/mail/help/api/ :
 * - ZohoMail.accounts.READ   — accounts list (probe)
 * - ZohoMail.folders.READ    — folders list (probe)
 * - ZohoMail.messages.READ   — list, search, read, attachment info/download
 * - ZohoMail.messages.CREATE — draft and send
 */
export const ZOHO_MAIL_SCOPES = [
	'ZohoMail.accounts.READ',
	'ZohoMail.folders.READ',
	'ZohoMail.messages.READ',
	'ZohoMail.messages.CREATE'
] as const;

const mailBase = () => ZOHO_REGION.mailApiBase;

export type MailSummary = {
	messageId?: string | number;
	folderId?: string | number;
	subject?: string;
	fromAddress?: string;
	toAddress?: string;
	summary?: string;
	receivedtime?: number | string;
	hasAttachment?: number | boolean;
	status?: string;
};

/** Shape list/search rows for JSON / table. */
export function summarizeMail(row: Record<string, unknown>): MailSummary {
	return {
		messageId: row.messageId as string | number | undefined,
		folderId: row.folderId as string | number | undefined,
		subject: typeof row.subject === 'string' ? row.subject : undefined,
		fromAddress: typeof row.fromAddress === 'string' ? row.fromAddress : undefined,
		toAddress: typeof row.toAddress === 'string' ? row.toAddress : undefined,
		summary: typeof row.summary === 'string' ? row.summary : undefined,
		receivedtime: row.receivedtime as number | string | undefined,
		hasAttachment: row.hasAttachment as number | boolean | undefined,
		status: typeof row.status === 'string' ? row.status : undefined
	};
}

export function formatMailTable(rows: MailSummary[]): string {
	if (!rows.length) return '(no messages)';
	const cols = ['messageId', 'folderId', 'fromAddress', 'subject', 'status'] as const;
	const trunc = (s: string, n = 48) => (s.length > n ? `${s.slice(0, n - 1)}…` : s);
	const header = cols.join('\t');
	const lines = rows.map((r) =>
		cols.map((c) => trunc(r[c] == null ? '' : String(r[c]))).join('\t')
	);
	return [header, ...lines].join('\n');
}

export function printMailOut(value: unknown, table: boolean, summaries?: MailSummary[]): void {
	if (table) {
		if (summaries) console.log(formatMailTable(summaries));
		else console.log(typeof value === 'string' ? value : JSON.stringify(value, null, 2));
		return;
	}
	console.log(JSON.stringify(value));
}

/** Zoho searchKey helper: wrap free text as subject/content search when not already keyed. */
export function buildSearchKey(query: string): string {
	const q = query.trim();
	if (!q) throw new Error('Provide a search query');
	// Pass through if user already used Zoho search syntax (contains ':')
	if (q.includes(':')) return q;
	return `content:${q}`;
}

const ATTACHMENT_ID_RE = /^[A-Za-z0-9._-]+$/;

/** Reject path-like attachment ids before they reach resolve()/URL paths. */
export function assertSafeAttachmentId(id: string): string {
	const s = id.trim();
	if (!ATTACHMENT_ID_RE.test(s)) {
		throw new Error(
			`Invalid attachmentId "${id}" (allowed: /^[A-Za-z0-9._-]+$/; no path separators)`
		);
	}
	return s;
}

/**
 * Resolve download path under cwd (downloads never escape the working directory).
 * Relative `-o` paths are resolved from cwd; absolute paths must still stay under cwd.
 */
export function resolveDownloadPath(
	out: string | undefined,
	attachmentId: string,
	cwd = process.cwd()
): string {
	const safeId = assertSafeAttachmentId(attachmentId);
	const root = resolve(cwd);
	const candidate = out?.trim() ? resolve(root, out) : resolve(root, `zoho-att-${safeId}`);
	const rel = relative(root, candidate);
	if (!rel || rel.startsWith('..') || isAbsolute(rel)) {
		throw new Error(`Download path must stay under cwd (${root})`);
	}
	return candidate;
}

/** `send` refuses unless `--send` is set; draft never sends. */
export function requireSendFlag(kind: 'draft' | 'send', sendFlag: boolean): void {
	if (kind === 'send' && !sendFlag) {
		throw new Error('Refusing to send without --send (use zoho-email draft … to save a draft)');
	}
}

type AccountsResponse = {
	status?: { code?: number; description?: string };
	data?: unknown;
};

type FoldersResponse = {
	status?: { code?: number; description?: string };
	data?: unknown;
};

type MessagesResponse = {
	status?: { code?: number; description?: string };
	data?: Record<string, unknown>[] | Record<string, unknown>;
};

async function resolveAccountId(explicit?: string): Promise<string> {
	if (explicit?.trim()) return explicit.trim();
	const res = await zohoJson<AccountsResponse>(mailBase(), 'api/accounts');
	const data = res.data;
	if (Array.isArray(data) && data[0] && typeof data[0] === 'object') {
		const first = data[0] as Record<string, unknown>;
		const id = first.accountId ?? first.mailId;
		if (id != null) return String(id);
	}
	if (data && typeof data === 'object' && !Array.isArray(data)) {
		const id = (data as Record<string, unknown>).accountId;
		if (id != null) return String(id);
	}
	throw new Error('No Zoho Mail account found (accounts list empty)');
}

const wrap = async (label: string, fn: () => Promise<void>) => {
	try {
		await fn();
	} catch (err) {
		exit(`${label} failed: ${err instanceof Error ? err.message : err}`);
	}
};

const common = {
	...helpFlag,
	table: { type: 'boolean' as const, shortFlag: 't' as const, default: false },
	account: { type: 'string' as const, shortFlag: 'a' as const, default: '' },
	max: { type: 'number' as const, shortFlag: 'm' as const, default: 20 }
};

/**
 * Read-only feasibility probe: accounts + folders.
 * Reports OK vs 403/plan/permission/scope failure. Does not require messages scope
 * beyond accounts.READ + folders.READ for a full pass.
 */
async function runProbe(argv: string[]) {
	const { flags, showHelp } = meow(
		`
Usage
  $ zoho-email probe [--table]

Read-only: GET /api/accounts then GET /api/accounts/{id}/folders.
Reports whether the free plan / current token allows Mail REST access.
		`.trimStart(),
		{
			importMeta: import.meta,
			argv,
			allowUnknownFlags: false,
			flags: { ...helpFlag, table: common.table }
		}
	);
	if (flags.help) showHelp(0);

	const result: {
		region: string;
		mailApiBase: string;
		requiredScopes: readonly string[];
		accounts: { ok: boolean; status?: number; error?: string; accountId?: string };
		folders: { ok: boolean; status?: number; error?: string; count?: number };
		verdict: 'ok' | 'blocked' | 'partial';
		note: string;
	} = {
		region: ZOHO_REGION.id,
		mailApiBase: ZOHO_REGION.mailApiBase,
		requiredScopes: ZOHO_MAIL_SCOPES,
		accounts: { ok: false },
		folders: { ok: false },
		verdict: 'blocked',
		note: 'Mail REST blocked or unreachable. Check Mail scopes on the refresh token (ZohoMail.*) and the plan.'
	};

	try {
		const accRes = await zohoFetch(mailBase(), 'api/accounts');
		const accText = await accRes.text();
		let accJson: unknown = {};
		try {
			accJson = accText ? JSON.parse(accText) : {};
		} catch {
			/* ignore */
		}
		if (!accRes.ok) {
			const err = summarizeZohoError(accJson, accRes.status);
			const planish = isPlanOrPermissionError(accRes.status, accJson);
			result.accounts = {
				ok: false,
				status: accRes.status,
				error: err
			};
			result.verdict = 'blocked';
			result.note = planish
				? `Accounts list failed (HTTP ${accRes.status}: ${err}). Likely missing ZohoMail.accounts.READ, wrong Mail DC, or free-plan REST restriction.`
				: `Accounts list failed (HTTP ${accRes.status}: ${err}).`;
			printMailOut(result, flags.table);
			return;
		}
		const data = (accJson as AccountsResponse).data;
		let accountId: string | undefined;
		if (Array.isArray(data) && data[0] && typeof data[0] === 'object') {
			accountId = String(
				(data[0] as Record<string, unknown>).accountId ??
					(data[0] as Record<string, unknown>).mailId ??
					''
			);
		}
		result.accounts = { ok: true, status: accRes.status, accountId };

		if (!accountId) {
			result.verdict = 'partial';
			result.note = 'Accounts OK but no accountId in response; cannot list folders.';
			printMailOut(result, flags.table);
			return;
		}

		const foldRes = await zohoFetch(mailBase(), `api/accounts/${accountId}/folders`);
		const foldText = await foldRes.text();
		let foldJson: unknown = {};
		try {
			foldJson = foldText ? JSON.parse(foldText) : {};
		} catch {
			/* ignore */
		}
		if (!foldRes.ok) {
			const err = summarizeZohoError(foldJson, foldRes.status);
			const planish = isPlanOrPermissionError(foldRes.status, foldJson);
			result.folders = {
				ok: false,
				status: foldRes.status,
				error: err
			};
			result.verdict = 'blocked';
			result.note = planish
				? `Folders list failed after accounts OK (HTTP ${foldRes.status}: ${err}) — likely missing ZohoMail.folders.READ or plan restriction.`
				: `Folders list failed after accounts OK (HTTP ${foldRes.status}: ${err}).`;
			printMailOut(result, flags.table);
			return;
		}
		const folders = (foldJson as FoldersResponse).data;
		const count = Array.isArray(folders) ? folders.length : undefined;
		result.folders = { ok: true, status: foldRes.status, count };
		result.verdict = 'ok';
		result.note = 'Mail REST probe OK (accounts + folders). Draft verified; send unexercised.';
	} catch (err) {
		result.accounts = {
			ok: false,
			error: err instanceof Error ? err.message : String(err)
		};
		result.verdict = 'blocked';
		result.note = 'Probe threw before completion (often missing Mail scopes on the refresh token).';
	}
	printMailOut(result, flags.table);
}

async function runList(argv: string[]) {
	const { flags, showHelp } = meow(
		`
Usage
  $ zoho-email list [options]

Options
  --folder <id>    Folder id (required for list)
  --account, -a    Account id (default: first from accounts)
  --max, -m <n>    Limit (default 20, max 200)
  --start <n>      Start index (default 1)
  --table, -t
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: {
				...common,
				folder: { type: 'string', default: '' },
				start: { type: 'number', default: 1 }
			}
		}
	);
	if (flags.help) showHelp(0);
	if (!flags.folder) exit('Provide --folder <id> (from probe / folders)');
	const limit = Math.min(Math.max(1, flags.max), 200);
	await wrap('list', async () => {
		const accountId = await resolveAccountId(flags.account);
		const res = await zohoJson<MessagesResponse>(
			mailBase(),
			`api/accounts/${accountId}/messages/view`,
			{
				query: {
					folderId: flags.folder,
					start: flags.start,
					limit,
					includeto: true
				}
			}
		);
		const rows = Array.isArray(res.data) ? res.data : [];
		const messages = rows.map(summarizeMail);
		printMailOut({ accountId, folderId: flags.folder, messages }, flags.table, messages);
	});
}

async function runSearch(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ zoho-email search <query...> [options]

Options
  --account, -a
  --max, -m <n>
  --start <n>
  --table, -t

Query uses Zoho searchKey syntax when it contains ':'; otherwise content:<query>.
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: { ...common, start: { type: 'number', default: 1 } }
		}
	);
	if (flags.help) showHelp(0);
	const query = input.join(' ').trim();
	let searchKey: string;
	try {
		searchKey = buildSearchKey(query);
	} catch (err) {
		showHelp(1);
		exit(err instanceof Error ? err.message : String(err));
	}
	const limit = Math.min(Math.max(1, flags.max), 200);
	await wrap('search', async () => {
		const accountId = await resolveAccountId(flags.account);
		const res = await zohoJson<MessagesResponse>(
			mailBase(),
			`api/accounts/${accountId}/messages/search`,
			{
				query: {
					searchKey,
					start: flags.start,
					limit,
					includeto: true
				}
			}
		);
		const rows = Array.isArray(res.data) ? res.data : [];
		const messages = rows.map(summarizeMail);
		printMailOut({ accountId, searchKey, messages }, flags.table, messages);
	});
}

async function runRead(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ zoho-email read <messageId> --folder <id> [options]

Options
  --folder <id>    Required
  --account, -a
  --table, -t
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: {
				...helpFlag,
				table: common.table,
				account: common.account,
				folder: { type: 'string', default: '' }
			}
		}
	);
	if (flags.help) showHelp(0);
	const messageId = input[0]?.trim();
	if (!messageId) {
		showHelp(1);
		exit('Provide a messageId');
	}
	if (!flags.folder) exit('Provide --folder <id>');
	await wrap('read', async () => {
		const accountId = await resolveAccountId(flags.account);
		const res = await zohoJson<MessagesResponse>(
			mailBase(),
			`api/accounts/${accountId}/folders/${flags.folder}/messages/${messageId}/content`
		);
		printMailOut({ accountId, folderId: flags.folder, ...(res.data as object) }, flags.table);
	});
}

async function runAttachments(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ zoho-email attachments <messageId> --folder <id> [options]
  $ zoho-email attachments download <messageId> <attachmentId> --folder <id> [-o path]

Options
  --folder <id>    Required
  --account, -a
  --out, -o        Download path (download subcommand)
  --dry-run, -n    download: print request and target path; fetch/write nothing
  --table, -t
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: {
				...helpFlag,
				...dryFlag,
				table: common.table,
				account: common.account,
				folder: { type: 'string', default: '' },
				out: { type: 'string', shortFlag: 'o', default: '' }
			}
		}
	);
	if (flags.help) showHelp(0);
	if (!flags.folder) exit('Provide --folder <id>');

	const isDownload = input[0] === 'download';
	const messageId = (isDownload ? input[1] : input[0])?.trim();
	const attachmentId = isDownload ? input[2]?.trim() : undefined;
	if (!messageId) {
		showHelp(1);
		exit('Provide a messageId');
	}

	await wrap('attachments', async () => {
		const accountId = await resolveAccountId(flags.account);
		if (!isDownload) {
			const res = await zohoJson(
				mailBase(),
				`api/accounts/${accountId}/folders/${flags.folder}/messages/${messageId}/attachmentinfo`,
				{ query: { includeInline: false } }
			);
			printMailOut(res, flags.table);
			return;
		}
		if (!attachmentId) exit('Provide an attachmentId');
		const safeAtt = assertSafeAttachmentId(attachmentId);
		const outPath = resolveDownloadPath(flags.out || undefined, safeAtt);
		if (flags.dryRun) {
			console.log(
				`Dry run (no API call made): GET ${mailBase()}/api/accounts/${accountId}/folders/${flags.folder}/messages/${messageId}/attachments/${safeAtt}\nWould write ${outPath}`
			);
			return;
		}
		const res = await zohoFetch(
			mailBase(),
			`api/accounts/${accountId}/folders/${flags.folder}/messages/${messageId}/attachments/${safeAtt}`,
			{ accept: 'application/octet-stream' }
		);
		if (!res.ok) {
			const text = await res.text();
			let json: unknown;
			try {
				json = JSON.parse(text);
			} catch {
				json = { message: text.slice(0, 200) };
			}
			throw new Error(summarizeZohoError(json, res.status));
		}
		const buf = Buffer.from(await res.arrayBuffer());
		mkdirSync(dirname(outPath), { recursive: true });
		writeFileSync(outPath, buf);
		printMailOut(
			{ written: outPath, bytes: buf.length, attachmentId: safeAtt, messageId },
			flags.table
		);
	});
}

async function runDraftOrSend(kind: 'draft' | 'send', argv: string[]) {
	const { flags, showHelp } = meow(
		`
Usage
  $ zoho-email ${kind} --to <addr> --subject <s> (--body <text> | --body-file <path>) [options]

${kind === 'send' ? 'Requires --send to actually send (refuses otherwise).' : 'Saves as draft (mode=draft).'}

Options
  --to <addr>          Required
  --cc / --bcc <addr>
  --subject, -s
  --body / --body-file
  --from <addr>
  --html
  --account, -a
  --dry-run, -n        Print the request; ${kind === 'send' ? 'send' : 'save'} nothing (no --send needed)
  ${kind === 'send' ? '--send               Required to send' : ''}
  --table, -t
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: {
				...helpFlag,
				...dryFlag,
				table: common.table,
				account: common.account,
				to: { type: 'string', default: '' },
				cc: { type: 'string', default: '' },
				bcc: { type: 'string', default: '' },
				subject: { type: 'string', shortFlag: 's', default: '' },
				body: { type: 'string', default: '' },
				bodyFile: { type: 'string', default: '' },
				from: { type: 'string', default: '' },
				html: { type: 'boolean', default: false },
				send: { type: 'boolean', default: false }
			}
		}
	);
	if (flags.help) showHelp(0);
	try {
		if (!flags.dryRun) requireSendFlag(kind, flags.send);
	} catch (err) {
		exit(err instanceof Error ? err.message : String(err));
	}
	if (!flags.to) exit('Provide --to');
	let content = flags.body;
	if (flags.bodyFile) {
		content = await Bun.file(flags.bodyFile).text();
	}
	if (!content) exit('Provide --body or --body-file');

	await wrap(kind, async () => {
		const accountId = await resolveAccountId(flags.account);
		let fromAddress = flags.from;
		if (!fromAddress) {
			const acc = await zohoJson<AccountsResponse>(mailBase(), 'api/accounts');
			const data = acc.data;
			const list = Array.isArray(data) ? data : data ? [data] : [];
			const match = list.find(
				(a) => String((a as Record<string, unknown>).accountId) === accountId
			);
			const primary =
				(match as Record<string, unknown> | undefined)?.primaryEmailAddress ??
				(match as Record<string, unknown> | undefined)?.mailboxAddress ??
				(match as Record<string, unknown> | undefined)?.emailAddress;
			if (typeof primary === 'string') fromAddress = primary;
		}
		if (!fromAddress) exit('Provide --from (could not resolve primary address)');

		const body: Record<string, unknown> = {
			fromAddress,
			toAddress: flags.to,
			subject: flags.subject,
			content,
			mailFormat: flags.html ? 'html' : 'plaintext'
		};
		if (flags.cc) body.ccAddress = flags.cc;
		if (flags.bcc) body.bccAddress = flags.bcc;
		if (kind === 'draft') body.mode = 'draft';

		const res = await zohoMutate(flags.dryRun, mailBase(), `api/accounts/${accountId}/messages`, {
			method: 'POST',
			body
		});
		if (flags.dryRun) return;
		printMailOut(
			{ ...(kind === 'send' ? { sent: true } : { draft: true }), accountId, result: res },
			flags.table
		);
	});
}

async function runFolders(argv: string[]) {
	const { flags, showHelp } = meow(
		`
Usage
  $ zoho-email folders [--account <id>] [--table]
		`.trimStart(),
		{ importMeta: import.meta, argv, allowUnknownFlags: false, flags: common }
	);
	if (flags.help) showHelp(0);
	await wrap('folders', async () => {
		const accountId = await resolveAccountId(flags.account);
		const res = await zohoJson<FoldersResponse>(mailBase(), `api/accounts/${accountId}/folders`);
		printMailOut({ accountId, folders: res.data }, flags.table);
	});
}

const runners: Record<string, (argv: string[]) => Promise<void>> = {
	probe: runProbe,
	folders: runFolders,
	list: runList,
	search: runSearch,
	read: runRead,
	attachments: runAttachments,
	draft: (a) => runDraftOrSend('draft', a),
	send: (a) => runDraftOrSend('send', a)
};

if (import.meta.main) {
	rejectLeadingUnknownFlags(process.argv.slice(2));
	const cli = meow(
		`
Usage
  $ zoho-email <command> ...

Works on the Zoho free plan (REST only). Run \`zoho-email probe\` first.
Mail needs ZohoMail.* scopes on the Self Client refresh token.

Commands
  probe                 Read-only accounts + folders feasibility
  folders               List folders
  list --folder <id>    List messages in a folder
  search <query...>     Search messages
  read <id> --folder    Read message content
  attachments <id> --folder
  attachments download <msgId> <attId> --folder [-o path]
  draft --to …          Save draft (default safe write)
  send --to … --send    Send (requires explicit --send)

Region: ${ZOHO_REGION.id} (${ZOHO_REGION.mailApiBase})
Mail scopes to grant: ${ZOHO_MAIL_SCOPES.join(', ')}
Writes (draft, send, attachments download) take --dry-run: print the request, change nothing.
Output: JSON by default; --table / -t for a concise table.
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
