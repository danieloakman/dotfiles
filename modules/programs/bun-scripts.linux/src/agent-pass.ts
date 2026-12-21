#! bun
import { existsSync, readdirSync } from 'fs';
import meow from 'meow';
import { homedir } from 'os';
import { join } from 'path';

import { dryFlag, exit, helpFlag } from './utils/cli';

export const MASK = '***';

export type StoreName = 'global' | 'local';

const STORE_ALIASES: Record<string, StoreName> = {
	global: 'global',
	local: 'local',
	passgl: 'global'
};

/** Default dirs, overridable through env so nix can set them per host. */
export function storeDefaults(env: NodeJS.ProcessEnv = process.env): Record<StoreName, string> {
	return {
		global: env.AGENT_PASS_GLOBAL_STORE ?? join(homedir(), 'repos/personal/pwd-store'),
		local: env.AGENT_PASS_LOCAL_STORE ?? join(homedir(), '.password-store')
	};
}

/** `--store` flag beats a caller-set PASSWORD_STORE_DIR, which beats the global default. */
export function resolveStore(
	store: string | undefined,
	env: NodeJS.ProcessEnv = process.env
): string {
	const defaults = storeDefaults(env);
	if (store) {
		const name = STORE_ALIASES[store.toLowerCase()];
		if (!name) throw new Error(`Unknown store "${store}" (use global or local)`);
		return defaults[name];
	}
	return env.PASSWORD_STORE_DIR || defaults.global;
}

export function validateEntry(entry: string): string {
	if (!entry || entry.startsWith('/') || entry.split('/').some((p) => p === '..' || p === ''))
		throw new Error(`Invalid entry name "${entry}"`);
	return entry;
}

/** Replace every secret (longest first) with `***`. Best effort: exact matches only. */
export function scrub(text: string, secrets: string[]): string {
	const values = [...new Set(secrets.filter((s) => s.length > 0))].sort(
		(a, b) => b.length - a.length
	);
	return values.reduce((out, s) => out.split(s).join(MASK), text);
}

export const MIN_SCRUB_LEN = 4;

/**
 * Values to scrub for a secret: the whole contents plus each line, keeping only
 * those at least MIN_SCRUB_LEN long so short values do not mangle output.
 */
export function scrubValues(secret: string): string[] {
	const values = [secret, ...secret.split('\n').map((l) => l.trim())].filter(
		(v) => v.length >= MIN_SCRUB_LEN
	);
	if (values.length === 0)
		console.error(
			`agent-pass: secret shorter than ${MIN_SCRUB_LEN} chars is not scrubbed from output`
		);
	return [...new Set(values)];
}

/**
 * Incremental scrubber: holds back the tail of the buffer that could still be
 * the start of a secret, so values split across chunks are masked.
 */
export function makeScrubber(secrets: string[]) {
	const hold = Math.max(0, ...secrets.map((s) => s.length)) - 1;
	let buf = '';
	return {
		push(chunk: string): string {
			buf += chunk;
			let cut = Math.max(0, buf.length - hold);
			// Move the cut past any secret occurrence that straddles it.
			for (let moved = true; moved; ) {
				moved = false;
				for (const s of secrets) {
					for (let i = buf.indexOf(s); i >= 0 && i < cut; i = buf.indexOf(s, i + 1)) {
						if (i + s.length > cut) {
							cut = i + s.length;
							moved = true;
						}
					}
				}
			}
			const out = scrub(buf.slice(0, cut), secrets);
			buf = buf.slice(cut);
			return out;
		},
		flush(): string {
			const out = scrub(buf, secrets);
			buf = '';
			return out;
		}
	};
}

export function listEntries(store: string, prefix = ''): string[] {
	const out: string[] = [];
	const walk = (dir: string, rel: string) => {
		for (const d of readdirSync(dir, { withFileTypes: true })) {
			if (d.name.startsWith('.')) continue;
			if (d.isDirectory()) walk(join(dir, d.name), `${rel}${d.name}/`);
			else if (d.name.endsWith('.gpg')) out.push(`${rel}${d.name.slice(0, -4)}`);
		}
	};
	if (existsSync(store)) walk(store, '');
	return out.filter((e) => e.startsWith(prefix)).sort();
}

export const hasEntry = (store: string, entry: string) =>
	existsSync(join(store, `${validateEntry(entry)}.gpg`));

/** Read a secret via real `pass show` without ever writing it to our stdout. */
export async function readSecret(store: string, entry: string): Promise<string> {
	validateEntry(entry);
	const proc = Bun.spawn(['pass', 'show', entry], {
		env: { ...process.env, PASSWORD_STORE_DIR: store },
		stdout: 'pipe',
		stderr: 'pipe'
	});
	const [out, err, code] = await Promise.all([
		new Response(proc.stdout).text(),
		new Response(proc.stderr).text(),
		proc.exited
	]);
	if (code !== 0) throw new Error(`pass show failed for "${entry}": ${scrub(err, [out]).trim()}`);
	return out.replace(/\r?\n$/, '');
}

/** Run a command, scrub secrets from its output, and return its exit code. */
export async function runScrubbed(
	cmd: string[],
	opts: { env?: Record<string, string>; stdin?: string; secrets: string[] }
): Promise<number> {
	const proc = Bun.spawn(cmd, {
		env: { ...process.env, ...opts.env },
		stdin: opts.stdin === undefined ? 'inherit' : new Blob([opts.stdin]),
		stdout: 'pipe',
		stderr: 'pipe'
	});
	// Streamed, with a held-back tail per stream so split secrets are still caught.
	const pipe = async (stream: ReadableStream<Uint8Array>, sink: NodeJS.WriteStream) => {
		const scrubber = makeScrubber(opts.secrets);
		const decoder = new TextDecoder();
		for await (const chunk of stream as unknown as AsyncIterable<Uint8Array>) {
			const out = scrubber.push(decoder.decode(chunk, { stream: true }));
			if (out) sink.write(out);
		}
		sink.write(scrubber.push(decoder.decode()) + scrubber.flush());
	};
	const [, , code] = await Promise.all([
		pipe(proc.stdout, process.stdout),
		pipe(proc.stderr, process.stderr),
		proc.exited
	]);
	return code;
}

export function parseEnvSpecs(specs: string[]): [string, string][] {
	if (specs.length === 0) throw new Error('Expected VAR=entry [VAR=entry ...] -- cmd args');
	return specs.map((s) => {
		const i = s.indexOf('=');
		if (i <= 0) throw new Error(`Expected VAR=entry, got "${s}"`);
		const name = s.slice(0, i);
		if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) throw new Error(`Invalid variable name "${name}"`);
		return [name, s.slice(i + 1)];
	});
}

/** Split argv at the first `--` so the child's flags never reach meow. */
export function splitArgv(argv: string[]): { own: string[]; cmd: string[] } {
	const i = argv.indexOf('--');
	return i < 0 ? { own: argv, cmd: [] } : { own: argv.slice(0, i), cmd: argv.slice(i + 1) };
}

const dryRun = (what: string) =>
	console.log(`Dry run (nothing run, no secret read): would ${what}`);

async function main() {
	const { own, cmd } = splitArgv(process.argv.slice(2));
	const cli = meow(
		`
    -- Use pass secrets without printing them --

    Usage:
    $ agent-pass [--store global|local] ls [prefix]
    $ agent-pass has <entry>
    $ agent-pass env VAR=entry [VAR=entry ...] -- cmd args
    $ agent-pass stdin <entry> -- cmd args
    $ agent-pass gh-secret set <NAME> <entry> [-R owner/repo]

    Options:
    --store, -s   global (default) or local; overrides PASSWORD_STORE_DIR
    --repo, -R    Repo for gh-secret
    --dry-run, -n env/stdin/gh-secret: print what would run (no secret read, nothing run)
    --help, -h    Show help

    There is no way to print a secret. Child output has secrets replaced by ***
    (best effort: exact matches only).
  `,
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			argv: own,
			flags: {
				...helpFlag,
				...dryFlag,
				store: { type: 'string', shortFlag: 's' },
				repo: { type: 'string', shortFlag: 'R' }
			}
		}
	);
	if (cli.flags.help) cli.showHelp(0);

	const [sub, ...rest] = cli.input;
	const store = resolveStore(cli.flags.store);

	const needCmd = () => (cmd.length ? cmd : exit('Missing command after --'));
	switch (sub) {
		case 'ls':
			for (const e of listEntries(store, rest[0])) console.log(e);
			return;
		case 'has':
			if (!rest[0]) exit('Usage: agent-pass has <entry>');
			process.exit(hasEntry(store, rest[0]) ? 0 : 1);
		// eslint-disable-next-line no-fallthrough
		case 'env': {
			const specs = parseEnvSpecs(rest);
			const argv = needCmd();
			if (cli.flags.dryRun)
				return dryRun(
					`run ${argv.join(' ')} with ${specs.map(([n, e]) => `${n}=<${e}>`).join(' ')}`
				);
			const env: Record<string, string> = {};
			const secrets: string[] = [];
			for (const [name, entry] of specs) {
				const value = await readSecret(store, entry);
				env[name] = value;
				secrets.push(...scrubValues(value));
			}
			process.exit(await runScrubbed(argv, { env, secrets }));
		}
		// eslint-disable-next-line no-fallthrough
		case 'stdin': {
			if (!rest[0]) exit('Usage: agent-pass stdin <entry> -- cmd args');
			const argv = needCmd();
			if (cli.flags.dryRun) return dryRun(`run ${argv.join(' ')} with <${rest[0]}> on stdin`);
			const value = await readSecret(store, rest[0]);
			process.exit(await runScrubbed(argv, { stdin: `${value}\n`, secrets: scrubValues(value) }));
		}
		// eslint-disable-next-line no-fallthrough
		case 'gh-secret': {
			const [action, name, entry] = rest;
			if (action !== 'set' || !name || !entry)
				exit('Usage: agent-pass gh-secret set <NAME> <entry> [-R owner/repo]');
			const argv = ['gh', 'secret', 'set', name, ...(cli.flags.repo ? ['-R', cli.flags.repo] : [])];
			if (cli.flags.dryRun) return dryRun(`run ${argv.join(' ')} with <${entry}> on stdin`);
			const value = await readSecret(store, entry);
			process.exit(await runScrubbed(argv, { stdin: value, secrets: scrubValues(value) }));
		}
		// eslint-disable-next-line no-fallthrough
		default:
			cli.showHelp(1);
	}
}

if (import.meta.main) {
	await main().catch((e: Error) => exit(e.message));
}
