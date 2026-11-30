import { randomBytes } from 'node:crypto';
import { decodeGmailBase64 } from './email';

export interface MimeAttachment {
	filename: string;
	mimeType: string;
	data: Uint8Array;
	/** Content-ID (no angle brackets) for inline parts. */
	contentId?: string;
}

export interface MimeOptions {
	from?: string;
	to: string[];
	cc?: string[];
	bcc?: string[];
	subject: string;
	text?: string;
	html?: string;
	attachments?: MimeAttachment[];
	inReplyTo?: string;
	references?: string;
	/** Extra raw headers, e.g. original Date when replacing a message. */
	headers?: Record<string, string>;
}

const CRLF = '\r\n';

function assertNoNewline(name: string, value: string) {
	if (/[\r\n]/.test(value)) throw new Error(`Newline not allowed in header ${name}`);
}

/** RFC 2047 encoded-word for non-ASCII header text. */
export function encodeHeaderText(value: string): string {
	assertNoNewline('value', value);
	// eslint-disable-next-line no-control-regex
	if (/^[\x00-\x7f]*$/.test(value)) return value;
	// Each encoded-word must be <= 75 chars: 45 bytes -> 60 base64 chars + 12 overhead.
	const words: string[] = [];
	let cur = '';
	for (const ch of value) {
		if (Buffer.byteLength(cur + ch) > 45) {
			words.push(cur);
			cur = '';
		}
		cur += ch;
	}
	if (cur) words.push(cur);
	return words.map((w) => `=?UTF-8?B?${Buffer.from(w, 'utf8').toString('base64')}?=`).join(' ');
}

/** Split an address list on top-level commas (ignores commas in quotes/angle brackets). */
export function splitAddresses(input: string): string[] {
	const out: string[] = [];
	let cur = '';
	let quoted = false;
	let angle = false;
	for (const ch of input) {
		if (ch === '"') quoted = !quoted;
		else if (!quoted && ch === '<') angle = true;
		else if (!quoted && ch === '>') angle = false;
		if (ch === ',' && !quoted && !angle) {
			if (cur.trim()) out.push(cur.trim());
			cur = '';
		} else cur += ch;
	}
	if (cur.trim()) out.push(cur.trim());
	return out;
}

/** Bare lowercase email from `Name <a@b>` or `a@b`. */
export function bareEmail(addr: string): string {
	const m = /<([^>]+)>/.exec(addr);
	return (m?.[1] ?? addr).trim().toLowerCase();
}

export function validateAddress(addr: string): string {
	assertNoNewline('address', addr);
	if (!/^[^\s<>@,;]+@[^\s<>@,;]+$/.test(bareEmail(addr))) throw new Error(`Bad address "${addr}"`);
	return addr.trim();
}

/** Encode display-name part of `Name <a@b>` if non-ASCII. */
export function encodeAddress(addr: string): string {
	const m = /^(.*?)\s*<([^>]+)>$/.exec(addr.trim());
	if (!m) return addr.trim();
	const name = m[1]!.trim().replace(/^"|"$/g, '');
	if (!name) return `<${m[2]}>`;
	// eslint-disable-next-line no-control-regex
	if (/^[\x00-\x7f]*$/.test(name)) {
		return /[",.;:()<>@\\[\]]/.test(name)
			? `"${name.replaceAll('"', '\\"')}" <${m[2]}>`
			: `${name} <${m[2]}>`;
	}
	return `${encodeHeaderText(name)} <${m[2]}>`;
}

const encodeList = (list: string[]) =>
	list.map((a) => encodeAddress(validateAddress(a))).join(', ');

function base64Lines(data: Uint8Array | string): string {
	const b64 = Buffer.from(data as Uint8Array).toString('base64');
	return (b64.match(/.{1,76}/g) ?? []).join(CRLF);
}

const boundary = (tag: string) => `=_${tag}_${randomBytes(12).toString('hex')}`;

function quoteParam(value: string): string {
	assertNoNewline('filename', value);
	return value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
}

function textPart(type: 'plain' | 'html', body: string): string {
	return [
		`Content-Type: text/${type}; charset="UTF-8"`,
		'Content-Transfer-Encoding: base64',
		'',
		base64Lines(Buffer.from(body, 'utf8'))
	].join(CRLF);
}

/** Build an RFC 5322 message (CRLF, base64 bodies). */
export function buildMime(o: MimeOptions): string {
	if (!o.to.length && !o.cc?.length && !o.bcc?.length) throw new Error('No recipients');
	const headers: string[] = [];
	const add = (k: string, v?: string) => {
		if (!v) return;
		assertNoNewline(k, v);
		headers.push(`${k}: ${v}`);
	};
	if (o.from) add('From', encodeAddress(validateAddress(o.from)));
	if (o.to.length) add('To', encodeList(o.to));
	if (o.cc?.length) add('Cc', encodeList(o.cc));
	if (o.bcc?.length) add('Bcc', encodeList(o.bcc));
	add('Subject', encodeHeaderText(o.subject));
	add('In-Reply-To', o.inReplyTo);
	add('References', o.references);
	for (const [k, v] of Object.entries(o.headers ?? {})) add(k, v);
	add('MIME-Version', '1.0');

	const text = o.text;
	const html = o.html;
	let body: string;
	let ctype: string;
	const hasBoth = text !== undefined && html !== undefined;
	const altBody = () => {
		if (!hasBoth)
			return html !== undefined ? textPart('html', html) : textPart('plain', text ?? '');
		const b = boundary('alt');
		return {
			type: `multipart/alternative; boundary="${b}"`,
			body: [`--${b}`, textPart('plain', text), `--${b}`, textPart('html', html), `--${b}--`].join(
				CRLF
			)
		};
	};
	const alt = altBody();
	const atts = o.attachments ?? [];
	if (!atts.length) {
		if (typeof alt === 'string') {
			// Single text part: its headers become message headers.
			const [ct, cte, , ...rest] = alt.split(CRLF);
			headers.push(ct!, cte!);
			body = rest.join(CRLF);
			ctype = '';
		} else {
			ctype = alt.type;
			body = alt.body;
		}
	} else {
		const b = boundary('mixed');
		ctype = `multipart/mixed; boundary="${b}"`;
		const first =
			typeof alt === 'string' ? alt : `Content-Type: ${alt.type}${CRLF}${CRLF}${alt.body}`;
		const parts = [`--${b}`, first];
		for (const a of atts) {
			const name = quoteParam(a.filename);
			const hdrs = [
				`Content-Type: ${a.mimeType || 'application/octet-stream'}; name="${name}"`,
				'Content-Transfer-Encoding: base64',
				`Content-Disposition: ${a.contentId ? 'inline' : 'attachment'}; filename="${name}"`
			];
			if (a.contentId) hdrs.push(`Content-ID: <${a.contentId}>`);
			parts.push(`--${b}`, [...hdrs, '', base64Lines(a.data)].join(CRLF));
		}
		parts.push(`--${b}--`);
		body = parts.join(CRLF);
	}
	if (ctype) headers.push(`Content-Type: ${ctype}`);
	return headers.join(CRLF) + CRLF + CRLF + body + CRLF;
}

// ---------- reading existing messages ----------

export interface ApiPart {
	filename?: string | null;
	mimeType?: string | null;
	headers?: { name: string; value: string }[];
	body?: { attachmentId?: string | null; size?: number | null; data?: string | null };
	parts?: ApiPart[];
}

export function getHeader(part: ApiPart | undefined, name: string): string {
	const n = name.toLowerCase();
	return part?.headers?.find((h) => h.name.toLowerCase() === n)?.value ?? '';
}

const decodeText = (data: string) => Buffer.from(decodeGmailBase64(data)).toString('utf8');

/** First text/plain and text/html bodies (attachments skipped). */
export function extractBodies(payload: ApiPart | undefined): { text?: string; html?: string } {
	const out: { text?: string; html?: string } = {};
	const walk = (p: ApiPart | undefined) => {
		if (!p) return;
		if (!p.body?.attachmentId && p.body?.data && !p.filename) {
			if (p.mimeType === 'text/plain' && out.text === undefined) out.text = decodeText(p.body.data);
			if (p.mimeType === 'text/html' && out.html === undefined) out.html = decodeText(p.body.data);
		}
		for (const c of p.parts ?? []) walk(c);
	};
	walk(payload);
	return out;
}

const stripTags = (html: string) =>
	html
		.replace(/<(script|style)[\s\S]*?<\/\1>/gi, '')
		.replace(/<br\s*\/?>|<\/p>|<\/div>|<\/tr>|<\/li>/gi, '\n')
		.replace(/<[^>]+>/g, '')
		.replaceAll('&nbsp;', ' ')
		.replaceAll('&lt;', '<')
		.replaceAll('&gt;', '>')
		.replaceAll('&quot;', '"')
		.replaceAll('&#39;', "'")
		.replaceAll('&amp;', '&');

/** Plain text of a message, falling back to stripped HTML. */
export function plainBody(b: { text?: string; html?: string }): string {
	return b.text ?? (b.html ? stripTags(b.html) : '');
}

export const escapeHtml = (s: string) =>
	s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

// ---------- reply / forward helpers ----------

export function prefixSubject(subject: string, prefix: 'Re' | 'Fwd'): string {
	const re = prefix === 'Re' ? /^\s*re:\s*/i : /^\s*(fwd?|fw):\s*/i;
	return re.test(subject) ? subject : `${prefix}: ${subject}`;
}

export function quoteText(text: string): string {
	return text
		.trimEnd()
		.split(/\r?\n/)
		.map((l) => `> ${l}`.trimEnd())
		.join('\n');
}

export function referencesFor(orig: { messageId: string; references: string }): string {
	return [orig.references.trim(), orig.messageId.trim()].filter(Boolean).join(' ');
}

/** Recipients for reply / reply-all, excluding self and dupes. */
export function replyRecipients(
	orig: { from: string; replyTo: string; to: string; cc: string },
	self: string,
	all: boolean
): { to: string[]; cc: string[] } {
	const me = self.toLowerCase();
	const seen = new Set<string>([me]);
	const take = (list: string[]) =>
		list.filter((a) => {
			const e = bareEmail(a);
			if (seen.has(e)) return false;
			seen.add(e);
			return true;
		});
	const primary = splitAddresses(orig.replyTo || orig.from);
	// Replying to own message: keep original recipients as To.
	const fromSelf = bareEmail(orig.from) === me;
	const to = take(fromSelf ? splitAddresses(orig.to) : primary);
	const cc = all ? take([...splitAddresses(orig.to), ...splitAddresses(orig.cc)]) : [];
	return { to, cc };
}

/** Parse "a@b, Name <c@d>" flag values (repeatable + comma-separated). */
export function parseAddressFlags(values: string[]): string[] {
	return values.flatMap(splitAddresses).map(validateAddress);
}
