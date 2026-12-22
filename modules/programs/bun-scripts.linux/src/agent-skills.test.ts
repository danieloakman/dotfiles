import { describe, expect, test } from 'bun:test';
import {
	existsSync,
	lstatSync,
	mkdirSync,
	mkdtempSync,
	readFileSync,
	readdirSync,
	symlinkSync,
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
	test('install omit / --no-dmi strips store DMI; --dmi keeps it', () => {
		const { run, md, write } = setup();
		write('a', 'v1', `${DMI}\n`);
		expect(run('install', 'a').exitCode).toBe(0);
		expect(md('a')).not.toContain(DMI);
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

describe('--global', () => {
	function gsetup(globals: string[] = []) {
		const { manifest, root } = setup();
		const m = JSON.parse(readFileSync(manifest, 'utf8'));
		writeFileSync(manifest, JSON.stringify({ ...m, globalSkills: globals }));
		const home = join(root, 'home');
		const dir = join(home, '.agents', 'skills');
		mkdirSync(dir, { recursive: true });
		mkdirSync(join(home, '.claude', 'skills'), { recursive: true });
		const run = (...a: string[]) =>
			Bun.spawnSync(['bun', SCRIPT, ...a], {
				env: { ...process.env, HOME: home, AGENT_SKILLS_MANIFEST: manifest },
				stdin: 'ignore'
			});
		return { run, dir, home, root, claude: join(home, '.claude', 'skills') };
	}

	test('installs, lists, updates and removes in ~/.agents/skills + .claude mirror; rejects -o', () => {
		const { run, dir, root, claude } = gsetup();
		expect(run('install', 'a', '-g').exitCode).toBe(0);
		expect(existsSync(join(dir, 'a', 'SKILL.md'))).toBe(true);
		expect(existsSync(join(claude, 'a', 'SKILL.md'))).toBe(true);
		expect(lstatSync(join(claude, 'a')).isSymbolicLink()).toBe(true);
		expect(run('ls', '-g').stdout.toString()).toContain('installed in ' + dir);
		expect(run('update', '-g').exitCode).toBe(0);
		expect(run('remove', 'a', '-g').exitCode).toBe(0);
		expect(existsSync(join(dir, 'a'))).toBe(false);
		expect(existsSync(join(claude, 'a'))).toBe(false);
		expect(run('install', 'b', '-g', '-o', root).exitCode).not.toBe(0);
	});

	test('--dry-run writes nothing', () => {
		const { run, dir } = gsetup();
		const r = run('install', 'a', '-g', '--dry-run');
		expect(r.exitCode).toBe(0);
		expect(r.stdout.toString()).toContain('Dry run');
		expect(existsSync(join(dir, 'a'))).toBe(false);
	});

	test('refuses HM-managed global skills and leaves their symlinks untouched', () => {
		const { run, root, claude: dir } = gsetup(['a']);
		const target = join(root, 'hm-target');
		mkdirSync(target);
		writeFileSync(join(target, 'SKILL.md'), 'hm\n');
		symlinkSync(target, join(dir, 'a'));
		for (const args of [
			['install', 'a', '-g'],
			['install', 'a', '-g', '--force'],
			['remove', 'a', '-g'],
			['update', 'a', '-g']
		]) {
			const r = run(...args);
			expect(r.exitCode).not.toBe(0);
			expect(r.stderr.toString()).toContain('Home Manager-managed');
		}
		// bulk update skips it
		expect(run('install', 'b', '-g').exitCode).toBe(0);
		expect(run('update', '-g').exitCode).toBe(0);
		expect(lstatSync(join(dir, 'a')).isSymbolicLink()).toBe(true);
		expect(readFileSync(join(target, 'SKILL.md'), 'utf8')).toBe('hm\n');
	});

	test('legacy real dirs in ~/.claude/skills: ls lists, remove -g deletes, HM names untouched', () => {
		const { run, claude } = gsetup(['b']);
		for (const n of ['a', 'b']) {
			mkdirSync(join(claude, n));
			writeFileSync(join(claude, n, 'SKILL.md'), 'old\n');
		}
		const ls = run('ls', '-g').stdout.toString();
		expect(ls).toContain('legacy copies');
		expect(ls).toMatch(/legacy copies[^\n]*\n {2}a\n/);
		expect(run('remove', 'a', '-g', '--dry-run').exitCode).toBe(0);
		expect(existsSync(join(claude, 'a'))).toBe(true);
		expect(run('remove', 'a', '-g').exitCode).toBe(0);
		expect(existsSync(join(claude, 'a'))).toBe(false);
		expect(run('remove', 'b', '-g').exitCode).not.toBe(0);
		expect(existsSync(join(claude, 'b', 'SKILL.md'))).toBe(true);
	});

	test('--force replaces a real mirror dir and leaves no backup', () => {
		const { run, claude } = gsetup();
		mkdirSync(join(claude, 'a'));
		writeFileSync(join(claude, 'a', 'SKILL.md'), 'old\n');
		expect(run('install', 'a', '-g').exitCode).not.toBe(0);
		expect(existsSync(join(claude, 'a', 'SKILL.md'))).toBe(true);
		expect(run('install', 'a', '-g', '--force').exitCode).toBe(0);
		expect(lstatSync(join(claude, 'a')).isSymbolicLink()).toBe(true);
		expect(readdirSync(claude).filter((n) => n.includes('.bak-'))).toEqual([]);
	});
});
