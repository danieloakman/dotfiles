import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { z } from 'zod';
import { decodeGmailBase64, collectAttachments } from './email';
import { gwsJson } from './gws';
import type { ApiPart, MimeAttachment } from './gmail-mime';

const partSchema: z.ZodType<ApiPart> = z.lazy(() =>
	z.object({
		filename: z.string().nullable().optional(),
		mimeType: z.string().nullable().optional(),
		headers: z.array(z.object({ name: z.string(), value: z.string() })).optional(),
		body: z
			.object({
				attachmentId: z.string().nullable().optional(),
				size: z.number().nullable().optional(),
				data: z.string().nullable().optional()
			})
			.optional(),
		parts: z.array(partSchema).optional()
	})
);

const messageSchema = z.object({
	id: z.string(),
	threadId: z.string().optional(),
	labelIds: z.array(z.string()).optional(),
	snippet: z.string().optional(),
	internalDate: z.string().optional(),
	payload: partSchema.optional()
});
export type ApiMessage = z.infer<typeof messageSchema>;

const labelSchema = z.object({
	id: z.string(),
	name: z.string(),
	type: z.string().optional(),
	color: z.object({ textColor: z.string(), backgroundColor: z.string() }).optional()
});
export type ApiLabel = z.infer<typeof labelSchema>;

const draftSchema = z.object({ id: z.string(), message: messageSchema.optional() });
export type ApiDraft = z.infer<typeof draftSchema>;

const U = { userId: 'me' };
const p = (extra: Record<string, unknown> = {}) => JSON.stringify({ ...U, ...extra });

// ---------- upload helper (RFC 822 via media upload: avoids argv size limits) ----------

async function withMimeFile<T>(
	mime: string,
	fn: (path: string, cwd: string) => Promise<T>
): Promise<T> {
	const dir = await mkdtemp(join(tmpdir(), 'gmail-api-'));
	try {
		await writeFile(join(dir, 'message.eml'), mime, { mode: 0o600 });
		// gws requires the upload path to be inside its cwd.
		return await fn('message.eml', dir);
	} finally {
		await rm(dir, { recursive: true, force: true });
	}
}

const uploadArgs = (path: string, meta?: unknown) => [
	...(meta ? ['--json', JSON.stringify(meta)] : []),
	'--upload',
	path,
	'--upload-content-type',
	'message/rfc822'
];

// ---------- profile ----------

let selfEmail: string | undefined;
export async function myEmail(): Promise<string> {
	selfEmail ??= (
		await gwsJson(
			['gmail', 'users', 'getProfile', '--params', p()],
			z.object({ emailAddress: z.string() })
		)
	).emailAddress;
	return selfEmail;
}

// ---------- messages ----------

export const getMessage = (id: string, format: 'full' | 'metadata' | 'minimal' = 'full') =>
	gwsJson(['gmail', 'users', 'messages', 'get', '--params', p({ id, format })], messageSchema);

export async function sendMime(mime: string, threadId?: string): Promise<ApiMessage> {
	return withMimeFile(mime, (path, cwd) =>
		gwsJson(
			[
				'gmail',
				'users',
				'messages',
				'send',
				'--params',
				p(),
				...uploadArgs(path, threadId && { threadId })
			],
			messageSchema,
			cwd
		)
	);
}

/** messages.insert: creates a copy directly in the mailbox (no delivery). */
export async function insertMime(
	mime: string,
	opts: { labelIds?: string[]; threadId?: string }
): Promise<ApiMessage> {
	return withMimeFile(mime, (path, cwd) =>
		gwsJson(
			[
				'gmail',
				'users',
				'messages',
				'insert',
				'--params',
				p({ internalDateSource: 'dateHeader' }),
				...uploadArgs(path, { labelIds: opts.labelIds ?? [], threadId: opts.threadId })
			],
			messageSchema,
			cwd
		)
	);
}

export const modifyMessage = (id: string, add: string[], remove: string[]) =>
	gwsJson(
		[
			'gmail',
			'users',
			'messages',
			'modify',
			'--params',
			p({ id }),
			'--json',
			JSON.stringify({ addLabelIds: add, removeLabelIds: remove })
		],
		messageSchema
	);

export async function batchModify(ids: string[], add: string[], remove: string[]): Promise<void> {
	for (let i = 0; i < ids.length; i += 1000) {
		await gwsJson(
			[
				'gmail',
				'users',
				'messages',
				'batchModify',
				'--params',
				p(),
				'--json',
				JSON.stringify({ ids: ids.slice(i, i + 1000), addLabelIds: add, removeLabelIds: remove })
			],
			z.unknown()
		);
	}
}

export const trashMessage = (id: string) =>
	gwsJson(['gmail', 'users', 'messages', 'trash', '--params', p({ id })], messageSchema);
export const untrashMessage = (id: string) =>
	gwsJson(['gmail', 'users', 'messages', 'untrash', '--params', p({ id })], messageSchema);
export const deleteMessage = (id: string) =>
	gwsJson(['gmail', 'users', 'messages', 'delete', '--params', p({ id })], z.unknown());

/** Message ids matching a Gmail query, up to `max` (includes spam/trash only if the query says so). */
export async function searchIds(query: string, max: number): Promise<string[]> {
	const ids: string[] = [];
	let pageToken: string | undefined;
	do {
		const page = await gwsJson(
			[
				'gmail',
				'users',
				'messages',
				'list',
				'--params',
				p({
					q: query,
					maxResults: Math.min(500, max - ids.length),
					...(pageToken && { pageToken })
				})
			],
			z.object({
				messages: z.array(z.object({ id: z.string() })).optional(),
				nextPageToken: z.string().optional()
			})
		);
		ids.push(...(page.messages ?? []).map((m) => m.id));
		pageToken = page.nextPageToken;
	} while (pageToken && ids.length < max);
	return ids.slice(0, max);
}

// ---------- attachments ----------

/** Download all (or only non-inline) attachment bytes of a message for re-attaching. */
export async function fetchAttachments(
	msg: ApiMessage,
	opts: { includeInline: boolean }
): Promise<MimeAttachment[]> {
	const out: MimeAttachment[] = [];
	for (const a of collectAttachments(msg.payload)) {
		if (a.inline && !opts.includeInline) continue;
		const data = await gwsJson(
			[
				'gmail',
				'users',
				'messages',
				'attachments',
				'get',
				'--params',
				p({ messageId: msg.id, id: a.id })
			],
			z.object({ data: z.string() })
		);
		out.push({
			filename: a.filename,
			mimeType: a.mimeType,
			data: decodeGmailBase64(data.data),
			contentId: a.contentId
		});
	}
	return out;
}

// ---------- drafts ----------

export const listDrafts = async (max: number, query?: string) => {
	const out: { id: string; messageId: string; threadId: string }[] = [];
	let pageToken: string | undefined;
	do {
		const page = await gwsJson(
			[
				'gmail',
				'users',
				'drafts',
				'list',
				'--params',
				p({
					maxResults: Math.min(100, max - out.length),
					...(query && { q: query }),
					...(pageToken && { pageToken })
				})
			],
			z.object({
				drafts: z
					.array(
						z.object({
							id: z.string(),
							message: z.object({ id: z.string(), threadId: z.string() }).optional()
						})
					)
					.optional(),
				nextPageToken: z.string().optional()
			})
		);
		for (const d of page.drafts ?? [])
			out.push({ id: d.id, messageId: d.message?.id ?? '', threadId: d.message?.threadId ?? '' });
		pageToken = page.nextPageToken;
	} while (pageToken && out.length < max);
	return out.slice(0, max);
};

export const getDraft = (id: string) =>
	gwsJson(['gmail', 'users', 'drafts', 'get', '--params', p({ id, format: 'full' })], draftSchema);

export const createDraft = (mime: string, threadId?: string) =>
	withMimeFile(mime, (path, cwd) =>
		gwsJson(
			[
				'gmail',
				'users',
				'drafts',
				'create',
				'--params',
				p(),
				...uploadArgs(path, threadId && { message: { threadId } })
			],
			draftSchema,
			cwd
		)
	);

export const updateDraft = (id: string, mime: string, threadId?: string) =>
	withMimeFile(mime, (path, cwd) =>
		gwsJson(
			[
				'gmail',
				'users',
				'drafts',
				'update',
				'--params',
				p({ id }),
				...uploadArgs(path, { id, message: { ...(threadId && { threadId }) } })
			],
			draftSchema,
			cwd
		)
	);

export const deleteDraft = (id: string) =>
	gwsJson(['gmail', 'users', 'drafts', 'delete', '--params', p({ id })], z.unknown());

export const sendDraft = (id: string) =>
	gwsJson(
		['gmail', 'users', 'drafts', 'send', '--params', p(), '--json', JSON.stringify({ id })],
		messageSchema
	);

/** Draft id for a message id (drafts have separate ids); undefined if not a draft. */
export async function draftIdForMessage(messageId: string): Promise<string | undefined> {
	let pageToken: string | undefined;
	do {
		const page = await gwsJson(
			[
				'gmail',
				'users',
				'drafts',
				'list',
				'--params',
				p({ maxResults: 100, ...(pageToken && { pageToken }) })
			],
			z.object({
				drafts: z
					.array(z.object({ id: z.string(), message: z.object({ id: z.string() }).optional() }))
					.optional(),
				nextPageToken: z.string().optional()
			})
		);
		const hit = page.drafts?.find((d) => d.message?.id === messageId);
		if (hit) return hit.id;
		pageToken = page.nextPageToken;
	} while (pageToken);
	return undefined;
}

// ---------- threads ----------

export const modifyThread = (id: string, add: string[], remove: string[]) =>
	gwsJson(
		[
			'gmail',
			'users',
			'threads',
			'modify',
			'--params',
			p({ id }),
			'--json',
			JSON.stringify({ addLabelIds: add, removeLabelIds: remove })
		],
		z.unknown()
	);
export const trashThread = (id: string) =>
	gwsJson(['gmail', 'users', 'threads', 'trash', '--params', p({ id })], z.unknown());
export const untrashThread = (id: string) =>
	gwsJson(['gmail', 'users', 'threads', 'untrash', '--params', p({ id })], z.unknown());

// ---------- labels ----------

export async function listLabels(): Promise<ApiLabel[]> {
	const r = await gwsJson(
		['gmail', 'users', 'labels', 'list', '--params', p()],
		z.object({ labels: z.array(labelSchema).optional() })
	);
	return r.labels ?? [];
}

export const createLabel = (name: string, color?: { textColor: string; backgroundColor: string }) =>
	gwsJson(
		[
			'gmail',
			'users',
			'labels',
			'create',
			'--params',
			p(),
			'--json',
			JSON.stringify({
				name,
				labelListVisibility: 'labelShow',
				messageListVisibility: 'show',
				...(color && { color })
			})
		],
		labelSchema
	);

export const patchLabel = (id: string, body: Record<string, unknown>) =>
	gwsJson(
		['gmail', 'users', 'labels', 'patch', '--params', p({ id }), '--json', JSON.stringify(body)],
		labelSchema
	);

export const deleteLabel = (id: string) =>
	gwsJson(['gmail', 'users', 'labels', 'delete', '--params', p({ id })], z.unknown());

const SYSTEM_LABELS = new Set([
	'INBOX',
	'SENT',
	'DRAFT',
	'TRASH',
	'SPAM',
	'UNREAD',
	'STARRED',
	'IMPORTANT',
	'CHAT',
	'CATEGORY_PERSONAL',
	'CATEGORY_SOCIAL',
	'CATEGORY_PROMOTIONS',
	'CATEGORY_UPDATES',
	'CATEGORY_FORUMS'
]);

/** Resolve label names (case-insensitive) or ids to ids. System labels pass through uppercase. */
export function resolveLabelRefs(refs: string[], labels: ApiLabel[]): string[] {
	return refs.map((raw) => {
		const r = raw.trim();
		const byId = labels.find((l) => l.id === r);
		if (byId) return byId.id;
		if (SYSTEM_LABELS.has(r.toUpperCase())) return r.toUpperCase();
		const byName = labels.filter((l) => l.name.toLowerCase() === r.toLowerCase());
		if (byName.length === 1) return byName[0]!.id;
		if (byName.length > 1) throw new Error(`Ambiguous label "${r}"`);
		throw new Error(`No label "${r}" (see: gmail-api labels)`);
	});
}
