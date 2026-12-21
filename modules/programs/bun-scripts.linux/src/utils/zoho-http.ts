import { clearZohoTokenCache, zohoAuthHeader } from './zoho-auth';

export type ZohoRequestInit = {
	method?: string;
	query?: Record<string, string | number | boolean | undefined>;
	body?: unknown;
	/** Accept header override (e.g. attachment download). */
	accept?: string;
	/** Return raw Response (binary downloads). */
	raw?: boolean;
	/** Internal: already retried after clearing a rejected cached token. */
	_retried401?: boolean;
};

function buildUrl(base: string, path: string, query?: ZohoRequestInit['query']): string {
	const url = new URL(
		path.startsWith('http') ? path : `${base.replace(/\/$/, '')}/${path.replace(/^\//, '')}`
	);
	if (query) {
		for (const [k, v] of Object.entries(query)) {
			if (v === undefined || v === '') continue;
			url.searchParams.set(k, String(v));
		}
	}
	return url.toString();
}

/**
 * Authenticated Zoho HTTP call. Does not log request/response bodies that may contain secrets.
 * On HTTP 401, clears the token cache, refreshes once, and retries the request once.
 */
export async function zohoFetch(
	apiBase: string,
	path: string,
	init: ZohoRequestInit = {}
): Promise<Response> {
	const headers: Record<string, string> = {
		Authorization: await zohoAuthHeader(),
		Accept: init.accept ?? 'application/json'
	};
	let body: string | undefined;
	if (init.body !== undefined) {
		headers['Content-Type'] = 'application/json';
		body = JSON.stringify(init.body);
	}
	const res = await fetch(buildUrl(apiBase, path, init.query), {
		method: init.method ?? (init.body !== undefined ? 'POST' : 'GET'),
		headers,
		body
	});
	if (res.status === 401 && !init._retried401) {
		clearZohoTokenCache();
		await res.arrayBuffer().catch(() => undefined);
		return zohoFetch(apiBase, path, { ...init, _retried401: true });
	}
	return res;
}

export async function zohoJson<T = unknown>(
	apiBase: string,
	path: string,
	init: ZohoRequestInit = {}
): Promise<T> {
	const res = await zohoFetch(apiBase, path, init);
	const text = await res.text();
	let json: unknown;
	try {
		json = text ? JSON.parse(text) : {};
	} catch {
		throw new Error(`Zoho API non-JSON (HTTP ${res.status}) at ${path}`);
	}
	if (!res.ok) {
		const msg = summarizeZohoError(json, res.status);
		throw new Error(msg);
	}
	return json as T;
}

/** Compact error string for CLI (no tokens). */
export function summarizeZohoError(json: unknown, status: number): string {
	if (json && typeof json === 'object') {
		const o = json as Record<string, unknown>;
		if (Array.isArray(o.data) && o.data[0] && typeof o.data[0] === 'object') {
			const first = o.data[0] as Record<string, unknown>;
			const code = typeof first.code === 'string' ? first.code : undefined;
			const message = typeof first.message === 'string' ? first.message : undefined;
			if (code || message)
				return `Zoho API ${status}: ${[code, message].filter(Boolean).join(' — ')}`;
		}
		if (o.status && typeof o.status === 'object') {
			const st = o.status as Record<string, unknown>;
			const desc = typeof st.description === 'string' ? st.description : undefined;
			const code =
				typeof st.code === 'number' || typeof st.code === 'string' ? String(st.code) : undefined;
			if (desc) return `Zoho API ${status}: ${code ? `${code} ` : ''}${desc}`;
		}
		if (typeof o.message === 'string') return `Zoho API ${status}: ${o.message}`;
		if (typeof o.error === 'string') return `Zoho API ${status}: ${o.error}`;
		if (typeof o.error_description === 'string')
			return `Zoho API ${status}: ${o.error_description}`;
	}
	return `Zoho API HTTP ${status}`;
}

/**
 * Detect free-plan / permission blocks for the Mail probe.
 * Call only when `!res.ok`. Prefers structured status/error fields over body substrings.
 */
export function isPlanOrPermissionError(status: number, json: unknown): boolean {
	if (status === 403 || status === 401) return true;
	if (!json || typeof json !== 'object') return false;
	const o = json as Record<string, unknown>;
	if (typeof o.error === 'string') {
		const e = o.error.toLowerCase();
		if (
			e.includes('unauthorized') ||
			e.includes('invalid_token') ||
			e.includes('oauth') ||
			e.includes('scope') ||
			e.includes('permission')
		)
			return true;
	}
	if (o.status && typeof o.status === 'object') {
		const st = o.status as Record<string, unknown>;
		const code = st.code;
		if (code === 401 || code === 403 || code === '401' || code === '403') return true;
		const desc = typeof st.description === 'string' ? st.description.toLowerCase() : '';
		if (
			desc.includes('permission') ||
			desc.includes('not allowed') ||
			desc.includes('unauthorized') ||
			desc.includes('forbidden')
		)
			return true;
	}
	if (Array.isArray(o.data) && o.data[0] && typeof o.data[0] === 'object') {
		const first = o.data[0] as Record<string, unknown>;
		const code = typeof first.code === 'string' ? first.code.toLowerCase() : '';
		if (code.includes('permission') || code.includes('authorization') || code.includes('scope'))
			return true;
	}
	return false;
}

/** Mutating Zoho call; with `dry`, print method, URL and body and make no call (no auth either). */
export async function zohoMutate<T = unknown>(
	dry: boolean,
	apiBase: string,
	path: string,
	init: ZohoRequestInit
): Promise<T | undefined> {
	if (!dry) return zohoJson<T>(apiBase, path, init);
	const method = init.method ?? (init.body !== undefined ? 'POST' : 'GET');
	console.log(`Dry run (no API call made): ${method} ${buildUrl(apiBase, path, init.query)}`);
	if (init.body !== undefined) console.log(JSON.stringify(init.body, null, 2));
	return undefined;
}
