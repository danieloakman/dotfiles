import { describe, expect, test } from 'bun:test';
import { execFileSync } from 'child_process';
import {
	chmodSync,
	cpSync,
	existsSync,
	lstatSync,
	mkdirSync,
	mkdtempSync,
	readFileSync,
	readdirSync,
	readlinkSync,
	symlinkSync,
	unlinkSync,
	writeFileSync
} from 'fs';
import { tmpdir } from 'os';
import { join } from 'path';

import {
	changedPairs,
	checkInteractive,
	installCandidates,
	parseDmiMode,
	setGlobalSkills,
	updateLabel
} from './agent-skills';

const SCRIPT = join(import.meta.dir, 'agent-skills.ts');

function setup() {
	const root = mkdtempSync(join(tmpdir(), 'agent-skills-test-'));
	const store = join(root, 'store');
	const out = join(root, 'out');
	for (const n of ['a', 'b']) {
		mkdirSync(join(store, n), { recursive: true });
		writeFileSync(join(store, n, 'SKILL.md'), `---\nname: ${n}\n---\nv1\n`);
	}
	const manifest = join(root, 'manifest.json');
	writeFileSync(
		manifest,
		JSON.stringify({
			skills: { a: { path: join(store, 'a') }, b: { path: join(store, 'b') } }
		})
	);
	const run = (...args: string[]) =>
		Bun.spawnSync(['bun', SCRIPT, ...args, '-o', out], {
			env: { ...process.env, AGENT_SKILLS_MANIFEST: manifest },
			stdin: 'ignore'
		});
	const write = (n: string, body: string, fm = '') =>
		writeFileSync(join(store, n, 'SKILL.md'), `---\nname: ${n}\n${fm}---\n${body}\n`);
	const md = (n: string) => readFileSync(join(out, n, 'SKILL.md'), 'utf8');
	return { run, md, store, out, manifest, write, root };
}

describe('parseDmiMode', () => {
	test('tri-state', () => {
		expect(parseDmiMode(['update'])).toBe('preserve');
		expect(parseDmiMode(['update', '--dmi'])).toBe('set');
		expect(parseDmiMode(['update', '--no-dmi'])).toBe('clear');
	});
});

describe('agent-skills cli', () => {
	test('-i without a TTY errors', () => {
		const { run } = setup();
		const r = run('update', '-i');
		expect(r.exitCode).not.toBe(0);
		expect(r.stderr.toString()).toContain('TTY');
	});

	test('both dmi flags error', () => {
		const { run } = setup();
		expect(run('install', 'a', '--dmi', '--no-dmi').exitCode).not.toBe(0);
	});

	test('update preserves, sets, clears DMI across multiple names', () => {
		const { run, md, store } = setup();
		expect(run('install', 'a', '--dmi').exitCode).toBe(0);
		expect(run('install', 'b').exitCode).toBe(0);
		expect(md('a')).toContain('disable-model-invocation: true');
		expect(md('b')).not.toContain('disable-model-invocation');

		writeFileSync(join(store, 'a', 'SKILL.md'), '---\nname: a\n---\nv2\n');
		expect(run('update', 'a', 'b').exitCode).toBe(0);
		expect(md('a')).toContain('v2');
		expect(md('a')).toContain('disable-model-invocation: true');
		expect(md('b')).not.toContain('disable-model-invocation');

		expect(run('update', 'a', 'b', '--dmi').exitCode).toBe(0);
		expect(md('b')).toContain('disable-model-invocation: true');
		expect(run('update', 'a', 'b', '--no-dmi').exitCode).toBe(0);
		expect(md('a')).not.toContain('disable-model-invocation');
	});
});

const DMI = 'disable-model-invocation: true';
const flags = { force: false, missing: false, interactive: true, dmi: 'preserve' as const };

describe('checkInteractive', () => {
	const exitsWith = (fn: () => void) => {
		const orig = process.exit;
		process.exit = ((c?: number) => {
			throw new Error(`exit ${c}`);
		}) as typeof process.exit;
		try {
			expect(fn).toThrow('exit 1');
		} finally {
			process.exit = orig;
		}
	};
	test('rejects names, force, missing, no tty', () => {
		exitsWith(() => checkInteractive(['a'], flags, true));
		exitsWith(() => checkInteractive([], { ...flags, force: true }, true));
		exitsWith(() => checkInteractive([], { ...flags, missing: true }, true));
		exitsWith(() => checkInteractive([], flags, false));
	});
	test('accepts clean interactive; ignores when off', () => {
		checkInteractive([], flags, true);
		checkInteractive(['a'], { ...flags, interactive: false }, false);
	});
});

describe('dmi normalisation', () => {
	test('install defaults to store DMI; --no-dmi strips it; --dmi sets it', () => {
		const { run, md, write } = setup();
		write('a', 'v1', `${DMI}\n`);
		expect(run('install', 'a').exitCode).toBe(0);
		expect(md('a')).toContain(DMI);
		expect(run('install', 'a', '--force', '--no-dmi').exitCode).toBe(0);
		expect(md('a')).not.toContain(DMI);
		expect(run('install', 'a', '--force', '--dmi').exitCode).toBe(0);
		expect(md('a')).toContain(DMI);
	});

	test('update --no-dmi and preserve-off strip store DMI', () => {
		const { run, md, write } = setup();
		expect(run('install', 'a').exitCode).toBe(0);
		write('a', 'v2', `${DMI}\n`);
		expect(run('update', 'a').exitCode).toBe(0);
		expect(md('a')).not.toContain(DMI);
		expect(run('update', 'a', '--dmi').exitCode).toBe(0);
		expect(run('update', 'a', '--no-dmi').exitCode).toBe(0);
		expect(md('a')).not.toContain(DMI);
	});
});

describe('previous names', () => {
	const renamed = () => {
		const ctx = setup();
		// installed under old name "a-old"; store now calls it "a"
		mkdirSync(join(ctx.out, 'a-old'), { recursive: true });
		writeFileSync(join(ctx.out, 'a-old', 'SKILL.md'), `---\nname: a-old\n${DMI}\n---\nv1\n`);
		writeFileSync(
			ctx.manifest,
			JSON.stringify({
				skills: {
					a: { path: join(ctx.store, 'a'), 'previous-names': ['a-old'] },
					b: { path: join(ctx.store, 'b') }
				}
			})
		);
		return ctx;
	};

	test('install without --force errors; with --force replaces old dir', () => {
		const { run, out } = renamed();
		const r = run('install', 'a');
		expect(r.exitCode).not.toBe(0);
		expect(r.stderr.toString()).toContain('a-old');
		expect(existsSync(join(out, 'a'))).toBe(false);
		expect(run('install', 'a', '--force').exitCode).toBe(0);
		expect(existsSync(join(out, 'a'))).toBe(true);
		expect(existsSync(join(out, 'a-old'))).toBe(false);
	});

	test('multi-name rename update preserves / clears / sets DMI and removes old dir', () => {
		const a = renamed();
		expect(a.run('install', 'b').exitCode).toBe(0);
		expect(a.run('update', 'a', 'b').exitCode).toBe(0);
		expect(a.md('a')).toContain(DMI);
		expect(existsSync(join(a.out, 'a-old'))).toBe(false);
		const b = renamed();
		expect(b.run('update', 'a', '--no-dmi').exitCode).toBe(0);
		expect(b.md('a')).not.toContain(DMI);
		const c = renamed();
		expect(c.run('update', 'a', '--dmi').exitCode).toBe(0);
		expect(c.md('a')).toContain(DMI);
	});

	test('candidate helpers and labels', async () => {
		const { out, store, write, run } = renamed();
		const st = {
			a: { path: join(store, 'a'), previousNames: ['a-old'] },
			b: { path: join(store, 'b'), previousNames: [] }
		};
		const t = { dir: out };
		expect(installCandidates(st, t)).toEqual(['b']);
		expect(run('install', 'b').exitCode).toBe(0);
		const pairs = changedPairs(st, t);
		expect(pairs).toEqual([{ old: 'a-old', sname: 'a', renamed: true }]);
		expect(updateLabel(pairs[0]!, t)).toBe('a [renamed was a-old] dmi');
		// identical install with only DMI differing is omitted; content change is listed
		write('b', 'v1', `${DMI}\n`);
		expect(changedPairs(st, t).map((p) => p.sname)).toEqual(['a']);
		write('b', 'v2');
		expect(updateLabel(changedPairs(st, t)[1]!, t)).toBe('b [changed]');
	});
});

describe('global skills', () => {
	test('ls marks globals; install -i candidates exclude them', () => {
		const { run, out, store, manifest } = setup();
		const m = JSON.parse(readFileSync(manifest, 'utf8'));
		writeFileSync(manifest, JSON.stringify({ ...m, globalSkills: ['a'] }));
		const ls = Bun.spawnSync(['bun', SCRIPT, 'ls', '-o', out], {
			env: { ...process.env, AGENT_SKILLS_MANIFEST: manifest }
		});
		expect(ls.stdout.toString()).toContain('a [global]');
		expect(ls.stdout.toString()).not.toContain('b [global]');
		const st = {
			a: { path: join(store, 'a'), previousNames: [] },
			b: { path: join(store, 'b'), previousNames: [] }
		};
		setGlobalSkills(['a']);
		expect(installCandidates(st, { dir: out })).toEqual(['b']);
		setGlobalSkills([]);
		expect(installCandidates(st, { dir: out })).toEqual(['a', 'b']);
		// plain install of a global still works
		expect(run('install', 'a').exitCode).toBe(0);
	});
});

describe('command aliases', () => {
	test('up is update; unknown command beats the -i check', () => {
		const { run } = setup();
		expect(run('up').exitCode).toBe(0);
		const r = run('upp', '-i');
		expect(r.stderr.toString()).toContain("unknown command 'upp'");
	});
	test('up -i reaches the TTY gate', () => {
		const r = setup().run('up', '-i');
		expect(r.stderr.toString()).toContain('TTY');
	});
});

describe('--global (symlinks)', () => {
	function gsetup(globals: string[] = []) {
		const ctx = setup();
		const m = JSON.parse(readFileSync(ctx.manifest, 'utf8'));
		writeFileSync(ctx.manifest, JSON.stringify({ ...m, globalSkills: globals }));
		const home = join(ctx.root, 'home');
		const farm = join(home, '.local', 'share', 'agent-skills', 'store');
		mkdirSync(farm, { recursive: true });
		for (const n of ['a', 'b']) symlinkSync(join(ctx.store, n), join(farm, n));
		const run = (...a: string[]) =>
			Bun.spawnSync(['bun', SCRIPT, ...a], {
				cwd: ctx.root,
				env: { ...process.env, HOME: home, AGENT_SKILLS_MANIFEST: ctx.manifest },
				stdin: 'ignore'
			});
		const dir = join(home, '.agents', 'skills');
		const claude = join(home, '.claude', 'skills');
		const link = (p: string) => (lstatSync(p).isSymbolicLink() ? readlinkSync(p) : null);
		return { ...ctx, run, home, farm, dir, claude, link };
	}
	const out = (r: { stdout: Buffer; stderr: Buffer }) => r.stdout.toString() + r.stderr.toString();

	test('install links agents -> HM store path and claude -> agents (one hop)', () => {
		const { run, dir, claude, farm, link } = gsetup();
		expect(run('install', 'a', '-g').exitCode).toBe(0);
		expect(link(join(dir, 'a'))).toBe(join(farm, 'a'));
		expect(link(join(claude, 'a'))).toBe('../../.agents/skills/a');
		expect(readFileSync(join(claude, 'a', 'SKILL.md'), 'utf8')).toContain('v1');
		// idempotent
		expect(out(run('install', 'a', '-g'))).toContain('already linked');
	});

	test('update -g is a no-op; store edits show through the link', () => {
		const { run, claude, write } = gsetup();
		run('install', 'a', '-g');
		write('a', 'v2');
		const r = run('update', '-g');
		expect(r.exitCode).toBe(0);
		expect(r.stdout.toString()).toContain('links follow the store');
		expect(readFileSync(join(claude, 'a', 'SKILL.md'), 'utf8')).toContain('v2');
		expect(run('diff', '-g').exitCode).toBe(0);
	});

	test('broken / missing links: diff -g reports, update -g relinks', () => {
		const { run, dir, claude, farm, link } = gsetup();
		run('install', 'a', 'b', '-g');
		unlinkSync(join(dir, 'a'));
		unlinkSync(join(dir, 'b'));
		symlinkSync(join(farm, 'gone'), join(dir, 'b'));
		const d = run('diff', '-g');
		expect(d.exitCode).toBe(1);
		expect(d.stdout.toString()).toContain('missing link');
		expect(d.stdout.toString()).toContain('broken link');
		expect(run('ls', '-g').stdout.toString()).toMatch(/b broken/);
		expect(run('update', '-g', '-n').exitCode).toBe(0);
		expect(present(join(dir, 'a'))).toBe(false);
		const u = run('update', '-g');
		expect(u.exitCode).toBe(0);
		expect(u.stdout.toString()).toContain('relinked a');
		expect(link(join(dir, 'a'))).toBe(join(farm, 'a'));
		expect(link(join(dir, 'b'))).toBe(join(farm, 'b'));
		unlinkSync(join(claude, 'a'));
		expect(run('diff', '-g').exitCode).toBe(1);
		expect(run('update', '-g').exitCode).toBe(0);
		expect(link(join(claude, 'a'))).toBe('../../.agents/skills/a');
		expect(run('diff', '-g').exitCode).toBe(0);
	});

	test('-g with --dmi / --no-dmi errors', () => {
		const { run, dir } = gsetup();
		for (const fl of ['--dmi', '--no-dmi']) {
			const r = run('install', 'a', '-g', fl);
			expect(r.exitCode).not.toBe(0);
			expect(r.stderr.toString()).toContain('need a copy');
		}
		expect(present(join(dir, 'a'))).toBe(false);
	});

	test('identical real dir converts silently; differing needs --force and leaves no backup', () => {
		const { run, dir, claude, store, link } = gsetup();
		mkdirSync(dir, { recursive: true });
		mkdirSync(claude, { recursive: true });
		cpSync(join(store, 'a'), join(dir, 'a'), { recursive: true });
		cpSync(join(store, 'a'), join(claude, 'a'), { recursive: true });
		// read-only like a cp -r from /nix/store
		chmodSync(join(dir, 'a'), 0o555);
		expect(run('ls', '-g').stdout.toString()).toContain('a copy (legacy)');
		expect(run('install', 'a', '-g').exitCode).toBe(0);
		expect(link(join(dir, 'a'))).not.toBeNull();
		expect(link(join(claude, 'a'))).toBe('../../.agents/skills/a');

		mkdirSync(join(dir, 'b'));
		writeFileSync(join(dir, 'b', 'SKILL.md'), 'local edit\n');
		const r = run('install', 'b', '-g');
		expect(r.exitCode).not.toBe(0);
		expect(r.stderr.toString()).toContain('--force');
		expect(readFileSync(join(dir, 'b', 'SKILL.md'), 'utf8')).toBe('local edit\n');
		expect(run('install', 'b', '-g', '--force').exitCode).toBe(0);
		expect(link(join(dir, 'b'))).not.toBeNull();
		expect(readdirSync(dir).filter((n) => n.includes('.bak-'))).toEqual([]);
	});

	test('foreign symlinks are never touched, even with --force', () => {
		const { run, dir, claude, root, link } = gsetup();
		const elsewhere = join(root, 'elsewhere');
		mkdirSync(elsewhere);
		writeFileSync(join(elsewhere, 'SKILL.md'), 'mine\n');
		mkdirSync(dir, { recursive: true });
		mkdirSync(claude, { recursive: true });
		symlinkSync(elsewhere, join(dir, 'a'));
		symlinkSync(elsewhere, join(claude, 'b'));
		for (const args of [
			['install', 'a', '-g', '--force'],
			['install', 'b', '-g', '--force']
		]) {
			const r = run(...args);
			expect(r.exitCode).not.toBe(0);
			expect(r.stderr.toString()).toContain('foreign symlink');
		}
		const rm = run('remove', 'a', 'b', '-g', '--force');
		expect(rm.stdout.toString()).toContain('foreign symlink');
		expect(link(join(dir, 'a'))).toBe(elsewhere);
		expect(link(join(claude, 'b'))).toBe(elsewhere);
	});

	test('HM global-skills refused with -g, allowed as project copies', () => {
		const { run, out } = gsetup(['a']);
		for (const args of [
			['install', 'a', '-g'],
			['install', 'a', '-g', '--force'],
			['remove', 'a', '-g'],
			['update', 'a', '-g'],
			['diff', 'a', '-g']
		]) {
			const r = run(...args);
			expect(r.exitCode).not.toBe(0);
			expect(r.stderr.toString()).toContain('Home Manager-managed');
		}
		expect(run('install', 'a', '-o', out).exitCode).toBe(0);
		expect(present(join(out, 'a', 'SKILL.md'))).toBe(true);
	});

	test('rename: update -g swaps old link for new in one step', () => {
		const { run, dir, claude, farm, manifest, store, link } = gsetup();
		run('install', 'a', '-g');
		// store renames a -> a2 (old name kept as previous-name)
		const m = JSON.parse(readFileSync(manifest, 'utf8'));
		m.skills = { a2: { path: join(store, 'a'), 'previous-names': ['a'] }, b: m.skills.b };
		writeFileSync(manifest, JSON.stringify(m));
		unlinkSync(join(farm, 'a'));
		symlinkSync(join(store, 'a'), join(farm, 'a2'));
		expect(run('diff', '-g').exitCode).toBe(1);
		const u = run('update', '-g');
		expect(u.exitCode).toBe(0);
		expect(u.stdout.toString()).toContain('renamed a -> a2');
		expect(present(join(dir, 'a'))).toBe(false);
		expect(present(join(claude, 'a'))).toBe(false);
		expect(link(join(dir, 'a2'))).toBe(join(farm, 'a2'));
		expect(link(join(claude, 'a2'))).toBe('../../.agents/skills/a2');
	});

	test('install is all-or-nothing; -n writes nothing; rm -g removes both links', () => {
		const { run, dir, claude } = gsetup();
		const bad = run('install', 'a', 'nope', '-g');
		expect(bad.exitCode).not.toBe(0);
		expect(present(join(dir, 'a'))).toBe(false);
		const dry = run('install', 'a', 'b', '-g', '-n');
		expect(dry.exitCode).toBe(0);
		expect(present(dir)).toBe(false);
		expect(present(claude)).toBe(false);
		run('install', 'a', '-g');
		expect(run('remove', 'a', '-g', '-n').exitCode).toBe(0);
		expect(present(join(dir, 'a'))).toBe(true);
		expect(run('remove', 'a', '-g').exitCode).toBe(0);
		expect(present(join(dir, 'a'))).toBe(false);
		expect(present(join(claude, 'a'))).toBe(false);
		expect(run('install', 'b', '-g', '-o', dir).exitCode).not.toBe(0);
	});

	test('--force convert: mirror failure restores the local copy and leaves no new links', () => {
		const { run, dir, claude } = gsetup();
		mkdirSync(join(dir, 'a'), { recursive: true });
		writeFileSync(join(dir, 'a', 'SKILL.md'), 'PRECIOUS\n');
		mkdirSync(claude, { recursive: true });
		chmodSync(claude, 0o555);
		try {
			expect(run('install', 'a', '-g', '--force').exitCode).not.toBe(0);
		} finally {
			chmodSync(claude, 0o755);
		}
		expect(lstatSync(join(dir, 'a')).isSymbolicLink()).toBe(false);
		expect(readFileSync(join(dir, 'a', 'SKILL.md'), 'utf8')).toBe('PRECIOUS\n');
		expect(present(join(claude, 'a'))).toBe(false);
		expect(readdirSync(dir).filter((n) => n.startsWith('.'))).toEqual([]);
	});

	test('mirror real dir or foreign symlink behind a healthy agents link', () => {
		const { run, dir, claude, store, root, link } = gsetup();
		run('install', 'a', 'b', '-g');
		// identical real dir: diff reports, update converts
		unlinkSync(join(claude, 'a'));
		cpSync(join(store, 'a'), join(claude, 'a'), { recursive: true });
		expect(run('ls', '-g').stdout.toString()).toContain('a link (claude mirror: real dir)');
		const d = run('diff', '-g');
		expect(d.exitCode).toBe(1);
		expect(d.stdout.toString()).toContain('mirror is a real dir');
		const dry = run('update', '-g', '-n');
		expect(dry.stdout.toString()).toContain('Dry run: would convert');
		expect(dry.stdout.toString()).not.toContain('would converted');
		expect(run('update', '-g').exitCode).toBe(0);
		expect(link(join(claude, 'a'))).toBe('../../.agents/skills/a');
		// differing real dir: update and install need --force
		unlinkSync(join(claude, 'a'));
		mkdirSync(join(claude, 'a'));
		writeFileSync(join(claude, 'a', 'SKILL.md'), 'stale-claude\n');
		expect(run('update', '-g').exitCode).not.toBe(0);
		expect(run('install', 'a', '-g').exitCode).not.toBe(0);
		expect(readFileSync(join(claude, 'a', 'SKILL.md'), 'utf8')).toBe('stale-claude\n');
		expect(run('update', '-g', '--force').exitCode).toBe(0);
		expect(link(join(claude, 'a'))).toBe('../../.agents/skills/a');
		// foreign symlink: reported, never replaced
		unlinkSync(join(claude, 'b'));
		symlinkSync(root, join(claude, 'b'));
		expect(run('diff', '-g').stdout.toString()).toContain('mirror is a foreign symlink');
		expect(run('update', '-g', '--force').exitCode).not.toBe(0);
		expect(run('install', 'b', '-g', '--force').exitCode).not.toBe(0);
		expect(link(join(claude, 'b'))).toBe(root);
		expect(link(join(dir, 'b'))).not.toBeNull();
	});

	test('names gone from the store: diff -g reports, update -g skips, rm --force removes', () => {
		const { run, dir, claude, farm, manifest, store } = gsetup();
		run('install', 'a', '-g');
		writeFileSync(manifest, JSON.stringify({ skills: { b: { path: join(store, 'b') } } }));
		unlinkSync(join(farm, 'a'));
		expect(run('ls', '-g').stdout.toString()).toContain('a broken (not in store)');
		const d = run('diff', '-g');
		expect(d.exitCode).toBe(1);
		expect(d.stdout.toString()).toContain('(not in store)');
		expect(run('diff', 'a', '-g').exitCode).toBe(1);
		const u = run('update', '-g');
		expect(u.exitCode).toBe(0);
		expect(u.stdout.toString()).toContain('not in the store');
		expect(u.stdout.toString()).not.toContain('nothing to update');
		expect(run('remove', 'a', '-g').exitCode).not.toBe(0);
		expect(run('remove', 'a', '-g', '--force').exitCode).toBe(0);
		expect(present(join(dir, 'a'))).toBe(false);
		expect(present(join(claude, 'a'))).toBe(false);
	});

	test('legacy real dirs in ~/.claude/skills: ls lists, remove -g deletes, HM names untouched', () => {
		const { run, claude } = gsetup(['b']);
		mkdirSync(claude, { recursive: true });
		for (const n of ['a', 'b']) {
			mkdirSync(join(claude, n));
			writeFileSync(join(claude, n, 'SKILL.md'), 'old\n');
		}
		expect(run('ls', '-g').stdout.toString()).toMatch(/legacy copies[^\n]*\n {2}a\n/);
		expect(run('remove', 'a', '-g').exitCode).toBe(0);
		expect(present(join(claude, 'a'))).toBe(false);
		expect(run('remove', 'b', '-g').exitCode).not.toBe(0);
		expect(present(join(claude, 'b', 'SKILL.md'))).toBe(true);
	});
});

describe('project installs', () => {
	test('target is the git root (worktree too); no target errors asking for -o or -g', () => {
		const ctx = setup();
		const repo = join(ctx.root, 'repo');
		mkdirSync(join(repo, 'sub'), { recursive: true });
		execFileSync('git', ['init', '-q', repo]);
		execFileSync('git', ['-C', repo, 'commit', '-q', '--allow-empty', '-m', 'x'], {
			env: {
				...process.env,
				GIT_AUTHOR_NAME: 't',
				GIT_AUTHOR_EMAIL: 't@t',
				GIT_COMMITTER_NAME: 't',
				GIT_COMMITTER_EMAIL: 't@t'
			}
		});
		const wt = join(ctx.root, 'wt');
		execFileSync('git', ['-C', repo, 'worktree', 'add', '-q', wt]);
		const env = {
			...process.env,
			HOME: join(ctx.root, 'home'),
			AGENT_SKILLS_MANIFEST: ctx.manifest
		};
		const at = (cwd: string, ...a: string[]) =>
			Bun.spawnSync(['bun', SCRIPT, ...a], { cwd, env, stdin: 'ignore' });
		expect(at(join(repo, 'sub'), 'install', 'a').exitCode).toBe(0);
		expect(present(join(repo, '.agents', 'skills', 'a', 'SKILL.md'))).toBe(true);
		expect(lstatSync(join(repo, '.agents', 'skills', 'a')).isSymbolicLink()).toBe(false);
		expect(readlinkSync(join(repo, '.claude', 'skills', 'a'))).toBe('../../.agents/skills/a');
		expect(at(wt, 'install', 'b').exitCode).toBe(0);
		expect(present(join(wt, '.agents', 'skills', 'b', 'SKILL.md'))).toBe(true);
		const none = mkdtempSync(join(tmpdir(), 'agent-skills-nogit-'));
		const r = at(none, 'install', 'a');
		expect(r.exitCode).not.toBe(0);
		expect(r.stderr.toString()).toContain('pass -o DIR or -g');
	});

	test('rm refuses non-store names without --force; diff exits 1 on any difference', () => {
		const { run, out, write } = setup();
		mkdirSync(join(out, 'mine'), { recursive: true });
		writeFileSync(join(out, 'mine', 'SKILL.md'), 'x\n');
		expect(run('remove', 'mine').exitCode).not.toBe(0);
		expect(present(join(out, 'mine'))).toBe(true);
		expect(run('remove', 'mine', '--force').exitCode).toBe(0);
		expect(present(join(out, 'mine'))).toBe(false);
		run('install', 'a');
		expect(run('diff').exitCode).toBe(0);
		write('a', 'v2');
		expect(run('diff').exitCode).toBe(1);
	});

	test('install all-or-nothing: one unknown or blocked name writes nothing', () => {
		const { run, out } = setup();
		expect(run('install', 'a', 'nope').exitCode).not.toBe(0);
		expect(present(join(out, 'a'))).toBe(false);
		mkdirSync(join(out, 'b'), { recursive: true });
		expect(run('install', 'a', 'b').exitCode).not.toBe(0);
		expect(present(join(out, 'a'))).toBe(false);
	});

	test('update prints renames', () => {
		const ctx = setup();
		mkdirSync(join(ctx.out, 'a-old'), { recursive: true });
		writeFileSync(join(ctx.out, 'a-old', 'SKILL.md'), '---\nname: a-old\n---\nv1\n');
		writeFileSync(
			ctx.manifest,
			JSON.stringify({
				skills: { a: { path: join(ctx.store, 'a'), 'previous-names': ['a-old'] } }
			})
		);
		const r = ctx.run('update');
		expect(r.stdout.toString()).toContain('renamed a-old -> a');
		expect(present(join(ctx.out, 'a-old'))).toBe(false);
	});
});

const present = (p: string) => {
	try {
		lstatSync(p);
		return true;
	} catch {
		return false;
	}
};
