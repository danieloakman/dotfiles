import { chmodSync, mkdirSync, readFileSync, unlinkSync, writeFileSync } from 'fs';
import { join } from 'path';
import { z } from 'zod';
import { cachedir } from './env';
import { ZOHO_PASS_PATHS, ZOHO_REGION, ZOHO_TOKEN_CACHE_NAME } from './zoho-region';

const tokenResponseSchema = z.object({
	access_token: z.string().min(1),
	expires_in: z.number().optional(),
	api_domain: z.string().optional(),
	token_type: z.string().optional()
});

const cacheSchema = z.object({
	accessToken: z.string().min(1),
	expiresAt: z.number()
});

type CachedToken = z.infer<typeof cacheSchema>;

/** In-process cache; never logged. */
let memoryCache: CachedToken | undefined;

/** Refresh ~60s early so a long request does not race expiry. */
const SKEW_MS = 60_000;
const DEFAULT_EXPIRES_S = 3600;

/** Dedicated 0700 dir under XDG cache (do not rely on cachedir() create mode). */
export function zohoTokenCacheDir(): string {
	const dir = join(cachedir(), 'zoho');
	mkdirSync(dir, { recursive: true, mode: 0o700 });
	try {
		chmodSync(dir, 0o700);
	} catch {
		/* best-effort on platforms that ignore mode */
	}
	return dir;
}

function cachePath(): string {
	return join(zohoTokenCacheDir(), ZOHO_TOKEN_CACHE_NAME);
}

function readDiskCache(): CachedToken | undefined {
	try {
		const raw = readFileSync(cachePath(), 'utf8');
		const parsed = cacheSchema.safeParse(JSON.parse(raw));
		return parsed.success ? parsed.data : undefined;
	} catch {
		return undefined;
	}
}

function writeDiskCache(token: CachedToken): void {
	zohoTokenCacheDir();
	const path = cachePath();
	writeFileSync(path, JSON.stringify(token), { mode: 0o600 });
	try {
		chmodSync(path, 0o600);
	} catch {
		/* best-effort */
	}
}

function stillValid(c: CachedToken, now = Date.now()): boolean {
	return c.expiresAt - SKEW_MS > now;
}

/**
 * Read a single pass entry via `pass show` (stdout only). Never logs the value.
 * Secrets must not appear in argv beyond the pass path itself.
 */
export async function passShow(path: string): Promise<string> {
	const proc = Bun.spawn(['pass', 'show', path], {
		stdout: 'pipe',
		stderr: 'pipe',
		env: process.env
	});
	const [stdout, stderr, code] = await Promise.all([
		new Response(proc.stdout).text(),
		new Response(proc.stderr).text(),
		proc.exited
	]);
	if (code !== 0) {
		const hint = stderr.trim().split('\n')[0] || `exit ${code}`;
		throw new Error(`pass show failed for ${path}: ${hint}`);
	}
	const value = stdout.split('\n')[0]?.trim() ?? '';
	if (!value) throw new Error(`pass show returned empty value for ${path}`);
	return value;
}

export type ZohoCreds = {
	clientId: string;
	clientSecret: string;
	refreshToken: string;
};

export async function loadZohoCreds(): Promise<ZohoCreds> {
	const [clientId, clientSecret, refreshToken] = await Promise.all([
		passShow(ZOHO_PASS_PATHS.clientId),
		passShow(ZOHO_PASS_PATHS.clientSecret),
		passShow(ZOHO_PASS_PATHS.refreshToken)
	]);
	return { clientId, clientSecret, refreshToken };
}

/** Join application/x-www-form-urlencoded body with `&` (Zoho token endpoint). */
export function formBody(params: Record<string, string>): string {
	return Object.entries(params)
		.map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`)
		.join('&');
}

export async function refreshAccessToken(creds: ZohoCreds): Promise<CachedToken> {
	const body = formBody({
		refresh_token: creds.refreshToken,
		client_id: creds.clientId,
		client_secret: creds.clientSecret,
		grant_type: 'refresh_token'
	});
	const res = await fetch(`${ZOHO_REGION.accountsBase}/oauth/v2/token`, {
		method: 'POST',
		headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
		body
	});
	const text = await res.text();
	let json: unknown;
	try {
		json = JSON.parse(text);
	} catch {
		throw new Error(`Zoho token refresh: non-JSON response (HTTP ${res.status})`);
	}
	const parsed = tokenResponseSchema.safeParse(json);
	if (!res.ok || !parsed.success) {
		const errObj = json && typeof json === 'object' ? (json as Record<string, unknown>) : {};
		const msg =
			typeof errObj.error === 'string'
				? errObj.error
				: typeof errObj.error_description === 'string'
					? errObj.error_description
					: `HTTP ${res.status}`;
		throw new Error(`Zoho token refresh failed: ${msg}`);
	}
	const expiresIn = parsed.data.expires_in ?? DEFAULT_EXPIRES_S;
	const token: CachedToken = {
		accessToken: parsed.data.access_token,
		expiresAt: Date.now() + expiresIn * 1000
	};
	memoryCache = token;
	writeDiskCache(token);
	return token;
}

/** Return a valid access token (memory → disk → refresh). Never prints the token. */
export async function getAccessToken(): Promise<string> {
	if (memoryCache && stillValid(memoryCache)) return memoryCache.accessToken;
	const disk = readDiskCache();
	if (disk && stillValid(disk)) {
		memoryCache = disk;
		return disk.accessToken;
	}
	const creds = await loadZohoCreds();
	const fresh = await refreshAccessToken(creds);
	return fresh.accessToken;
}

/** Authorization header value for Zoho CRM / Mail APIs. */
export async function zohoAuthHeader(): Promise<string> {
	const token = await getAccessToken();
	return `Zoho-oauthtoken ${token}`;
}

/** Clear in-memory cache (tests). */
export function clearZohoTokenMemory(): void {
	memoryCache = undefined;
}

/** Drop memory + disk token so the next getAccessToken() refreshes. */
export function clearZohoTokenCache(): void {
	memoryCache = undefined;
	try {
		unlinkSync(cachePath());
	} catch {
		/* absent is fine */
	}
}
