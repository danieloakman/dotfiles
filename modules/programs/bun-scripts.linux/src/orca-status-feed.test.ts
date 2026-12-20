import { describe, expect, test as it } from 'bun:test';
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync } from 'fs';
import { tmpdir } from 'os';
import { join } from 'path';

import {
	type BotInput,
	botLink,
	buildFeed,
	mapBot,
	renderOpenPage,
	scrub,
	truncate,
	writeAtomic,
	writeOpenPages
} from './orca-status-feed';

const NOW = Date.UTC(2026, 11, 21, 12, 0, 0);

const base = (over: Partial<BotInput> = {}): BotInput => ({
	id: 'bot-1',
	name: 'Pax',
	openItems: [],
	counts: { done: 3 },
	lastItem: null,
	work: [],
	worktreeWorking: false,
	...over
});

describe('mapBot', () => {
	it('running when an item is in progress', () => {
		const bot = mapBot(
			base({
				openItems: [{ title: 'Ship feed', status: 'in_progress' }],
				counts: { in_progress: 1, waiting: 5, needs_you: 1 }
			}),
			NOW
		);
		expect(bot.status).toBe('running');
		expect(bot.detail).toBe('Ship feed | 1 needs you, 1 in progress, 5 waiting');
		expect(bot.link).toBe('orca://bot/bot-1');
	});

	it('running on active worker or worktree', () => {
		expect(mapBot(base({ work: [{ state: 'working', startedAt: NOW }] }), NOW).status).toBe(
			'running'
		);
		expect(mapBot(base({ worktreeWorking: true }), NOW).status).toBe('running');
	});

	it('waiting from counts', () => {
		const bot = mapBot(
			base({
				openItems: [{ title: 'x', status: 'needs_you' }],
				counts: { needs_you: 1, waiting: 5 }
			}),
			NOW
		);
		expect(bot).toMatchObject({ status: 'waiting', detail: '1 needs you, 5 waiting' });
	});

	it('error on recent failed worker only', () => {
		expect(mapBot(base({ work: [{ state: 'failed', startedAt: NOW - 1000 }] }), NOW).status).toBe(
			'error'
		);
		expect(
			mapBot(base({ work: [{ state: 'failed', startedAt: NOW - 24 * 3600_000 }] }), NOW).status
		).toBe('idle');
	});

	it('error when a source is unreadable', () => {
		expect(mapBot(base({ work: null }), NOW).status).toBe('error');
		expect(mapBot(base({ openItems: null }), NOW).status).toBe('error');
	});

	it('done when nothing open and last item done', () => {
		const bot = mapBot(base({ lastItem: { title: 'Fix it', status: 'done' } }), NOW);
		expect(bot).toMatchObject({ status: 'done', detail: 'done: Fix it' });
	});

	it('idle when last item canceled, or only planned items', () => {
		expect(mapBot(base({ lastItem: { title: 'x', status: 'canceled' } }), NOW).status).toBe('idle');
		const planned = mapBot(
			base({ openItems: [{ title: 'x', status: 'planned' }], counts: { planned: 2 } }),
			NOW
		);
		expect(planned).toMatchObject({ status: 'idle', detail: '2 planned' });
	});

	it('truncates name and detail', () => {
		const bot = mapBot(
			base({
				name: 'Name '.repeat(8),
				openItems: [{ title: 'word '.repeat(40), status: 'in_progress' }]
			}),
			NOW
		);
		expect(bot.name.length).toBe(24);
		expect(bot.detail.length).toBeLessThanOrEqual(80);
	});
});

describe('scrub / truncate', () => {
	it('removes pairing links, urls and long tokens', () => {
		const out = scrub('see orca://pair?x=1 and https://a.b/c?token=1 key ghp_abcdefghijklmnop0123');
		expect(out).not.toMatch(/orca:\/\/|https?:|ghp_/);
	});

	it('scrubs bot names before publishing', () => {
		const bot = mapBot(base({ name: 'orca://pair?code=abc123' }), NOW);
		expect(bot.name).toBe('[link]');
		expect(JSON.stringify(bot)).not.toContain('pair');
	});

	it('truncate flattens whitespace', () => {
		expect(truncate('a\n b', 10)).toBe('a b');
	});
});

describe('buildFeed / writeAtomic', () => {
	it('emits ISO timestamp and bots', () => {
		const feed = buildFeed([base()], new Date(NOW));
		expect(feed.updated).toBe('2026-12-21T12:00:00.000Z');
		expect(feed.bots).toHaveLength(1);
	});

	it('removes the temp file when the rename fails', () => {
		const dir = mkdtempSync(join(tmpdir(), 'osf-'));
		try {
			mkdirSync(join(dir, 'target'));
			expect(() => writeAtomic(join(dir, 'target'), 'x')).toThrow();
			expect(readdirSync(dir)).toEqual(['target']);
		} finally {
			rmSync(dir, { recursive: true, force: true });
		}
	});

	it('writes atomically without leaving temp files', () => {
		const dir = mkdtempSync(join(tmpdir(), 'osf-'));
		try {
			const file = join(dir, 'sub', 'feed.json');
			writeAtomic(file, '{"a":1}');
			writeAtomic(file, '{"a":2}');
			expect(readFileSync(file, 'utf8')).toBe('{"a":2}');
			expect(readdirSync(join(dir, 'sub'))).toEqual(['feed.json']);
		} finally {
			rmSync(dir, { recursive: true, force: true });
		}
	});
});

describe('https open links', () => {
	it('keeps the orca:// link without a link base', () => {
		expect(botLink('bot-1')).toBe('orca://bot/bot-1');
	});

	it('links to the bounce page with a link base, trailing slash tolerated', () => {
		expect(botLink('bot-1', 'https://h.ts.net/open')).toBe('https://h.ts.net/open/bot-1/');
		expect(botLink('bot-1', 'https://h.ts.net/open/')).toBe('https://h.ts.net/open/bot-1/');
		expect(mapBot(base(), NOW, 'https://h.ts.net/open').link).toBe('https://h.ts.net/open/bot-1/');
	});

	it('falls back to orca:// for ids that are not path safe', () => {
		expect(botLink('../x', 'https://h.ts.net/open')).toBe('orca://bot/../x');
		expect(() => renderOpenPage('../x')).toThrow();
	});

	it('bounce page holds only the deep link', () => {
		const html = renderOpenPage('eeed1198-ee9d');
		expect(html).toContain('href="orca://bot/eeed1198-ee9d"');
		expect(html).not.toMatch(/https?:/);
	});

	it('writes pages per bot and removes pages of bots that are gone', () => {
		const dir = mkdtempSync(join(tmpdir(), 'osf-'));
		try {
			const open = join(dir, 'open');
			writeOpenPages(open, [{ id: 'a' }, { id: 'b' }, { id: '../evil' }]);
			expect(readdirSync(open).sort()).toEqual(['a', 'b']);
			expect(readFileSync(join(open, 'a', 'index.html'), 'utf8')).toContain('orca://bot/a');
			writeOpenPages(open, [{ id: 'b' }]);
			expect(readdirSync(open)).toEqual(['b']);
		} finally {
			rmSync(dir, { recursive: true, force: true });
		}
	});
});
