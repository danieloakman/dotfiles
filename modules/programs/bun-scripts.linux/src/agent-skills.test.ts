import { describe, expect, test } from 'bun:test';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync } from 'fs';
import { tmpdir } from 'os';
import { join } from 'path';

import { parseDmiMode } from './agent-skills';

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
	const md = (n: string) => readFileSync(join(out, n, 'SKILL.md'), 'utf8');
	return { run, md, store };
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
