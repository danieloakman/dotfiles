#! bun
import meow from 'meow';
import { dryFlag, exit, helpFlag, rejectLeadingUnknownFlags } from './utils/cli';
import { zohoJson, zohoMutate } from './utils/zoho-http';
import { ZOHO_CRM_API_VERSION, ZOHO_REGION } from './utils/zoho-region';

/** Core modules on CRM free edition (no custom modules). */
export const CRM_MODULES = ['leads', 'contacts', 'accounts', 'deals'] as const;
export type CrmModule = (typeof CRM_MODULES)[number];

/** REST path segment (API name). */
const MODULE_API: Record<CrmModule, string> = {
	leads: 'Leads',
	contacts: 'Contacts',
	accounts: 'Accounts',
	deals: 'Deals'
};

/** Cheap default `fields` for list/search (free edition credit budget). */
export const DEFAULT_FIELDS: Record<CrmModule, string> = {
	leads: 'id,Last_Name,First_Name,Email,Company,Phone,Lead_Status',
	contacts: 'id,Last_Name,First_Name,Email,Account_Name,Phone,Mobile',
	accounts: 'id,Account_Name,Phone,Website,Industry,Billing_City',
	deals: 'id,Deal_Name,Stage,Amount,Closing_Date,Account_Name,Contact_Name'
};

/** COQL searchable text fields per module (word search via coql.READ). */
const SEARCH_FIELDS: Record<CrmModule, string[]> = {
	leads: ['Last_Name', 'First_Name', 'Email', 'Company', 'Phone'],
	contacts: ['Last_Name', 'First_Name', 'Email', 'Phone', 'Mobile'],
	accounts: ['Account_Name', 'Phone', 'Website', 'Billing_City'],
	deals: ['Deal_Name', 'Stage']
};

const crmBase = () => `${ZOHO_REGION.crmApiBase}/crm/${ZOHO_CRM_API_VERSION}`;

export function parseModule(raw: string | undefined): CrmModule {
	const m = (raw ?? '').trim().toLowerCase();
	if ((CRM_MODULES as readonly string[]).includes(m)) return m as CrmModule;
	throw new Error(`Unknown module "${raw}". Use: ${CRM_MODULES.join(', ')}`);
}

/** Parse --data JSON object for create/update. */
export function parseRecordData(raw: string): Record<string, unknown> {
	const s = raw.trim();
	if (!s) throw new Error('Provide --data with a JSON object');
	let parsed: unknown;
	try {
		parsed = JSON.parse(s);
	} catch {
		throw new Error('--data must be valid JSON');
	}
	if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
		throw new Error('--data must be a JSON object');
	}
	return parsed as Record<string, unknown>;
}

/** Flatten nested Zoho name/id objects for table cells. */
export function cellValue(v: unknown): string {
	if (v == null) return '';
	if (typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean') return String(v);
	if (typeof v === 'object') {
		const o = v as Record<string, unknown>;
		if (typeof o.name === 'string') return o.name;
		if (typeof o.id === 'string' || typeof o.id === 'number') return String(o.id);
	}
	return JSON.stringify(v);
}

export type TableOpts = { columns?: string[]; maxWidth?: number };

/** Concise TSV-ish table for --table mode. */
export function formatTable(rows: Record<string, unknown>[], opts: TableOpts = {}): string {
	if (!rows.length) return '(no records)';
	const cols =
		opts.columns ??
		Object.keys(rows[0]!)
			.filter((k) => k !== '$' && !k.startsWith('$'))
			.slice(0, 8);
	const maxW = opts.maxWidth ?? 40;
	const trunc = (s: string) => (s.length > maxW ? `${s.slice(0, maxW - 1)}…` : s);
	const header = cols.join('\t');
	const lines = rows.map((r) => cols.map((c) => trunc(cellValue(r[c]))).join('\t'));
	return [header, ...lines].join('\n');
}

export function printOut(value: unknown, table: boolean, rowsForTable?: Record<string, unknown>[]) {
	if (table) {
		const rows =
			rowsForTable ??
			(Array.isArray(value)
				? (value as Record<string, unknown>[])
				: value && typeof value === 'object' && Array.isArray((value as { data?: unknown }).data)
					? (value as { data: Record<string, unknown>[] }).data
					: null);
		if (rows) console.log(formatTable(rows));
		else console.log(typeof value === 'string' ? value : JSON.stringify(value, null, 2));
		return;
	}
	console.log(JSON.stringify(value));
}

type ListInfo = {
	per_page?: number;
	count?: number;
	page?: number;
	more_records?: boolean;
	next_page_token?: string;
};

type RecordsResponse = {
	data?: Record<string, unknown>[];
	info?: ListInfo;
};

const FIELD_NAME_RE = /^[A-Za-z][A-Za-z0-9_]*$/;
const RECORD_ID_RE = /^\d+$/;

/** Escape a literal for COQL single-quoted LIKE patterns (`'`, `\`, `%`, `_`). */
export function escapeCoqlLiteral(s: string): string {
	return s.replace(/\\/g, '\\\\').replace(/'/g, "''").replace(/%/g, '\\%').replace(/_/g, '\\_');
}

/**
 * Allowlist COQL/API field names. Rejects injection like `id) Contacts where 1=1 --`.
 * Never interpolate free-form `--fields` into COQL without this.
 */
export function parseCoqlFields(raw: string): string[] {
	const parts = raw
		.split(',')
		.map((f) => f.trim())
		.filter(Boolean);
	if (!parts.length) throw new Error('Provide at least one field name');
	for (const f of parts) {
		if (!FIELD_NAME_RE.test(f)) {
			throw new Error(
				`Invalid field name "${f}" (use /^[A-Za-z][A-Za-z0-9_]*$/; no COQL fragments)`
			);
		}
	}
	return parts;
}

/** Zoho CRM record ids are numeric; reject path-traversal / other modules. */
export function parseRecordId(raw: string | undefined): string {
	const id = (raw ?? '').trim();
	if (!RECORD_ID_RE.test(id)) {
		throw new Error(`Invalid record id "${raw ?? ''}" (digits only)`);
	}
	return id;
}

/** Build a cheap COQL word search (uses ZohoCRM.coql.READ + module READ). */
export function buildSearchCoql(
	module: CrmModule,
	word: string,
	fields: string,
	limit: number
): string {
	const api = MODULE_API[module];
	const trimmed = word.trim();
	if (!trimmed) throw new Error('Provide a search word');
	const q = escapeCoqlLiteral(trimmed);
	const select = parseCoqlFields(fields).join(', ');
	const where = SEARCH_FIELDS[module].map((f) => `${f} like '%${q}%'`).join(' or ');
	const lim = Math.min(Math.max(1, limit), 200);
	return `select ${select} from ${api} where ${where} limit ${lim}`;
}

async function listRecords(
	module: CrmModule,
	opts: { fields: string; page: number; perPage: number; pageToken?: string }
): Promise<RecordsResponse> {
	const api = MODULE_API[module];
	const fields = parseCoqlFields(opts.fields).join(',');
	return zohoJson<RecordsResponse>(crmBase(), api, {
		query: {
			fields,
			per_page: opts.perPage,
			page: opts.pageToken ? undefined : opts.page,
			page_token: opts.pageToken || undefined
		}
	});
}

async function getRecord(module: CrmModule, id: string, fields: string): Promise<RecordsResponse> {
	const safeId = parseRecordId(id);
	const fieldList = parseCoqlFields(fields).join(',');
	return zohoJson<RecordsResponse>(crmBase(), `${MODULE_API[module]}/${safeId}`, {
		query: { fields: fieldList }
	});
}

async function searchRecords(
	module: CrmModule,
	word: string,
	fields: string,
	limit: number
): Promise<RecordsResponse> {
	const select = buildSearchCoql(module, word, fields, limit);
	return zohoJson<RecordsResponse>(crmBase(), 'coql', {
		method: 'POST',
		body: { select_query: select }
	});
}

async function createRecord(
	module: CrmModule,
	data: Record<string, unknown>,
	dry: boolean
): Promise<unknown> {
	return zohoMutate(dry, crmBase(), MODULE_API[module], {
		method: 'POST',
		body: { data: [data] }
	});
}

async function updateRecord(
	module: CrmModule,
	id: string,
	data: Record<string, unknown>,
	dry: boolean
): Promise<unknown> {
	const safeId = parseRecordId(id);
	return zohoMutate(dry, crmBase(), `${MODULE_API[module]}/${safeId}`, {
		method: 'PUT',
		body: { data: [{ ...data, id: safeId }] }
	});
}

const wrap = async (label: string, fn: () => Promise<void>) => {
	try {
		await fn();
	} catch (err) {
		exit(`${label} failed: ${err instanceof Error ? err.message : err}`);
	}
};

const commonFlags = {
	...helpFlag,
	table: { type: 'boolean' as const, shortFlag: 't' as const, default: false },
	fields: { type: 'string' as const, default: '' },
	max: { type: 'number' as const, shortFlag: 'm' as const, default: 20 }
};

async function runList(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ zoho-crm list <module> [options]

Writes (create, update) take --dry-run / -n: print the request, change nothing.
Modules: ${CRM_MODULES.join(', ')}

Options
  --fields <csv>   Field API names (default: cheap set per module)
  --max, -m <n>    per_page (default 20, max 200)
  --page <n>       Page number (default 1)
  --page-token <t> Next page token from prior response
  --table, -t      Concise table instead of JSON
  --help, -h
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: {
				...commonFlags,
				page: { type: 'number', default: 1 },
				pageToken: { type: 'string', default: '' }
			}
		}
	);
	if (flags.help) showHelp(0);
	const module = parseModule(input[0]);
	const fields = flags.fields || DEFAULT_FIELDS[module];
	const perPage = Math.min(Math.max(1, flags.max), 200);
	await wrap('list', async () => {
		const res = await listRecords(module, {
			fields,
			page: flags.page,
			perPage,
			pageToken: flags.pageToken || undefined
		});
		printOut(
			{
				module,
				data: res.data ?? [],
				info: res.info,
				more: res.info?.more_records === true
			},
			flags.table,
			res.data
		);
	});
}

async function runSearch(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ zoho-crm search <module> <word...> [options]

Uses COQL (ZohoCRM.coql.READ). Does not call /search (needs ZohoSearch.securesearch.READ).

Options
  --fields <csv>   SELECT fields (default: cheap set)
  --max, -m <n>    Limit (default 20, max 200)
  --table, -t
		`.trimStart(),
		{ importMeta: import.meta, argv, allowUnknownFlags: false, flags: commonFlags }
	);
	if (flags.help) showHelp(0);
	const module = parseModule(input[0]);
	const word = input.slice(1).join(' ').trim();
	if (!word) {
		showHelp(1);
		exit('Provide a search word');
	}
	const fields = flags.fields || DEFAULT_FIELDS[module];
	const limit = Math.min(Math.max(1, flags.max), 200);
	await wrap('search', async () => {
		const res = await searchRecords(module, word, fields, limit);
		printOut({ module, query: word, data: res.data ?? [] }, flags.table, res.data);
	});
}

async function runGet(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ zoho-crm get <module> <id> [options]

Options
  --fields <csv>
  --table, -t
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: { ...helpFlag, table: commonFlags.table, fields: commonFlags.fields }
		}
	);
	if (flags.help) showHelp(0);
	const module = parseModule(input[0]);
	let id: string;
	try {
		id = parseRecordId(input[1]);
	} catch (err) {
		if (!input[1]?.trim()) {
			showHelp(1);
			exit('Provide a record id');
		}
		exit(err instanceof Error ? err.message : String(err));
	}
	const fields = flags.fields || DEFAULT_FIELDS[module];
	await wrap('get', async () => {
		const res = await getRecord(module, id, fields);
		const row = res.data?.[0];
		printOut(row ?? { data: res.data }, flags.table, row ? [row] : []);
	});
}

async function runCreate(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ zoho-crm create <module> --data '<json object>' [options]

Options
  --data <json>    Record fields (required)
  --dry-run, -n    Print the request; create nothing
  --table, -t
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: {
				...helpFlag,
				...dryFlag,
				table: commonFlags.table,
				data: { type: 'string', default: '' }
			}
		}
	);
	if (flags.help) showHelp(0);
	const module = parseModule(input[0]);
	let data: Record<string, unknown>;
	try {
		data = parseRecordData(flags.data);
	} catch (err) {
		exit(err instanceof Error ? err.message : String(err));
	}
	await wrap('create', async () => {
		const res = await createRecord(module, data, flags.dryRun);
		if (!flags.dryRun) printOut(res, flags.table);
	});
}

async function runUpdate(argv: string[]) {
	const { flags, input, showHelp } = meow(
		`
Usage
  $ zoho-crm update <module> <id> --data '<json object>' [options]

Options
  --data <json>    Fields to update (required)
  --dry-run, -n    Print the request; change nothing
  --table, -t
		`.trimStart(),
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv,
			flags: {
				...helpFlag,
				...dryFlag,
				table: commonFlags.table,
				data: { type: 'string', default: '' }
			}
		}
	);
	if (flags.help) showHelp(0);
	const module = parseModule(input[0]);
	let id: string;
	try {
		id = parseRecordId(input[1]);
	} catch (err) {
		if (!input[1]?.trim()) {
			showHelp(1);
			exit('Provide a record id');
		}
		exit(err instanceof Error ? err.message : String(err));
	}
	let data: Record<string, unknown>;
	try {
		data = parseRecordData(flags.data);
	} catch (err) {
		exit(err instanceof Error ? err.message : String(err));
	}
	await wrap('update', async () => {
		const res = await updateRecord(module, id, data, flags.dryRun);
		if (!flags.dryRun) printOut(res, flags.table);
	});
}

const runners: Record<string, (argv: string[]) => Promise<void>> = {
	list: runList,
	search: runSearch,
	get: runGet,
	create: runCreate,
	update: runUpdate
};

if (import.meta.main) {
	rejectLeadingUnknownFlags(process.argv.slice(2));
	const cli = meow(
		`
Usage
  $ zoho-crm <command> ...

Commands (no delete)
  list <module>              List records (fields + paging)
  search <module> <word...>  COQL word search
  get <module> <id>          One record
  create <module> --data {}  Insert
  update <module> <id> --data {}  Update

Writes (create, update) take --dry-run / -n: print the request, change nothing.
Modules: ${CRM_MODULES.join(', ')}
Region: ${ZOHO_REGION.id} (${ZOHO_REGION.crmApiBase})
Output: JSON by default; --table / -t for a concise table.

Examples
  $ zoho-crm list leads -m 10
  $ zoho-crm search contacts alice
  $ zoho-crm get deals 1234567890
  $ zoho-crm create leads --data '{"Last_Name":"Doe","Company":"Acme"}'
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
