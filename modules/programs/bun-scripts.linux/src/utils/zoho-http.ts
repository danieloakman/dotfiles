import { zohoAuthHeader } from './zoho-auth';

export type ZohoRequestInit = {
	method?: string;
	query?: Record<string, string | number | boolean | undefined>;
	body?: unknown;
	/** Accept header override (e.g. attachment download). */
	accept?: string;
	/** Return raw Response (binary downloads). */
	raw?: boolean;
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
	}
	return `Zoho API HTTP ${status}`;
}

/** Detect free-plan / permission blocks for the Mail probe. */
export function isPlanOrPermissionError(status: number, json: unknown): boolean {
	if (status === 403 || status === 401) return true;
	if (!json || typeof json !== 'object') return false;
	const text = JSON.stringify(json).toLowerCase();
	return (
		text.includes('permission') ||
		text.includes('not allowed') ||
		text.includes('plan') ||
		text.includes('subscription') ||
		text.includes('oauth_scope') ||
		text.includes('unauthorized')
	);
}
