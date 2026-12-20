import { afterAll, beforeAll, describe, expect, test as it } from 'bun:test';
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Every run uses a fake gws that logs its argv; the real Google API is never reached.
let dir: string;
let log: string;
let env: Record<string, string>;

beforeAll(() => {
	dir = mkdtempSync(join(tmpdir(), 'gcal-api-test-'));
	log = join(dir, 'calls.log');
	const fake = join(dir, 'gws');
	writeFileSync(fake, `#!/bin/sh\necho "$@" >> "${log}"\necho '{"id":"fake1","summary":"x"}'\n`);
	chmodSync(fake, 0o755);
	env = { ...process.env, GWS_BIN: fake } as Record<string, string>;
});
afterAll(() => rmSync(dir, { recursive: true, force: true }));

const calls = () => {
	try {
		return readFileSync(log, 'utf8').trim().split('\n').filter(Boolean);
	} catch {
		return [];
	}
};

async function run(...args: string[]) {
	rmSync(log, { force: true });
	const p = Bun.spawn(['bun', join(import.meta.dir, 'gcal-api.ts'), ...args], {
		env,
		stdout: 'pipe',
		stderr: 'pipe'
	});
	const [stdout, stderr, code] = await Promise.all([
		new Response(p.stdout).text(),
		new Response(p.stderr).text(),
		p.exited
	]);
	return { stdout, stderr, code, calls: calls() };
}

describe('unknown flags', () => {
	const cmds = [
		['calendars'],
		['list'],
		['search', 'x'],
		['get', 'id1'],
		['free'],
		['add', 'T', '--all-day'],
		['quick', 'lunch'],
		['edit', 'id1', '--title', 'n'],
		['delete', 'id1', '--yes']
	];
	for (const c of cmds) {
		it(`${c[0]} rejects --bogus without calling the API`, async () => {
			const r = await run(...c, '--bogus');
			expect(r.code).not.toBe(0);
			expect(r.stderr).toContain('bogus');
			expect(r.calls).toEqual([]);
		});
	}
});

describe('--dry-run', () => {
	it('is listed in -h for mutating commands', async () => {
		for (const c of ['add', 'quick', 'edit', 'delete']) {
			const r = await run(c, '-h');
			expect(r.stdout).toContain('--dry-run');
		}
	});

	it('add prints the request and makes no call', async () => {
		const r = await run('add', 'Holiday', '--all-day', '--start', '2026-12-24', '--dry-run');
		expect(r.code).toBe(0);
		expect(r.calls).toEqual([]);
		expect(r.stdout).toContain('Holiday');
		expect(r.stdout).toContain('2026-12-25');
	});

	it('add --dry-run -j emits JSON', async () => {
		const r = await run('add', 'T', '--all-day', '--start', '2026-12-24', '--dry-run', '-j');
		const v = JSON.parse(r.stdout);
		expect(v.dryRun).toBe(true);
		expect(v.wouldInsert.body.summary).toBe('T');
		expect(r.calls).toEqual([]);
	});

	it('quick makes no call', async () => {
		const r = await run('quick', 'Lunch tomorrow', '--dry-run');
		expect(r.code).toBe(0);
		expect(r.calls).toEqual([]);
		expect(r.stdout).toContain('Lunch tomorrow');
	});

	it('edit (no lookup needed) makes no call', async () => {
		const r = await run('edit', 'id1', '--title', 'New', '--dry-run');
		expect(r.code).toBe(0);
		expect(r.calls).toEqual([]);
		expect(r.stdout).toContain('New');
	});

	it('delete previews without --yes and makes no call', async () => {
		const r = await run('delete', 'id1', '--dry-run');
		expect(r.code).toBe(0);
		expect(r.calls).toEqual([]);
		expect(r.stdout).toContain('id1');
	});

	it('delete without --yes or --dry-run still refuses', async () => {
		const r = await run('delete', 'id1');
		expect(r.code).not.toBe(0);
		expect(r.calls).toEqual([]);
	});

	it('real add still calls the API once', async () => {
		const r = await run('add', 'T', '--all-day', '--start', '2026-12-24');
		expect(r.code).toBe(0);
		expect(r.calls).toHaveLength(1);
		expect(r.calls[0]).toContain('insert');
	});
});
