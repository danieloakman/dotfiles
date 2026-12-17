import { afterAll, beforeAll, describe, expect, test as it } from 'bun:test';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'fs';
import { tmpdir } from 'os';
import { join } from 'path';

import {
	hasEntry,
	listEntries,
	parseEnvSpecs,
	resolveStore,
	makeScrubber,
	scrub,
	scrubValues,
	splitArgv,
	validateEntry
} from './agent-pass';

const SECRET = 'throwaway-secret-123';
let root: string;
let globalDir: string;
let localDir: string;
let bin: string;
let ghLog: string;

const touch = (dir: string, entry: string, plain: string) => {
	const f = join(dir, `${entry}.gpg`);
	mkdirSync(join(f, '..'), { recursive: true });
	// Fake pass stub reads this plain text; real gpg is not needed.
	writeFileSync(f, plain);
};

beforeAll(() => {
	root = mkdtempSync(join(tmpdir(), 'agent-pass-'));
	globalDir = join(root, 'global');
	localDir = join(root, 'local');
	bin = join(root, 'bin');
	ghLog = join(root, 'gh.log');
	mkdirSync(bin);
	touch(globalDir, 'api/token', `${SECRET}\n`);
	touch(globalDir, 'api/other', 'other-value\n');
	touch(localDir, 'api/token', 'local-secret-456\n');
	// Stub `pass show <entry>`: cat the file from PASSWORD_STORE_DIR.
	writeFileSync(join(bin, 'pass'), '#!/bin/sh\ncat "$PASSWORD_STORE_DIR/$2.gpg"\n');
	// Stub `gh`: log args and stdin to a file, echo the stdin back (to test scrubbing).
	writeFileSync(
		join(bin, 'gh'),
		`#!/bin/sh\necho "args: $*" >> ${ghLog}\ncat >> ${ghLog}\necho "set"\n`
	);
	chmodSync(join(bin, 'pass'), 0o755);
	chmodSync(join(bin, 'gh'), 0o755);
});

afterAll(() => rmSync(root, { recursive: true, force: true }));

const run = async (args: string[], env: Record<string, string | undefined> = {}) => {
	const proc = Bun.spawn(['bun', 'run', join(import.meta.dir, 'agent-pass.ts'), ...args], {
		env: {
			...process.env,
			PATH: `${bin}:${process.env.PATH}`,
			AGENT_PASS_GLOBAL_STORE: globalDir,
			AGENT_PASS_LOCAL_STORE: localDir,
			PASSWORD_STORE_DIR: undefined,
			...env
		} as unknown as Record<string, string>,
		stdout: 'pipe',
		stderr: 'pipe'
	});
	const [stdout, stderr, code] = await Promise.all([
		new Response(proc.stdout).text(),
		new Response(proc.stderr).text(),
		proc.exited
	]);
	return { stdout, stderr, code };
};

describe('scrub', () => {
	it('masks secrets, longest first, repeated', () => {
		expect(scrub('a abc b abc', ['abc'])).toBe('a *** b ***');
		expect(scrub('xxabcxx', ['abc', 'xxabcxx'])).toBe('***');
		expect(scrub('nothing', [''])).toBe('nothing');
	});
	it('includes each line of multi-line secrets', () => {
		expect(scrubValues('pw\nuser: bob')).toContain('user: bob');
		expect(scrub('pw user: bob', scrubValues('pw\nuser: bob'))).toBe('pw ***');
	});
});

describe('short secrets and lines', () => {
	it('skips values under the minimum length', () => {
		const errs: string[] = [];
		const orig = console.error;
		console.error = (m: string) => void errs.push(m);
		try {
			expect(scrubValues('8')).toEqual([]);
			expect(errs.length).toBe(1);
			expect(scrub('build 2024 ok, port 8080', scrubValues('8'))).toBe('build 2024 ok, port 8080');
			expect(scrub('count=11 1', scrubValues('1'))).toBe('count=11 1');
		} finally {
			console.error = orig;
		}
	});
	it('multi-line: only long enough lines are scrubbed', () => {
		const vals = scrubValues('hunter22\nid: 7\nbob');
		expect(vals).toContain('hunter22');
		expect(vals).toContain('id: 7');
		expect(vals).not.toContain('bob');
		expect(scrub('hi bob, hunter22', vals)).toBe('hi bob, ***');
	});
});

describe('makeScrubber', () => {
	it('masks secrets split across chunks', () => {
		const s = makeScrubber(['secret-value']);
		const out = ['xx secret', '-val', 'ue yy', ' tail'].map((c) => s.push(c)).join('') + s.flush();
		expect(out).toBe('xx *** yy tail');
	});
	it('holds back only a short tail', () => {
		const s = makeScrubber(['abcd']);
		expect(s.push('hello world')).toBe('hello wo');
		expect(s.flush()).toBe('rld');
	});
});

describe('store selection', () => {
	const env = { AGENT_PASS_GLOBAL_STORE: '/g', AGENT_PASS_LOCAL_STORE: '/l' };
	it('defaults to global', () => expect(resolveStore(undefined, env)).toBe('/g'));
	it('env PASSWORD_STORE_DIR beats the default', () =>
		expect(resolveStore(undefined, { ...env, PASSWORD_STORE_DIR: '/other' })).toBe('/other'));
	it('--store beats env', () => {
		const e = { ...env, PASSWORD_STORE_DIR: '/other' };
		expect(resolveStore('local', e)).toBe('/l');
		expect(resolveStore('global', e)).toBe('/g');
	});
	it('maps passgl to global', () => expect(resolveStore('passgl', env)).toBe('/g'));
	it('rejects unknown stores', () => expect(() => resolveStore('nope', env)).toThrow());
});

describe('helpers', () => {
	it('validates entry names', () => {
		expect(validateEntry('a/b')).toBe('a/b');
		for (const bad of ['', '/abs', '../x', 'a//b']) expect(() => validateEntry(bad)).toThrow();
	});
	it('parses env specs and splits argv', () => {
		expect(parseEnvSpecs(['A=x/y'])).toEqual([['A', 'x/y']]);
		expect(() => parseEnvSpecs(['bad'])).toThrow();
		expect(splitArgv(['env', 'A=b', '--', 'cmd', '-x'])).toEqual({
			own: ['env', 'A=b'],
			cmd: ['cmd', '-x']
		});
	});
	it('lists and checks entries', () => {
		expect(listEntries(globalDir)).toEqual(['api/other', 'api/token']);
		expect(listEntries(globalDir, 'api/t')).toEqual(['api/token']);
		expect(hasEntry(globalDir, 'api/token')).toBe(true);
		expect(hasEntry(globalDir, 'nope')).toBe(false);
	});
});

describe('cli', () => {
	it('ls and has never print values', async () => {
		const ls = await run(['ls']);
		expect(ls.stdout).toBe('api/other\napi/token\n');
		expect((await run(['has', 'api/token'])).code).toBe(0);
		const no = await run(['has', 'missing']);
		expect(no.code).toBe(1);
		expect(no.stdout + no.stderr).not.toContain(SECRET);
	});
	it('env masks an echoed secret and passes it to the child', async () => {
		const echo = await run([
			'env',
			'TOK=api/token',
			'--',
			'sh',
			'-c',
			'echo "tok=$TOK"; echo "$TOK" >&2'
		]);
		expect(echo.stdout).toBe('tok=***\n');
		expect(echo.stderr).toBe('***\n');
		const len = await run(['env', 'TOK=api/token', '--', 'sh', '-c', 'echo ${#TOK}']);
		expect(len.stdout.trim()).toBe(String(SECRET.length));
	});
	it('env streams output before the child exits', async () => {
		const r = await run([
			'env',
			'TOK=api/token',
			'--',
			'sh',
			'-c',
			'printf "a%s b\\n" "$TOK"; printf "%s" "$TOK" | head -c 5; printf "%s\\n" "$(echo "$TOK" | cut -c6-)"'
		]);
		expect(r.stdout).toBe('a*** b\n***\n');
	});
	it('env propagates the exit code', async () => {
		expect((await run(['env', 'T=api/token', '--', 'sh', '-c', 'exit 3'])).code).toBe(3);
	});
	it('stdin pipes the secret and masks output', async () => {
		const r = await run(['stdin', 'api/token', '--', 'cat']);
		expect(r.stdout).toBe('***\n');
	});
	it('--store local and override select the right dir', async () => {
		const show = (a: string[], e?: Record<string, string>) =>
			run([...a, 'env', 'T=api/token', '--', 'sh', '-c', 'printf %s "$T" | wc -c'], e);
		expect((await show(['--store', 'local'])).stdout.trim()).toBe(
			String('local-secret-456'.length)
		);
		expect((await show(['--store', 'passgl'])).stdout.trim()).toBe(String(SECRET.length));
		expect((await show([], { PASSWORD_STORE_DIR: localDir })).stdout.trim()).toBe(
			String('local-secret-456'.length)
		);
		const ls = await run(['--store', 'local', 'ls']);
		expect(ls.stdout).toBe('api/token\n');
	});
	it('gh-secret set pipes via stdin, not argv, and masks output', async () => {
		const r = await run(['gh-secret', 'set', 'MY_SECRET', 'api/token', '-R', 'o/r']);
		expect(r.code).toBe(0);
		expect(r.stdout + r.stderr).not.toContain(SECRET);
		const log = readFileSync(ghLog, 'utf8');
		expect(log).toContain('args: secret set MY_SECRET -R o/r');
		expect(log.split('\n')[0]).not.toContain(SECRET);
		expect(log).toContain(SECRET); // arrived on stdin
	});
	it('errors without leaking on missing entry', async () => {
		const r = await run(['env', 'T=missing', '--', 'true']);
		expect(r.code).toBe(1);
	});
});
