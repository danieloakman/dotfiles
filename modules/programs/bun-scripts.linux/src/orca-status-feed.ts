#! bun
import { execFile } from 'child_process';
import { chmodSync, mkdirSync, renameSync, rmSync, writeFileSync } from 'fs';
import meow from 'meow';
import { dirname, join } from 'path';
import { promisify } from 'util';

import { exit, helpFlag } from './utils/cli';

const execFileAsync = promisify(execFile);

export type BotStatus = 'running' | 'idle' | 'waiting' | 'error' | 'done';

export interface FeedBot {
	id: string;
	name: string;
	status: BotStatus;
	detail: string;
	link: string;
}

export interface Feed {
	updated: string;
	bots: FeedBot[];
}

/** Subset of `orca bot item list --json` result.items[] that the feed reads. */
export interface ItemInfo {
	title: string;
	status: string;
}

export interface WorkInfo {
	state: string;
	startedAt: number;
}

/** Everything gathered for one bot; `null` marks a source that could not be read. */
export interface BotInput {
	id: string;
	name: string;
	/** Open items (Needs you, In progress, Waiting, Planned). */
	openItems: ItemInfo[] | null;
	/** Status counts across all items (open and closed). */
	counts: Record<string, number> | null;
	/** Newest item of any status, only fetched when nothing is open. */
	lastItem: ItemInfo | null;
	work: WorkInfo[] | null;
	/** Live agent/worktree state for the bot's own workspace. */
	worktreeWorking: boolean;
}

export const NAME_MAX = 24;
export const DETAIL_MAX = 80;
/** A failed worker only marks the bot as error for this long. */
export const ERROR_WINDOW_MS = 6 * 60 * 60 * 1000;
const FAILED_WORK_STATES = new Set(['failed', 'error', 'errored']);

export function truncate(text: string, max: number): string {
	const flat = text.replace(/\s+/g, ' ').trim();
	return flat.length <= max ? flat : `${flat.slice(0, max - 1).trimEnd()}…`;
}

/** Strips pairing codes, URLs with credentials and long opaque strings from free text. */
export function scrub(text: string): string {
	return text
		.replace(/orca:\/\/\S*/gi, '[link]')
		.replace(/https?:\/\/\S*/gi, '[url]')
		.replace(/\b(?:sk|pk|ghp|gho|github_pat|xox[a-z]|AKIA)[-_A-Za-z0-9]{8,}/g, '[redacted]')
		.replace(/\b[A-Za-z0-9+/_=-]{32,}\b/g, '[redacted]');
}

const COUNT_LABELS: [string, string][] = [
	['needs_you', 'needs you'],
	['in_progress', 'in progress'],
	['waiting', 'waiting'],
	['planned', 'planned']
];

export function countSummary(counts: Record<string, number>): string {
	return COUNT_LABELS.filter(([key]) => (counts[key] ?? 0) > 0)
		.map(([key, label]) => `${counts[key]} ${label}`)
		.join(', ');
}

function finish(bot: BotInput, status: BotStatus, detail: string): FeedBot {
	return {
		id: bot.id,
		name: truncate(scrub(bot.name), NAME_MAX),
		status,
		detail: truncate(scrub(detail), DETAIL_MAX),
		link: `orca://bot/${bot.id}`
	};
}

/** Priority: error > running > waiting > done > idle. */
export function mapBot(bot: BotInput, now = Date.now()): FeedBot {
	if (bot.openItems === null || bot.counts === null || bot.work === null) {
		return finish(bot, 'error', 'bot data unreadable');
	}
	const failed = bot.work.some(
		(w) => FAILED_WORK_STATES.has(w.state) && now - w.startedAt < ERROR_WINDOW_MS
	);
	if (failed) return finish(bot, 'error', 'a worker failed recently');

	const inProgress = bot.openItems.filter((i) => i.status === 'in_progress');
	const workers = bot.work.filter((w) => w.state === 'working').length;
	const summary = countSummary(bot.counts);
	if (inProgress.length > 0 || workers > 0 || bot.worktreeWorking) {
		const title = inProgress[0]?.title;
		const parts = [title ?? 'agent working'];
		if (workers > 0) parts.push(`${workers} worker${workers > 1 ? 's' : ''}`);
		const rest = bot.counts.needs_you || bot.counts.waiting ? summary : '';
		return finish(bot, 'running', [parts.join(' · '), rest].filter(Boolean).join(' | '));
	}
	if ((bot.counts.needs_you ?? 0) > 0 || (bot.counts.waiting ?? 0) > 0) {
		return finish(bot, 'waiting', summary);
	}
	if (bot.openItems.length > 0) return finish(bot, 'idle', summary);
	if (bot.lastItem?.status === 'done') return finish(bot, 'done', `done: ${bot.lastItem.title}`);
	return finish(bot, 'idle', 'nothing open');
}

export function buildFeed(bots: BotInput[], now = new Date()): Feed {
	return { updated: now.toISOString(), bots: bots.map((b) => mapBot(b, now.getTime())) };
}

/** Write via temp file + rename so readers never see a partial file. */
export function writeAtomic(path: string, data: string): void {
	mkdirSync(dirname(path), { recursive: true });
	const tmp = join(dirname(path), `.${process.pid}.tmp`);
	try {
		writeFileSync(tmp, data);
		chmodSync(tmp, 0o644);
		renameSync(tmp, path);
	} catch (e) {
		rmSync(tmp, { force: true });
		throw e;
	}
}

async function orcaJson(bin: string, args: string[]): Promise<any> {
	const { stdout } = await execFileAsync(bin, [...args, '--json'], {
		timeout: 30_000,
		maxBuffer: 256 * 1024 * 1024
	});
	const parsed = JSON.parse(stdout);
	if (parsed?.ok !== true)
		throw new Error(`orca ${args.join(' ')}: ${parsed?.error?.message ?? 'not ok'}`);
	return parsed.result;
}

async function settle<T>(fn: () => Promise<T>): Promise<T | null> {
	try {
		return await fn();
	} catch (e) {
		console.error((e as Error).message);
		return null;
	}
}

export async function collect(bin: string): Promise<BotInput[]> {
	// Bot list is required: without it keep the last good file.
	const { bots } = await orcaJson(bin, ['bot', 'list']);
	// Worktree data only sharpens the running signal; tolerate failure.
	const ps = await settle(() => orcaJson(bin, ['worktree', 'ps']));
	const worktrees: any[] = ps?.worktrees ?? [];

	return Promise.all(
		bots.map(async (b: { id: string; name: string }): Promise<BotInput> => {
			const [items, work] = await Promise.all([
				settle(() => orcaJson(bin, ['bot', 'item', 'list', '--bot', b.id])),
				settle(() => orcaJson(bin, ['bot', 'work', 'list', '--bot', b.id]))
			]);
			const openItems: ItemInfo[] | null = items
				? items.items.map((i: any) => ({ title: String(i.title ?? ''), status: String(i.status) }))
				: null;
			let lastItem: ItemInfo | null = null;
			if (openItems?.length === 0) {
				const all = await settle(() =>
					orcaJson(bin, ['bot', 'item', 'list', '--bot', b.id, '--all', '--limit', '1'])
				);
				const i = all?.items?.[0];
				if (i) lastItem = { title: String(i.title ?? ''), status: String(i.status) };
			}
			const worktreeWorking = worktrees.some(
				(w) =>
					w.displayName === b.name &&
					(w.status === 'working' || (w.agents ?? []).some((a: any) => a.state === 'working'))
			);
			return {
				id: b.id,
				name: b.name,
				openItems,
				counts: items?.counts ?? null,
				lastItem,
				work: work
					? work.items.map((w: any) => ({
							state: String(w.state),
							startedAt: Number(w.startedAt ?? 0)
						}))
					: null,
				worktreeWorking
			};
		})
	);
}

async function main() {
	const cli = meow(
		`
    -- Write a sanitized JSON status feed of Orca bots --

    Usage:
    $ orca-status-feed --out <file> [--orca <bin>]

    Options:
    --out    Output file (written atomically)
    --orca   orca CLI binary (default: orca)
    `,
		{
			importMeta: import.meta,
			flags: {
				...helpFlag,
				out: { type: 'string', isRequired: true },
				orca: { type: 'string', default: 'orca' }
			}
		}
	);
	const feed = buildFeed(await collect(cli.flags.orca));
	writeAtomic(cli.flags.out, `${JSON.stringify(feed)}\n`);
}

if (import.meta.main) {
	await main().catch((e: Error) => exit(e.message));
}
