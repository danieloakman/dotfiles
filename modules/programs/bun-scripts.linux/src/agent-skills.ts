#! bun
import { cancel, isCancel, multiselect } from '@clack/prompts';
import { execFileSync } from 'child_process';
import {
	chmodSync,
	copyFileSync,
	existsSync,
	lstatSync,
	mkdirSync,
	readFileSync,
	readdirSync,
	readlinkSync,
	realpathSync,
	renameSync,
	rmSync,
	statSync,
	symlinkSync,
	unlinkSync,
	writeFileSync
} from 'fs';
import meow from 'meow';
import { homedir } from 'os';
import { join, relative, resolve, sep } from 'path';

import { dryFlag, exit, helpFlag } from './utils/cli';

const DMI_KEY = 'disable-model-invocation';
const FM_RE = /^---\n((?:.*?\n)?)---[ \t]*(?:\n|$)/s;

interface StoreSkill {
	path: string;
	previousNames: string[];
}
type Store = Record<string, StoreSkill>;

/** Skill names HM links globally (from the manifest `globalSkills`). */
let globalSkills = new Set<string>();
export const setGlobalSkills = (names: string[]) => (globalSkills = new Set(names));

interface Target {
	dir: string;
	/** Repo root when using the default project layout (enables .claude mirror). */
	mirrorRoot?: string;
}

// ---------- frontmatter ----------

function frontmatterLines(text: string): string[] {
	const m = FM_RE.exec(text);
	return m ? (m[1] ?? '').split('\n').filter((l, i, a) => !(i === a.length - 1 && l === '')) : [];
}

const unquote = (s: string) => s.trim().replace(/^['"]|['"]$/g, '');

/** Read `previous-names` from flat frontmatter (inline [a, b] or block list). */
export function parsePreviousNames(text: string): string[] {
	const lines = frontmatterLines(text);
	for (let i = 0; i < lines.length; i++) {
		const m = /^previous-names:\s*(.*)$/.exec(lines[i]!);
		if (!m) continue;
		const rest = m[1]!.trim();
		if (rest.startsWith('['))
			return rest
				.replace(/^\[|\]$/g, '')
				.split(',')
				.map(unquote)
				.filter(Boolean);
		if (rest) return [unquote(rest)];
		const out: string[] = [];
		for (const nxt of lines.slice(i + 1)) {
			const mm = /^\s+-\s*(.+)$/.exec(nxt);
			if (!mm) break;
			out.push(unquote(mm[1]!));
		}
		return out;
	}
	return [];
}

export function stripDmi(text: string): string {
	const m = FM_RE.exec(text);
	if (!m) return text;
	const kept = frontmatterLines(text).filter((l) => !l.startsWith(`${DMI_KEY}:`));
	return `---\n${kept.map((l) => `${l}\n`).join('')}---\n${text.slice(m[0].length)}`;
}

export function withDmi(text: string): string | null {
	if (!FM_RE.test(text)) return null;
	const stripped = stripDmi(text);
	const m = FM_RE.exec(stripped)!;
	return `---\n${m[1] ?? ''}${DMI_KEY}: true\n---\n${stripped.slice(m[0].length)}`;
}

function setDmi(skillMd: string): void {
	const out = withDmi(readFileSync(skillMd, 'utf8'));
	if (out === null) exit(`agent-skills: ${skillMd}: no YAML frontmatter, cannot set ${DMI_KEY}`);
	writeFileSync(skillMd, out);
}

/** Make the DMI key match `want`, regardless of what the store copy had. */
function normalizeDmi(skillMd: string, want: boolean): void {
	if (!isFile(skillMd)) return;
	const text = readFileSync(skillMd, 'utf8');
	if (want) return setDmi(skillMd);
	const out = stripDmi(text);
	if (out !== text) writeFileSync(skillMd, out);
}

function readDmi(skillMd: string): boolean {
	if (!isFile(skillMd)) return false;
	return frontmatterLines(readFileSync(skillMd, 'utf8')).some((l) =>
		new RegExp(`^${DMI_KEY}:\\s*true\\s*$`).test(l)
	);
}

// ---------- fs helpers ----------

function isFile(p: string): boolean {
	try {
		return statSync(p).isFile();
	} catch {
		return false;
	}
}

function isDir(p: string): boolean {
	try {
		return statSync(p).isDirectory();
	} catch {
		return false;
	}
}

/** True for any path entry incl. dangling symlinks. */
function present(p: string): boolean {
	try {
		lstatSync(p);
		return true;
	} catch {
		return false;
	}
}

function isSymlink(p: string): boolean {
	try {
		return lstatSync(p).isSymbolicLink();
	} catch {
		return false;
	}
}

function removePath(p: string): void {
	if (!present(p)) return;
	if (isSymlink(p)) unlinkSync(p);
	else rmSync(p, { recursive: true, force: true });
}

/** Copy following symlinks; normalise perms (store is read-only). */
function copyTree(src: string, dst: string): void {
	mkdirSync(dst, { recursive: true });
	for (const ent of readdirSync(src)) {
		const s = join(src, ent);
		const d = join(dst, ent);
		if (isDir(s)) copyTree(s, d);
		else {
			copyFileSync(s, d);
			chmodSync(d, statSync(s).mode & 0o111 ? 0o755 : 0o644);
		}
	}
}

function treeFiles(root: string, base = root): string[] {
	if (!isDir(root)) return [];
	return readdirSync(root).flatMap((e) => {
		const p = join(root, e);
		return isDir(p) ? treeFiles(p, base) : [relative(base, p)];
	});
}

// ---------- store ----------

function loadStore(): Store {
	const manifest = process.env.AGENT_SKILLS_MANIFEST;
	if (!manifest) exit('agent-skills: AGENT_SKILLS_MANIFEST is not set');
	const data = JSON.parse(readFileSync(manifest, 'utf8')) as {
		globalSkills?: string[];
		skills: Record<string, { path: string; 'previous-names'?: string[] }>;
	};
	setGlobalSkills(data.globalSkills ?? []);
	const store: Store = {};
	for (const [name, ent] of Object.entries(data.skills)) {
		const md = join(ent.path, 'SKILL.md');
		const text = isFile(md) ? readFileSync(md, 'utf8') : '';
		store[name] = {
			path: ent.path,
			previousNames: [...new Set([...(ent['previous-names'] ?? []), ...parsePreviousNames(text)])]
		};
	}
	return store;
}

/** Map a dir name to a store skill name (direct or via previous-names). */
function resolveInstalled(store: Store, name: string): string | null {
	if (store[name]) return name;
	for (const [sname, ent] of Object.entries(store))
		if (ent.previousNames.includes(name)) return sname;
	return null;
}

function lookupRequest(store: Store, name: string): string {
	return (
		resolveInstalled(store, name) ??
		exit(`agent-skills: unknown skill '${name}' (see \`agent-skills list\`)`)
	);
}

// ---------- target ----------

const mirrorPath = (t: Target, name: string) =>
	t.mirrorRoot ? join(t.mirrorRoot, '.claude', 'skills', name) : null;
/** Relative to .claude/skills: `..` is .claude, `../..` is the repo root. */
const mirrorWant = (name: string) => join('..', '..', '.agents', 'skills', name);

function gitToplevel(): string | null {
	try {
		const out = execFileSync('git', ['rev-parse', '--show-toplevel'], {
			encoding: 'utf8',
			stdio: ['ignore', 'pipe', 'ignore']
		}).trim();
		return out || null;
	} catch {
		return null;
	}
}

function resolveTarget(output: string | undefined, required = true, global = false): Target | null {
	if (global) {
		if (output) exit('agent-skills: --global and -o/--output are mutually exclusive');
		const home = homedir();
		return { dir: join(home, '.agents', 'skills'), mirrorRoot: home };
	}
	if (output) return { dir: resolve(output.replace(/^~(?=$|\/)/, homedir())) };
	const top = gitToplevel();
	if (top) return { dir: join(top, '.agents', 'skills'), mirrorRoot: top };
	const botsDir = join(homedir(), '.orca', 'bots');
	const bots = present(botsDir) ? realpathSync(botsDir) : botsDir;
	const cwd = realpathSync(process.cwd());
	if (cwd.startsWith(bots + sep) && cwd.length > bots.length + 1) {
		const bot = cwd.slice(bots.length + 1).split(sep)[0]!;
		return { dir: join(bots, bot, 'skills') };
	}
	if (required) exit('agent-skills: not in a git repo or under ~/.orca/bots/<bot>/; pass -o DIR');
	return null;
}

function checkMirror(t: Target, name: string, force: boolean): void {
	const link = mirrorPath(t, name);
	if (!link || !present(link)) return;
	if (isSymlink(link) && readlinkSync(link) === mirrorWant(name)) return;
	if (!force) exit(`agent-skills: ${link} exists; use --force`);
}

function linkMirror(t: Target, name: string): void {
	const link = mirrorPath(t, name);
	if (!link) return;
	mkdirSync(join(link, '..'), { recursive: true });
	const pid = process.pid;
	const tmp = join(link, '..', `.${name}.tmp-${pid}`);
	const bak = join(link, '..', `.${name}.bak-${pid}`);
	// A real mirror dir (--force) is moved aside, not deleted, until the link is in place.
	const moved = present(link) && !isSymlink(link);
	removePath(tmp);
	try {
		if (moved) {
			removePath(bak);
			renameSync(link, bak);
		}
		symlinkSync(mirrorWant(name), tmp);
		renameSync(tmp, link);
	} catch (e) {
		removePath(tmp);
		if (moved && present(bak) && !present(link)) renameSync(bak, link);
		throw e;
	}
	if (moved) removePath(bak);
}

/** `-g` leftovers: real (non-symlink) store-named dirs in ~/.claude/skills, never HM-managed. */
function legacyGlobalNames(store: Store, t: Target): string[] {
	const root = t.mirrorRoot && join(t.mirrorRoot, '.claude', 'skills');
	if (!root || !isDir(root)) return [];
	return readdirSync(root)
		.filter((n) => !n.startsWith('.') && !globalSkills.has(n))
		.filter((n) => !isSymlink(join(root, n)) && isFile(join(root, n, 'SKILL.md')))
		.filter((n) => resolveInstalled(store, n))
		.sort();
}

function installedNames(t: Target): string[] {
	if (!isDir(t.dir)) return [];
	return readdirSync(t.dir)
		.filter(
			(n) => !n.startsWith('.') && isDir(join(t.dir, n)) && isFile(join(t.dir, n, 'SKILL.md'))
		)
		.sort();
}

// ---------- commands ----------

/**
 * Stage a copy, then swap it in with the mirror; roll back on any failure.
 * `replaces` are other installed dir names (renames) removed on success.
 */
function publish(
	store: Store,
	t: Target,
	sname: string,
	dmi: boolean,
	force: boolean,
	replaces: string[] = []
): void {
	checkMirror(t, sname, force);
	mkdirSync(t.dir, { recursive: true });
	const pid = process.pid;
	const stage = join(t.dir, `.${sname}.stage-${pid}`);
	removePath(stage);
	const backups = new Map<string, string>();
	const oldLinks = new Map<string, string>();
	try {
		copyTree(store[sname]!.path, stage);
		normalizeDmi(join(stage, 'SKILL.md'), dmi);
		for (const n of new Set([sname, ...replaces])) {
			const d = join(t.dir, n);
			if (present(d)) {
				const bak = join(t.dir, `.${n}.bak-${pid}`);
				removePath(bak);
				renameSync(d, bak);
				backups.set(n, bak);
			}
		}
		renameSync(stage, join(t.dir, sname));
		for (const n of replaces) {
			const ol = n !== sname ? mirrorPath(t, n) : null;
			if (ol && isSymlink(ol)) {
				oldLinks.set(n, readlinkSync(ol));
				unlinkSync(ol);
			}
		}
		linkMirror(t, sname);
	} catch (e) {
		removePath(stage);
		removePath(join(t.dir, sname));
		for (const [n, bak] of backups) renameSync(bak, join(t.dir, n));
		for (const [n, dest] of oldLinks) {
			const ol = mirrorPath(t, n)!;
			if (!isSymlink(ol)) symlinkSync(dest, ol);
		}
		throw e;
	}
	for (const bak of backups.values()) removePath(bak);
}

type DmiMode = 'set' | 'clear' | 'preserve';

interface Flags {
	output?: string;
	global?: boolean;
	force: boolean;
	dmi: DmiMode;
	missing: boolean;
	interactive: boolean;
	dryRun?: boolean;
}

/** Derive tri-state from raw argv (meow folds `--no-dmi` into `dmi=false`). */
export function parseDmiMode(args: string[]): DmiMode {
	const argv = args.slice(0, args.includes('--') ? args.indexOf('--') : undefined);
	const on = argv.includes('--dmi');
	const off = argv.includes('--no-dmi');
	if (on && off) exit('agent-skills: --dmi and --no-dmi are mutually exclusive');
	return on ? 'set' : off ? 'clear' : 'preserve';
}

/** Validate -i against names and other flags; exits on misuse. */
export function checkInteractive(names: string[], f: Flags, tty: boolean): void {
	if (!f.interactive) return;
	if (!tty) exit('agent-skills: --interactive needs a TTY (stdin and stderr)');
	if (names.length) exit('agent-skills: --interactive cannot be combined with skill names');
	if (f.force || f.missing)
		exit('agent-skills: --force/--missing cannot be combined with --interactive');
}

interface Choice {
	value: string;
	label: string;
}

/** Multiselect, default none. Returns null on cancel, [] on empty selection. */
async function pick(message: string, choices: Choice[]): Promise<string[] | null> {
	const result = await multiselect({
		message,
		options: choices,
		required: false,
		output: process.stderr
	});
	if (isCancel(result)) {
		cancel('Cancelled.', { output: process.stderr });
		return null;
	}
	return result;
}

/** Non-global store skills not installed at the target (previous names count as installed). */
export function installCandidates(store: Store, t: Target): string[] {
	return Object.keys(store)
		.sort()
		.filter((n) => !globalSkills.has(n))
		.filter((n) => ![n, ...store[n]!.previousNames].some((o) => present(join(t.dir, o))));
}

/** HM links `global-skills` into ~/.claude/skills (the -g mirror); never touch them there. */
function refuseHm(f: Flags, ...names: string[]): void {
	const hit = f.global ? names.find((n) => globalSkills.has(n)) : undefined;
	if (hit)
		exit(`agent-skills: ${hit} is Home Manager-managed (global-skills); refusing with --global`);
}

async function cmdInstall(names: string[], f: Flags): Promise<void> {
	const store = loadStore();
	const t = resolveTarget(f.output, true, f.global)!;
	const oldDirs = (sname: string) =>
		store[sname]!.previousNames.filter((n) => present(join(t.dir, n)));
	if (f.interactive) {
		const choices = installCandidates(store, t).map((n) => ({ value: n, label: n }));
		if (!choices.length) return void console.log('nothing to install');
		const picked = await pick('Install skills', choices);
		if (!picked) return;
		if (!picked.length) return void console.log('nothing selected');
		names = picked;
	} else if (!names.length) exit('agent-skills: install needs at least one skill name');
	for (const name of names) {
		const sname = lookupRequest(store, name);
		refuseHm(f, name, sname);
		const olds = oldDirs(sname);
		if (f.missing && (olds.length || present(join(t.dir, sname)))) {
			console.log(`skip ${sname} (already installed)`);
			continue;
		}
		const dest = join(t.dir, sname);
		if (!f.force) {
			if (present(dest)) exit(`agent-skills: ${dest} exists; use --force`);
			if (olds.length)
				exit(`agent-skills: ${sname} exists as ${olds.join(', ')} in ${t.dir}; use --force`);
		}
		if (f.dryRun) {
			console.log(`Dry run: would install ${sname} -> ${dest}`);
			continue;
		}
		publish(store, t, sname, f.dmi === 'set', f.force, olds);
		console.log(`installed ${sname} -> ${dest}`);
	}
}

/** Installed skills that differ from the store or are renamed there. */
export function changedPairs(
	store: Store,
	t: Target
): { old: string; sname: string; renamed: boolean }[] {
	return installedNames(t).flatMap((old) => {
		const sname = resolveInstalled(store, old);
		if (!sname) return [];
		const renamed = old !== sname;
		return renamed || diffOne(store, old, sname, t, true) ? [{ old, sname, renamed }] : [];
	});
}

export function updateLabel(
	c: { old: string; sname: string; renamed: boolean },
	t: Target
): string {
	const tag = c.renamed ? `renamed was ${c.old}` : 'changed';
	const dmi = readDmi(join(t.dir, c.old, 'SKILL.md')) ? ' dmi' : '';
	return `${c.sname} [${tag}]${dmi}`;
}

async function cmdUpdate(names: string[], f: Flags): Promise<void> {
	const store = loadStore();
	const t = resolveTarget(f.output, true, f.global)!;
	let pairs: [string, string][];
	if (f.interactive) {
		const cands = changedPairs(store, t).filter((c) => !(f.global && globalSkills.has(c.sname)));
		if (!cands.length) return void console.log('nothing to update');
		const picked = await pick(
			'Update skills',
			cands.map((c) => ({ value: c.old, label: updateLabel(c, t) }))
		);
		if (!picked) return;
		if (!picked.length) return void console.log('nothing selected');
		pairs = picked.map((old) => [old, resolveInstalled(store, old)!]);
	} else if (names.length) {
		pairs = names.flatMap((name) => {
			const sname = lookupRequest(store, name);
			refuseHm(f, name, sname);
			const cands = installedNames(t).filter((n) => resolveInstalled(store, n) === sname);
			if (!cands.length) exit(`agent-skills: ${sname} is not installed in ${t.dir}`);
			return cands.map((c) => [c, sname] as [string, string]);
		});
	} else {
		pairs = installedNames(t).flatMap((n) => {
			const s = resolveInstalled(store, n);
			return s && !(f.global && globalSkills.has(s)) ? [[n, s] as [string, string]] : [];
		});
	}
	if (!pairs.length) return void console.log('nothing to update');
	for (const [old, sname] of pairs) {
		const dmi =
			f.dmi === 'set' ? true : f.dmi === 'clear' ? false : readDmi(join(t.dir, old, 'SKILL.md'));
		if (f.dryRun) {
			console.log(`Dry run: would update ${sname}${old !== sname ? ` (was ${old})` : ''}`);
			continue;
		}
		publish(store, t, sname, dmi, true, old !== sname ? [old] : []);
		console.log(`updated ${sname}${old !== sname ? ` (was ${old})` : ''}`);
	}
}

/** Minimal LCS line diff, printed as -/+ with 2 lines of context. */
export function unifiedDiff(a: string, b: string, labelA: string, labelB: string): string {
	const x = a.split('\n');
	const y = b.split('\n');
	const dp = Array.from({ length: x.length + 1 }, () => new Array<number>(y.length + 1).fill(0));
	for (let i = x.length - 1; i >= 0; i--)
		for (let j = y.length - 1; j >= 0; j--)
			dp[i]![j] = x[i] === y[j] ? dp[i + 1]![j + 1]! + 1 : Math.max(dp[i + 1]![j]!, dp[i]![j + 1]!);
	const ops: string[] = [];
	let i = 0;
	let j = 0;
	while (i < x.length || j < y.length) {
		if (i < x.length && j < y.length && x[i] === y[j]) (ops.push(` ${x[i++]}`), j++);
		else if (i < x.length && (j === y.length || dp[i + 1]![j]! >= dp[i]![j + 1]!))
			ops.push(`-${x[i++]}`);
		else ops.push(`+${y[j++]}`);
	}
	const keep = new Array<boolean>(ops.length).fill(false);
	ops.forEach((o, k) => {
		if (o[0] === ' ') return;
		for (let c = Math.max(0, k - 2); c <= Math.min(ops.length - 1, k + 2); c++) keep[c] = true;
	});
	return [`--- ${labelA}`, `+++ ${labelB}`, ...ops.filter((_, k) => keep[k])].join('\n');
}

function readText(p: string, isMd: boolean): string | null {
	let text: string;
	try {
		text = new TextDecoder('utf-8', { fatal: true }).decode(readFileSync(p));
	} catch {
		return null;
	}
	return isMd ? stripDmi(text) : text;
}

function diffOne(
	store: Store,
	installed: string,
	sname: string,
	t: Target,
	quiet = false
): boolean {
	const log = quiet ? () => {} : console.log;
	const inst = join(t.dir, installed);
	const src = store[sname]!.path;
	let differs = false;
	for (const rel of [...new Set([...treeFiles(inst), ...treeFiles(src)])].sort()) {
		const a = join(inst, rel);
		const b = join(src, rel);
		if (!present(a)) {
			log(`only in store: store/${sname}/${rel}`);
			differs = true;
		} else if (!present(b)) {
			log(`only installed: installed/${installed}/${rel}`);
			differs = true;
		} else {
			const md = rel === 'SKILL.md';
			const ta = readText(a, md);
			const tb = readText(b, md);
			if (ta === null || tb === null) {
				if (!readFileSync(a).equals(readFileSync(b))) {
					log(`binary files differ: ${rel}`);
					differs = true;
				}
			} else if (ta !== tb) {
				differs = true;
				log(unifiedDiff(ta, tb, `installed/${installed}/${rel}`, `store/${sname}/${rel}`));
			}
		}
	}
	if (installed !== sname) {
		log(`note: ${installed} renamed to ${sname} in store`);
		differs = true;
	}
	return differs;
}

function cmdDiff(name: string | undefined, f: Flags): void {
	const store = loadStore();
	const t = resolveTarget(f.output, true, f.global)!;
	let names: string[];
	if (name) {
		const sname = lookupRequest(store, name);
		names = installedNames(t).filter((n) => resolveInstalled(store, n) === sname);
		if (!names.length) exit(`agent-skills: ${sname} is not installed in ${t.dir}`);
	} else names = installedNames(t).filter((n) => resolveInstalled(store, n));
	let any = false;
	for (const n of names) any = diffOne(store, n, resolveInstalled(store, n)!, t) || any;
	process.exit(any ? 1 : 0);
}

function cmdRemove(names: string[], f: Flags): void {
	if (!names.length) exit('agent-skills: remove needs at least one skill name');
	const store = loadStore();
	const t = resolveTarget(f.output, true, f.global)!;
	for (const name of names) {
		const sname = resolveInstalled(store, name) ?? name;
		refuseHm(f, name, sname);
		const cands = new Set([name, sname, ...(store[sname]?.previousNames ?? [])]);
		const found = [...cands].filter((n) => present(join(t.dir, n)));
		const legacy = f.global
			? legacyGlobalNames(store, t).filter((n) => cands.has(n) && !globalSkills.has(n))
			: [];
		if (!found.length && !legacy.length) exit(`agent-skills: ${name} is not installed in ${t.dir}`);
		for (const n of legacy) {
			const dir = mirrorPath(t, n)!;
			if (f.dryRun) console.log(`Dry run: would remove legacy ${dir}`);
			else {
				removePath(dir);
				console.log(`removed legacy ${n}`);
			}
		}
		for (const n of found) {
			if (f.dryRun) {
				console.log(`Dry run: would remove ${join(t.dir, n)}`);
				continue;
			}
			removePath(join(t.dir, n));
			const link = mirrorPath(t, n);
			if (link && isSymlink(link)) unlinkSync(link);
			console.log(`removed ${n}`);
		}
	}
}

function cmdList(f: Flags): void {
	const store = loadStore();
	const t = resolveTarget(f.output, false, f.global);
	const inst = new Map<string, string | null>();
	if (t) for (const n of installedNames(t)) inst.set(n, resolveInstalled(store, n));
	console.log('store:');
	for (const name of Object.keys(store).sort()) {
		const ent = store[name]!;
		const flag =
			(globalSkills.has(name) ? ' [global]' : '') +
			([...inst.values()].includes(name) ? ' [installed]' : '');
		const prev = ent.previousNames.length ? ` (previously: ${ent.previousNames.join(', ')})` : '';
		console.log(`  ${name}${flag}${prev}`);
	}
	if (t) {
		console.log(`installed in ${t.dir}:`);
		for (const [n, s] of inst) {
			const dmi = readDmi(join(t.dir, n, 'SKILL.md')) ? ' dmi' : '';
			const note = s === n ? '' : s ? ` (store name: ${s})` : ' (not in store)';
			console.log(`  ${n}${dmi}${note}`);
		}
		const legacy = f.global ? legacyGlobalNames(store, t) : [];
		if (legacy.length) {
			console.log(
				`legacy copies in ${join(t.mirrorRoot!, '.claude', 'skills')} (remove -g deletes):`
			);
			for (const n of legacy) console.log(`  ${n}`);
		}
	}
}

// ---------- main ----------

const COMMANDS = ['install', 'i', 'remove', 'rm', 'update', 'u', 'up', 'diff', 'list', 'ls'];

if (import.meta.main) {
	const cli = meow(
		`
  Usage
    agent-skills <command> [options]

  Commands
    install|i <name...>   copy skills from the store
    remove|rm <name...>   delete installed skills (and .claude mirror)
    update|u|up [name...] re-copy installed skills from the store (all if none named)
    diff [name]           diff installed vs store (exit 1 if different)
    list|ls               show store inventory and installed skills

  Options
    -o, --output <dir>  target skills dir (copy only, no .claude mirror)
    -g, --global        target ~/.agents/skills + ~/.claude/skills mirror (all agents; not with -o)
    -i, --interactive   pick skills in a multiselect (install, update; needs a TTY;
                        no names, --force or --missing)
    --dmi               set disable-model-invocation on every skill touched
    --no-dmi            install: leave DMI off; update: clear DMI on skills touched
                        (update with neither flag preserves each skill's DMI)
    --force             overwrite existing (install)
    --missing           skip skills already installed, incl. previous names (install)
    -n, --dry-run       install/update/remove: print what would change, touch nothing

  Target: git repo -> .agents/skills (+ .claude/skills/<name> symlink);
  under ~/.orca/bots/<bot>/ -> <bot>/skills; -g -> ~/.claude/skills; otherwise -o is required.
  Store manifest: $AGENT_SKILLS_MANIFEST
`,
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			autoHelp: false,
			flags: {
				...helpFlag,
				...dryFlag,
				output: { type: 'string', shortFlag: 'o' },
				global: { type: 'boolean', shortFlag: 'g', default: false },
				dmi: { type: 'boolean' },
				interactive: { type: 'boolean', shortFlag: 'i', default: false },
				force: { type: 'boolean', default: false },
				missing: { type: 'boolean', default: false }
			}
		}
	);
	const [cmd = '', ...rest] = cli.input;
	if (cli.flags.help || !cmd) {
		cli.showHelp(cmd ? 0 : 1);
	}
	const f: Flags = { ...cli.flags, dmi: parseDmiMode(process.argv.slice(2)) };
	if (!COMMANDS.includes(cmd)) exit(`agent-skills: unknown command '${cmd}'`);
	if (['install', 'i', 'update', 'u', 'up'].includes(cmd))
		checkInteractive(rest, f, !!process.stdin.isTTY && !!process.stderr.isTTY);
	else if (f.interactive) exit(`agent-skills: --interactive only applies to install and update`);
	switch (cmd) {
		case 'install':
		case 'i':
			await cmdInstall(rest, f);
			break;
		case 'remove':
		case 'rm':
			cmdRemove(rest, f);
			break;
		case 'update':
		case 'u':
		case 'up':
			await cmdUpdate(rest, f);
			break;
		case 'diff':
			cmdDiff(rest[0], f);
			break;
		case 'list':
		case 'ls':
			cmdList(f);
			break;
		default:
			exit(`agent-skills: unknown command '${cmd}'`);
	}
}
