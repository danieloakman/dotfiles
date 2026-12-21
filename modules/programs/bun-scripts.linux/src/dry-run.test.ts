import { afterAll, beforeAll, describe, expect, test as it } from 'bun:test';
import {
	chmodSync,
	existsSync,
	mkdirSync,
	mkdtempSync,
	readFileSync,
	rmSync,
	writeFileSync
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { downloadDirFrom, downloadFilesFrom } from './3ds-backup';

// Every run uses fake binaries that log their argv and a throwaway HOME; no real service,
// message or file outside the temp dir is touched.
let dir: string;
let home: string;
let bin: string;
let log: string;
let env: Record<string, string>;

const fake = (name: string, body: string) => {
	const p = join(bin, name);
	writeFileSync(p, `#!/bin/sh\necho "${name} $@" >> "${log}"\n${body}\n`);
	chmodSync(p, 0o755);
	return p;
};

beforeAll(() => {
	dir = mkdtempSync(join(tmpdir(), 'dry-run-test-'));
	home = join(dir, 'home');
	bin = join(dir, 'bin');
	log = join(dir, 'calls.log');
	mkdirSync(home);
	mkdirSync(bin);
	// gws answers every call with a task/event-like object and one sheet row.
	const gws = fake(
		'gws',
		`echo '{"id":"t1","title":"old","values":[["Dan","1/1/2026","5","x"],["Dan","1/2/2026","6","y"]],"items":[]}'`
	);
	fake('pass', 'echo secret');
	fake('gh', 'cat >/dev/null');
	fake('orca', `echo '{"ok":true,"result":{"bots":[],"worktrees":[]}}'`);
	fake('rofi', 'echo foo');
	fake('xydotool', '');
	fake('ydotool', '');
	fake('sudo', '');
	env = {
		...process.env,
		HOME: home,
		XDG_CONFIG_HOME: join(home, '.config'),
		XDG_CACHE_HOME: join(home, '.cache'),
		PATH: `${bin}:${process.env.PATH}`,
		GWS_BIN: gws
	} as Record<string, string>;
});
afterAll(() => rmSync(dir, { recursive: true, force: true }));

const calls = () => {
	try {
		return readFileSync(log, 'utf8').trim().split('\n').filter(Boolean);
	} catch {
		return [];
	}
};

async function run(
	script: string,
	args: string[],
	extraEnv: Record<string, string> = {},
	cwd?: string
) {
	rmSync(log, { force: true });
	const p = Bun.spawn(['bun', join(import.meta.dir, `${script}.ts`), ...args], {
		env: { ...env, ...extraEnv },
		cwd,
		stdin: 'ignore',
		stdout: 'pipe',
		stderr: 'pipe'
	});
	const t = setTimeout(() => p.kill(), 20_000);
	const [stdout, stderr, code] = await Promise.all([
		new Response(p.stdout).text(),
		new Response(p.stderr).text(),
		p.exited
	]);
	clearTimeout(t);
	return { stdout, stderr, code, calls: calls() };
}

const MUTATING = /\b(insert|patch|update|delete|clear|move|quickAdd|\+append|set)\b/;
const mutating = (c: string[]) => c.filter((l) => MUTATING.test(l));

describe('unknown flags are rejected before any work', () => {
	const cmds: [string, string[]][] = [
		['3ds-backup', ['1.2.3.4:5000']],
		['agent-pass', ['ls']],
		['agent-skills', ['ls']],
		['agent-usage', []],
		['expenses-spreadsheet', ['list']],
		['expenses-spreadsheet', ['add', '5', 'x']],
		['move-mouse', []],
		['nwt', ['feat/x']],
		['orca-status-feed', ['--out', '/nonexistent/out.json']],
		['passs', []],
		['remote-chromium', []],
		['seek-api', ['search', 'x']],
		['seek-api', ['detail', '1']],
		['weather', []],
		...['lists', 'list', 'get', 'search', 'add', 'edit', 'done', 'undone', 'move', 'delete'].map(
			(c): [string, string[]] => ['gtasks-api', [c, 'a']]
		),
		['gtasks-api', ['clear-completed']],
		...['list', 'search', 'get', 'create', 'update'].map((c): [string, string[]] => [
			'zoho-crm',
			[c, 'leads']
		]),
		...['probe', 'folders', 'list', 'search', 'read', 'attachments', 'draft', 'send'].map(
			(c): [string, string[]] => ['zoho-email', [c, 'a']]
		)
	];
	for (const [script, args] of cmds) {
		it(`${script} ${args[0] ?? ''} rejects --bogus`, async () => {
			const r = await run(script, [...args, '--bogus']);
			expect(r.code).not.toBe(0);
			expect(r.stderr).toContain('bogus');
			expect(r.calls).toEqual([]);
		});
	}
});

describe('--dry-run makes no mutating call', () => {
	it('expenses-spreadsheet add/remove/edit', async () => {
		let r = await run('expenses-spreadsheet', ['add', '-n', '5', 'x']);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run');
		expect(r.stdout).toContain('+append');
		expect(r.calls).toEqual([]);

		r = await run('expenses-spreadsheet', [
			'remove',
			'--dry-run',
			'--date',
			'2026-01-01',
			'5',
			'x'
		]);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run');
		expect(mutating(r.calls)).toEqual([]);
		expect(r.calls.length).toBeGreaterThan(0); // the read still happens

		const marker = join(dir, 'editor-ran');
		const ed = join(bin, 'ed.sh');
		writeFileSync(ed, `#!/bin/sh\ntouch "${marker}"\n`);
		chmodSync(ed, 0o755);
		r = await run('expenses-spreadsheet', ['edit', '-n'], { EDITOR: ed });
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run');
		expect(existsSync(marker)).toBe(false);
		expect(r.calls).toEqual([]);
	});

	it('gtasks-api writes', async () => {
		const cases = [
			['add', 'T', '-n'],
			['edit', 't1', '--title', 'n', '-n'],
			['done', 't1', '-n'],
			['undone', 't1', '-n'],
			['move', 't1', '--top', '-n'],
			['delete', 't1', '--dry-run'],
			['clear-completed', '--dry-run'],
			['lists', 'create', 'L', '-n']
		];
		for (const c of cases) {
			const r = await run('gtasks-api', c);
			expect(r.code).toBe(0);
			expect(r.stdout).toContain('Dry run');
			expect(mutating(r.calls)).toEqual([]);
		}
	});

	it('zoho-crm create/update (no tokens, so any real call would fail)', async () => {
		let r = await run('zoho-crm', ['create', 'leads', '--data', '{"Last_Name":"x"}', '-n']);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run');
		expect(r.stdout).toContain('POST');
		r = await run('zoho-crm', ['update', 'leads', '123', '--data', '{"Last_Name":"x"}', '-n']);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('PUT');
		expect(r.calls).toEqual([]);
	});

	it('zoho-email draft/send/attachments download', async () => {
		const base = [
			'--to',
			'a@b.c',
			'--subject',
			's',
			'--body',
			'hi',
			'--account',
			'1',
			'--from',
			'x@y.z'
		];
		for (const kind of ['draft', 'send']) {
			const r = await run('zoho-email', [kind, ...base, '--dry-run']);
			expect(r.code).toBe(0);
			expect(r.stdout).toContain('Dry run');
			expect(r.stdout).toContain('POST');
			expect(r.stdout).not.toContain('"sent"');
		}
		const out = join(dir, 'att.bin'); // must sit under cwd
		const r = await run(
			'zoho-email',
			['attachments', 'download', 'm1', 'a1', '--folder', 'f1', '--account', '1', '-o', out, '-n'],
			{},
			dir
		);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run');
		expect(existsSync(out)).toBe(false);
	});

	it('orca-status-feed writes nothing', async () => {
		const out = join(dir, 'feed', 'feed.json');
		const open = join(dir, 'open');
		const r = await run('orca-status-feed', [
			'--out',
			out,
			'--orca',
			join(bin, 'orca'),
			'--link-base',
			'https://x.test/open',
			'--open-dir',
			open,
			'-n'
		]);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run');
		expect(existsSync(out)).toBe(false);
		expect(existsSync(open)).toBe(false);
	});

	it('agent-skills install/update/remove', async () => {
		const store = join(dir, 'store');
		const target = join(dir, 'skills-out');
		mkdirSync(join(store, 'a'), { recursive: true });
		writeFileSync(join(store, 'a', 'SKILL.md'), '---\nname: a\n---\nv1\n');
		const manifest = join(dir, 'manifest.json');
		writeFileSync(manifest, JSON.stringify({ skills: { a: { path: join(store, 'a') } } }));
		const m = { AGENT_SKILLS_MANIFEST: manifest };
		let r = await run('agent-skills', ['install', 'a', '-o', target, '-n'], m);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run: would install a');
		expect(existsSync(target)).toBe(false);

		r = await run('agent-skills', ['install', 'a', '-o', target], m);
		expect(r.code).toBe(0);
		writeFileSync(join(store, 'a', 'SKILL.md'), '---\nname: a\n---\nv2\n');
		r = await run('agent-skills', ['update', '-o', target, '--dry-run'], m);
		expect(r.stdout).toContain('Dry run: would update a');
		expect(readFileSync(join(target, 'a', 'SKILL.md'), 'utf8')).toContain('v1');
		r = await run('agent-skills', ['remove', 'a', '-o', target, '--dry-run'], m);
		expect(r.stdout).toContain('Dry run: would remove');
		expect(existsSync(join(target, 'a', 'SKILL.md'))).toBe(true);
	});

	it('agent-pass env/stdin/gh-secret read no secret and run nothing', async () => {
		const args = [
			['env', 'A=x/y', '-n', '--', 'echo', 'hi'],
			['stdin', 'x/y', '-n', '--', 'cat'],
			['gh-secret', 'set', 'N', 'x/y', '-R', 'o/r', '--dry-run']
		];
		for (const a of args) {
			const r = await run('agent-pass', a);
			expect(r.code).toBe(0);
			expect(r.stdout).toContain('Dry run');
			expect(r.calls).toEqual([]);
		}
	});

	it('passs writes no cache and runs no pass', async () => {
		const store = join(dir, 'pstore');
		mkdirSync(store);
		writeFileSync(join(store, 'foo.gpg'), '');
		const r = await run('passs', ['-c', '-n'], { PASSWORD_STORE_DIR: store });
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run: selected foo');
		expect(r.calls.filter((c) => !c.startsWith('rofi'))).toEqual([]);
		expect(existsSync(join(home, '.cache', 'bun-scripts', 'passs-previous'))).toBe(false);
		expect(existsSync(join(home, '.cache', 'bun-scripts', 'passs-priority'))).toBe(false);
	});

	it('move-mouse moves nothing', async () => {
		const r = await run('move-mouse', ['-n', '-d', '300ms', '-i', '50ms']);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Would move mouse');
		expect(r.calls).toEqual([]);
	});

	it('remote-chromium launches nothing', async () => {
		const r = await run('remote-chromium', ['-n', '--port', '1']);
		expect(r.code).toBe(0);
		expect(r.stdout).toContain('Dry run: would launch');
	});

	it('nwt creates no worktree', async () => {
		const repo = join(dir, 'repo');
		mkdirSync(repo);
		const git = (...a: string[]) =>
			Bun.spawnSync(['git', ...a], { cwd: repo, env: { ...env, GIT_CONFIG_GLOBAL: '/dev/null' } });
		git('init', '-q', '-b', 'main');
		git('-c', 'user.email=t@t', '-c', 'user.name=t', 'commit', '-q', '--allow-empty', '-m', 'i');
		const r = await run('nwt', ['feat/x', '-n'], { GIT_CONFIG_GLOBAL: '/dev/null' }, repo);
		expect(r.code).toBe(0);
		expect(r.stderr).toContain('Dry run');
		expect(existsSync(`${repo}_feat-x`)).toBe(false);
		expect(
			new TextDecoder().decode(git('worktree', 'list').stdout).trim().split('\n')
		).toHaveLength(1);
	});

	it('3ds-backup downloads nothing', async () => {
		const dest = join(dir, '3ds-out');
		const downloads: string[] = [];
		const client = {
			list: async () => [{ name: 'a.sav', isFile: true, isDirectory: false }],
			downloadTo: async (d: string) => void downloads.push(d),
			downloadToDir: async (d: string) => void downloads.push(d)
		};
		// eslint-disable-next-line @typescript-eslint/no-explicit-any
		const c = client as any;
		await downloadDirFrom(c, 'saves', dest, { dryRun: true });
		await downloadFilesFrom(c, 'roms', ['*.sav'], dest, { dryRun: true });
		expect(downloads).toEqual([]);
		expect(existsSync(dest)).toBe(false);
	});
});

describe('gmail-api', () => {
	for (const c of [
		['trash', 'x'],
		['untrash', 'x'],
		['delete', 'x', '--yes'],
		['send', '--to', 'a@b.c', '--subject', 's', '--body', 'b'],
		['search', 'x'],
		['read', 'x'],
		['labels']
	])
		it(`${c[0]} rejects --bogus without calling gws`, async () => {
			const r = await run('gmail-api', [...c, '--bogus']);
			expect(r.code).not.toBe(0);
			expect(r.stderr).toContain('bogus');
			expect(r.calls).toEqual([]);
		});
});

describe('leading unknown flags before the subcommand', () => {
	for (const [script, args] of [
		['zoho-crm', ['list', 'leads']],
		['zoho-email', ['probe']],
		['gcal-api', ['list']],
		['gmail-api', ['labels']],
		['gtasks-api', ['list']],
		['seek-api', ['search', 'x']]
	] as [string, string[]][])
		it(`${script} --bogus <cmd> errors with Unknown flag`, async () => {
			const r = await run(script, ['--bogus', ...args]);
			expect(r.code).not.toBe(0);
			expect(r.stderr).toContain('Unknown flag');
			expect(r.calls).toEqual([]);
		});
});
