#! bun
import { cancel, isCancel, multiselect } from '@clack/prompts';
import { execFileSync } from 'child_process';
import {
	chmodSync,
	copyFileSync,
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
import { basename, dirname, join, relative, resolve, sep } from 'path';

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
	/** Repo root (or $HOME for -g) when using the default layout (enables .claude mirror). */
	mirrorRoot?: string;
	/** -g: entries are symlinks into the HM store link farm, not copies. */
	global?: boolean;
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

/** Read-only trees (copied from /nix/store) cannot be emptied until dirs are writable. */
function makeWritable(p: string): void {
	if (isSymlink(p) || !isDir(p)) return;
	chmodSync(p, statSync(p).mode | 0o700);
	for (const e of readdirSync(p)) makeWritable(join(p, e));
}

function removePath(p: string): void {
	if (!present(p)) return;
	if (isSymlink(p)) return unlinkSync(p);
	makeWritable(p);
	rmSync(p, { recursive: true, force: true });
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

/** Same file set and bytes (following symlinks); DMI counts. */
function treeEqual(a: string, b: string): boolean {
	const fa = treeFiles(a).sort();
	const fb = treeFiles(b).sort();
	if (fa.length !== fb.length || fa.some((f, i) => f !== fb[i])) return false;
	return fa.every((f) => readFileSync(join(a, f)).equals(readFileSync(join(b, f))));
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

/** Stable HM link farm of the store (skill-store.nix); -g links point here, not at /nix/store. */
export const linkRoot = () => join(homedir(), '.local', 'share', 'agent-skills', 'store');
const storeLink = (name: string) => join(linkRoot(), name);
const ownAgentsLink = (dest: string) => dest.startsWith(linkRoot() + sep);

const mirrorPath = (t: Target, name: string) =>
	t.mirrorRoot ? join(t.mirrorRoot, '.claude', 'skills', name) : null;
/** Relative to .claude/skills: `..` is .claude, `../..` is the repo root / $HOME. */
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
		return { dir: join(home, '.agents', 'skills'), mirrorRoot: home, global: true };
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
	if (required)
		exit(
			'agent-skills: no target: not in a git repo or under ~/.orca/bots/<bot>/; pass -o DIR or -g'
		);
	return null;
}

const sibling = (p: string, kind: string) =>
	join(dirname(p), `.${basename(p)}.${kind}-${process.pid}`);

/**
 * Why a link to `want` cannot go at `p` (null = ok). Own symlinks (`own(dest)`) are
 * replaced; foreign symlinks never, even with --force; real dirs only when identical
 * to `src` or with --force.
 */
function linkBlocker(
	p: string | null,
	own: (dest: string) => boolean,
	src: string,
	force: boolean
): string | null {
	if (!p || !present(p)) return null;
	if (isSymlink(p))
		return own(readlinkSync(p)) ? null : `${p} is a foreign symlink; not touching it`;
	if (force || (isDir(p) && treeEqual(p, src))) return null;
	return `${p} exists and differs from the store; use --force`;
}

/**
 * Point each `p` at its `want` as one step: real dirs are backed up, and on any failure
 * every new link is undone and every backup / previous link restored.
 */
function placeLinks(pairs: [string, string][]): void {
	const done: { p: string; bak?: string; prev?: string }[] = [];
	try {
		for (const [p, want] of pairs) {
			if (isSymlink(p) && readlinkSync(p) === want) continue;
			mkdirSync(dirname(p), { recursive: true });
			const tmp = sibling(p, 'tmp');
			removePath(tmp);
			symlinkSync(want, tmp);
			const ent: { p: string; bak?: string; prev?: string } = { p };
			try {
				if (isSymlink(p)) ent.prev = readlinkSync(p);
				else if (present(p)) {
					ent.bak = sibling(p, 'bak');
					removePath(ent.bak);
					renameSync(p, ent.bak);
				}
				done.push(ent);
				renameSync(tmp, p);
			} catch (e) {
				removePath(tmp);
				throw e;
			}
		}
	} catch (e) {
		for (const { p, bak, prev } of done.reverse()) {
			if (isSymlink(p)) unlinkSync(p);
			if (bak) renameSync(bak, p);
			else if (prev !== undefined) symlinkSync(prev, p);
		}
		throw e;
	}
	for (const { bak } of done) if (bak) removePath(bak);
}

const placeLink = (p: string, want: string) => placeLinks([[p, want]]);

/** Remove `p` if it is our symlink (or, with `dirs`, a validated real dir). */
function dropOwned(p: string | null, own: (dest: string) => boolean, dirs: boolean): void {
	if (!p || !present(p)) return;
	if (isSymlink(p)) {
		if (own(readlinkSync(p))) unlinkSync(p);
	} else if (dirs) removePath(p);
}

const ownMirror = (name: string) => (dest: string) => dest === mirrorWant(name);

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

/** Copy installs: real dirs with SKILL.md (symlinks there are not ours). */
function installedNames(t: Target): string[] {
	if (!isDir(t.dir)) return [];
	return readdirSync(t.dir)
		.filter((n) => !n.startsWith('.') && !isSymlink(join(t.dir, n)))
		.filter((n) => isDir(join(t.dir, n)) && isFile(join(t.dir, n, 'SKILL.md')))
		.sort();
}

// ---------- global (-g) link state ----------

type GState = 'link' | 'broken' | 'copy' | 'foreign' | 'missing';
interface GEntry {
	name: string;
	sname: string | null;
	state: GState;
	/** ~/.claude/skills/<name>: ok = our link. */
	mirror: 'ok' | 'absent' | 'foreign' | 'copy';
}

function gState(t: Target, name: string): GState | null {
	const p = join(t.dir, name);
	if (!present(p)) {
		const m = mirrorPath(t, name)!;
		return isSymlink(m) && readlinkSync(m) === mirrorWant(name) ? 'missing' : null;
	}
	if (isSymlink(p)) {
		const dest = readlinkSync(p);
		if (!ownAgentsLink(dest)) return 'foreign';
		return dest === storeLink(name) && isFile(join(p, 'SKILL.md')) ? 'link' : 'broken';
	}
	return isDir(p) ? 'copy' : 'foreign';
}

function mirrorState(t: Target, name: string): GEntry['mirror'] {
	const m = mirrorPath(t, name)!;
	if (!present(m)) return 'absent';
	if (isSymlink(m)) return readlinkSync(m) === mirrorWant(name) ? 'ok' : 'foreign';
	return 'copy';
}

function globalScan(store: Store, t: Target): GEntry[] {
	const names = new Set<string>();
	if (isDir(t.dir)) for (const n of readdirSync(t.dir)) if (!n.startsWith('.')) names.add(n);
	const mroot = join(t.mirrorRoot!, '.claude', 'skills');
	if (isDir(mroot)) for (const n of readdirSync(mroot)) if (!n.startsWith('.')) names.add(n);
	return [...names].sort().flatMap((name) => {
		const state = gState(t, name);
		if (!state) return [];
		return [{ name, sname: resolveInstalled(store, name), state, mirror: mirrorState(t, name) }];
	});
}

/** Link `sname` (agents + mirror) and drop the rename leftovers in `olds`. */
function linkGlobal(t: Target, sname: string, olds: string[], dirs: boolean): void {
	placeLinks([
		[join(t.dir, sname), storeLink(sname)],
		[mirrorPath(t, sname)!, mirrorWant(sname)]
	]);
	for (const o of olds) {
		dropOwned(join(t.dir, o), ownAgentsLink, dirs);
		dropOwned(mirrorPath(t, o), ownMirror(o), dirs);
	}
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
	replaces: string[] = []
): void {
	mkdirSync(t.dir, { recursive: true });
	const stage = sibling(join(t.dir, sname), 'stage');
	removePath(stage);
	const backups = new Map<string, string>();
	const oldLinks = new Map<string, string>();
	try {
		copyTree(store[sname]!.path, stage);
		normalizeDmi(join(stage, 'SKILL.md'), dmi);
		for (const n of new Set([sname, ...replaces])) {
			const d = join(t.dir, n);
			if (present(d)) {
				const bak = sibling(d, 'bak');
				removePath(bak);
				renameSync(d, bak);
				backups.set(n, bak);
			}
		}
		renameSync(stage, join(t.dir, sname));
		for (const n of replaces) {
			const ol = n !== sname ? mirrorPath(t, n) : null;
			if (ol && isSymlink(ol) && readlinkSync(ol) === mirrorWant(n)) {
				oldLinks.set(n, readlinkSync(ol));
				unlinkSync(ol);
			}
		}
		const link = mirrorPath(t, sname);
		if (link) placeLink(link, mirrorWant(sname));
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

/** Previous names of `sname` present at the target (agents dir, or own -g mirror link). */
function presentOlds(store: Store, t: Target, sname: string): string[] {
	return store[sname]!.previousNames.filter(
		(n) => present(join(t.dir, n)) || (!!t.global && mirrorState(t, n) === 'ok')
	);
}

function installBlockers(store: Store, t: Target, sname: string, olds: string[], force: boolean) {
	const src = store[sname]!.path;
	const dest = join(t.dir, sname);
	const errs: (string | null)[] = [];
	if (t.global) {
		if (!isDir(storeLink(sname)))
			errs.push(`${storeLink(sname)} missing; the Home Manager store link is not switched in yet`);
		errs.push(linkBlocker(dest, ownAgentsLink, src, force));
		for (const o of olds) {
			errs.push(linkBlocker(join(t.dir, o), ownAgentsLink, src, force));
			const om = mirrorPath(t, o)!;
			if (mirrorState(t, o) === 'copy') errs.push(linkBlocker(om, ownMirror(o), src, force));
		}
	} else {
		if (isSymlink(dest)) errs.push(`${dest} is a foreign symlink; not touching it`);
		else if (present(dest) && !force) errs.push(`${dest} exists; use --force`);
		for (const o of olds) {
			const p = join(t.dir, o);
			if (isSymlink(p)) errs.push(`${p} is a foreign symlink; not touching it`);
			else if (!force) errs.push(`${sname} exists as ${o} in ${t.dir}; use --force`);
		}
	}
	errs.push(linkBlocker(mirrorPath(t, sname), ownMirror(sname), src, force));
	return errs.filter((e): e is string => !!e);
}

async function cmdInstall(names: string[], f: Flags): Promise<void> {
	const store = loadStore();
	const t = resolveTarget(f.output, true, f.global)!;
	if (f.interactive) {
		const choices = installCandidates(store, t).map((n) => ({ value: n, label: n }));
		if (!choices.length) return void console.log('nothing to install');
		const picked = await pick('Install skills', choices);
		if (!picked) return;
		if (!picked.length) return void console.log('nothing selected');
		names = picked;
	} else if (!names.length) exit('agent-skills: install needs at least one skill name');
	// Validate every name before writing anything.
	const snames = [...new Set(names.map((n) => lookupRequest(store, n)))];
	for (const n of names) refuseHm(f, n, lookupRequest(store, n));
	const todo: { sname: string; olds: string[] }[] = [];
	const errors: string[] = [];
	for (const sname of snames) {
		const olds = presentOlds(store, t, sname);
		const here = t.global ? gState(t, sname) : present(join(t.dir, sname)) ? 'copy' : null;
		if (f.missing && (olds.length || here)) {
			console.log(`skip ${sname} (already installed)`);
			continue;
		}
		if (t.global && here === 'link' && !olds.length && mirrorState(t, sname) === 'ok') {
			console.log(`skip ${sname} (already linked)`);
			continue;
		}
		errors.push(...installBlockers(store, t, sname, olds, f.force));
		todo.push({ sname, olds });
	}
	if (errors.length) exit(errors.map((e) => `agent-skills: ${e}`).join('\n'));
	for (const { sname, olds } of todo) {
		const dest = join(t.dir, sname);
		const verb = t.global ? 'link' : 'install';
		if (f.dryRun) {
			console.log(`Dry run: would ${verb} ${sname} -> ${dest}`);
			continue;
		}
		if (t.global) linkGlobal(t, sname, olds, true);
		else {
			const dmi =
				f.dmi === 'set'
					? true
					: f.dmi === 'clear'
						? false
						: readDmi(join(store[sname]!.path, 'SKILL.md'));
			publish(store, t, sname, dmi, olds);
		}
		for (const o of olds) console.log(`renamed ${o} -> ${sname}`);
		console.log(`${t.global ? 'linked' : 'installed'} ${sname} -> ${dest}`);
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

/** Our global entries matching `names` (all non-HM if none, incl. names gone from the store). */
function selectGlobal(store: Store, t: Target, names: string[], f: Flags): GEntry[] {
	const all = globalScan(store, t).filter(
		(e) => e.state !== 'foreign' && !(e.sname && globalSkills.has(e.sname))
	);
	if (!names.length) return all;
	return names.flatMap((name) => {
		const sname = resolveInstalled(store, name);
		refuseHm(f, name, sname ?? name);
		const hits = all.filter((e) => (sname ? e.sname === sname : e.name === name));
		if (!hits.length)
			exit(
				sname
					? `agent-skills: ${sname} is not installed in ${t.dir}`
					: `agent-skills: unknown skill '${name}' (see \`agent-skills list\`)`
			);
		return hits;
	});
}

/** What `diff -g` reports for an entry: broken / missing links and a non-link mirror. */
function globalIssues(t: Target, e: GEntry): string[] {
	const p = join(t.dir, e.name);
	const m = mirrorPath(t, e.name)!;
	const out: string[] = [];
	const gone = e.sname ? (e.name !== e.sname ? ` (renamed to ${e.sname})` : '') : ' (not in store)';
	if (e.state === 'missing') out.push(`missing link: ${p} (mirror ${m} still points at it)${gone}`);
	if (e.state === 'broken') out.push(`broken link: ${p} -> ${readlinkSync(p)}${gone}`);
	if (e.state === 'copy') return out;
	if (e.mirror === 'absent') out.push(`missing link: ${m}`);
	if (e.mirror === 'copy') out.push(`mirror is a real dir, not a link: ${m}`);
	if (e.mirror === 'foreign') out.push(`mirror is a foreign symlink: ${m} -> ${readlinkSync(m)}`);
	return out;
}

const PAST: Record<string, string> = {
	relink: 'relinked',
	rename: 'renamed',
	convert: 'converted'
};

function updateGlobal(names: string[], f: Flags): void {
	const store = loadStore();
	const t = resolveTarget(undefined, true, true)!;
	let fixed = 0;
	let skipped = 0;
	let failed = false;
	for (const e of selectGlobal(store, t, names, f)) {
		const sname = e.sname;
		if (e.state === 'copy') {
			console.log(
				`skip ${e.name}: copy (legacy); \`install -g ${sname ?? e.name}\` converts it to a link`
			);
			skipped++;
			continue;
		}
		if (!sname) {
			console.log(`skip ${e.name}: not in the store; \`remove -g --force ${e.name}\` deletes it`);
			skipped++;
			continue;
		}
		const fixes: [string, string][] = [];
		if (e.state === 'broken' || e.state === 'missing')
			fixes.push(e.name !== sname ? ['rename', `${e.name} -> ${sname}`] : ['relink', sname]);
		const m = mirrorPath(t, sname)!;
		const ms = mirrorState(t, sname);
		if (ms === 'absent') fixes.push(['relink', m]);
		else if (ms !== 'ok') fixes.push(['convert', `${m} to a link`]);
		if (!fixes.length) continue;
		const src = store[sname]!.path;
		const blockers = [
			isDir(storeLink(sname)) ? null : `${storeLink(sname)} missing`,
			e.name !== sname ? linkBlocker(join(t.dir, sname), ownAgentsLink, src, f.force) : null,
			linkBlocker(m, ownMirror(sname), src, f.force)
		].filter(Boolean);
		if (blockers.length) {
			console.error(`agent-skills: cannot fix ${e.name}: ${blockers.join('; ')}`);
			failed = true;
			continue;
		}
		fixed++;
		if (f.dryRun) {
			for (const [verb, what] of fixes) console.log(`Dry run: would ${verb} ${what}`);
			continue;
		}
		linkGlobal(t, sname, e.name !== sname ? [e.name] : [], false);
		for (const [verb, what] of fixes) console.log(`${PAST[verb]} ${what}`);
	}
	if (!fixed && !skipped && !failed) console.log('nothing to update: links follow the store');
	if (failed) process.exit(1);
}

async function cmdUpdate(names: string[], f: Flags): Promise<void> {
	if (f.global) {
		if (f.interactive)
			exit(
				'agent-skills: --interactive does not apply to update --global (links follow the store)'
			);
		return updateGlobal(names, f);
	}
	const store = loadStore();
	const t = resolveTarget(f.output, true, f.global)!;
	let pairs: [string, string][];
	if (f.interactive) {
		const cands = changedPairs(store, t);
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
			const cands = installedNames(t).filter((n) => resolveInstalled(store, n) === sname);
			if (!cands.length) exit(`agent-skills: ${sname} is not installed in ${t.dir}`);
			return cands.map((c) => [c, sname] as [string, string]);
		});
	} else {
		pairs = installedNames(t).flatMap((n) => {
			const s = resolveInstalled(store, n);
			return s ? [[n, s] as [string, string]] : [];
		});
	}
	pairs = [...new Map(pairs.map((p) => [p[0], p])).values()];
	if (!pairs.length) return void console.log('nothing to update');
	const errors = pairs
		.map(([, sname]) => linkBlocker(mirrorPath(t, sname), ownMirror(sname), '', true))
		.filter((e): e is string => !!e);
	if (errors.length) exit(errors.map((e) => `agent-skills: ${e}`).join('\n'));
	for (const [old, sname] of pairs) {
		const dmi =
			f.dmi === 'set' ? true : f.dmi === 'clear' ? false : readDmi(join(t.dir, old, 'SKILL.md'));
		const msg = old !== sname ? `renamed ${old} -> ${sname}` : `updated ${sname}`;
		if (f.dryRun) {
			console.log(`Dry run: would ${old !== sname ? msg : `update ${sname}`}`);
			continue;
		}
		publish(store, t, sname, dmi, old !== sname ? [old] : []);
		console.log(msg);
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
	let any = false;
	if (t.global) {
		for (const e of selectGlobal(store, t, name ? [name] : [], f))
			for (const issue of globalIssues(t, e)) {
				console.log(issue);
				any = true;
			}
		process.exit(any ? 1 : 0);
	}
	let names: string[];
	if (name) {
		const sname = lookupRequest(store, name);
		names = installedNames(t).filter((n) => resolveInstalled(store, n) === sname);
		if (!names.length) exit(`agent-skills: ${sname} is not installed in ${t.dir}`);
	} else names = installedNames(t).filter((n) => resolveInstalled(store, n));
	for (const n of names) any = diffOne(store, n, resolveInstalled(store, n)!, t) || any;
	process.exit(any ? 1 : 0);
}

function cmdRemove(names: string[], f: Flags): void {
	if (!names.length) exit('agent-skills: remove needs at least one skill name');
	const store = loadStore();
	const t = resolveTarget(f.output, true, f.global)!;
	// Validate every name before removing anything.
	const plans = names.map((name) => {
		const sname = resolveInstalled(store, name);
		if (!sname && !f.force)
			exit(`agent-skills: ${name} is not a store skill; use --force to remove it anyway`);
		refuseHm(f, name, sname ?? name);
		const cands = [...new Set([name, ...(sname ? [sname, ...store[sname]!.previousNames] : [])])];
		const paths: string[] = [];
		const skipped: string[] = [];
		for (const n of cands) {
			const p = join(t.dir, n);
			const own = (d: string) => (t.global ? ownAgentsLink(d) : false);
			if (isSymlink(p)) (own(readlinkSync(p)) ? paths : skipped).push(p);
			else if (present(p)) paths.push(p);
			const m = mirrorPath(t, n);
			if (!m || !present(m)) continue;
			if (isSymlink(m)) (readlinkSync(m) === mirrorWant(n) ? paths : skipped).push(m);
			else if (t.global && !globalSkills.has(n)) paths.push(m);
		}
		if (!paths.length && !skipped.length)
			exit(`agent-skills: ${name} is not installed in ${t.dir}`);
		return { name, paths, skipped };
	});
	for (const { name, paths, skipped } of plans) {
		for (const p of skipped) console.log(`skip ${p} (foreign symlink; not touching it)`);
		for (const p of paths) {
			if (f.dryRun) console.log(`Dry run: would remove ${p}`);
			else removePath(p);
		}
		if (!f.dryRun && paths.length) console.log(`removed ${name}`);
	}
}

const GLABEL: Record<GState, string> = {
	link: 'link',
	broken: 'broken',
	copy: 'copy (legacy)',
	foreign: 'foreign symlink (not managed)',
	missing: 'missing (only the ~/.claude/skills link is left)'
};

function cmdList(f: Flags): void {
	const store = loadStore();
	const t = resolveTarget(f.output, false, f.global);
	const inst = new Map<string, string | null>();
	const gEntries = t?.global ? globalScan(store, t) : [];
	if (t?.global) for (const e of gEntries) inst.set(e.name, e.sname);
	else if (t) for (const n of installedNames(t)) inst.set(n, resolveInstalled(store, n));
	console.log('store:');
	for (const name of Object.keys(store).sort()) {
		const ent = store[name]!;
		const flag =
			(globalSkills.has(name) ? ' [global]' : '') +
			([...inst.values()].includes(name) ? ' [installed]' : '');
		const prev = ent.previousNames.length ? ` (previously: ${ent.previousNames.join(', ')})` : '';
		console.log(`  ${name}${flag}${prev}`);
	}
	if (!t) return;
	console.log(`installed in ${t.dir}:`);
	if (t.global) {
		for (const e of gEntries) {
			if (e.state === 'foreign' && !e.sname) continue;
			const note =
				e.sname === e.name ? '' : e.sname ? ` (store name: ${e.sname})` : ' (not in store)';
			const mirror =
				e.mirror === 'ok' || (e.state === 'copy' && e.mirror === 'absent')
					? ''
					: ` (claude mirror: ${{ absent: 'missing', copy: 'real dir', foreign: 'foreign symlink' }[e.mirror]})`;
			console.log(`  ${e.name} ${GLABEL[e.state]}${note}${mirror}`);
		}
		const legacy = legacyGlobalNames(store, t);
		if (legacy.length) {
			console.log(
				`legacy copies in ${join(t.mirrorRoot!, '.claude', 'skills')} (remove -g deletes):`
			);
			for (const n of legacy) console.log(`  ${n}`);
		}
		return;
	}
	for (const [n, s] of inst) {
		const dmi = readDmi(join(t.dir, n, 'SKILL.md')) ? ' dmi' : '';
		const note = s === n ? '' : s ? ` (store name: ${s})` : ' (not in store)';
		console.log(`  ${n}${dmi}${note}`);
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
    install|i <name...>   copy skills from the store (-g: link them)
    remove|rm <name...>   delete installed skills (and .claude mirror); store skills only
    update|u|up [name...] re-copy installed skills from the store (all if none named);
                          -g: no-op (links follow the store); re-links broken or missing
                          links and converts a ~/.claude/skills/<name> real dir to a link
                          (identical: silently; differing: --force)
    diff [name]           diff installed vs store (exit 1 on any difference);
                          -g: exit 1 on broken or missing links (incl. gone from the store)
                          and on a mirror that is a real dir or foreign symlink
    list|ls               show store inventory and installed skills (-g: link / copy (legacy) / broken)

  Options
    -o, --output <dir>  target skills dir (copy only, no .claude mirror)
    -g, --global        install for every agent: symlink ~/.agents/skills/<name> to the
                        store, plus a ~/.claude/skills/<name> mirror link (not with -o, --dmi, --no-dmi)
    -i, --interactive   pick skills in a multiselect (install, update; needs a TTY;
                        no names, --force or --missing)
    --dmi               set disable-model-invocation on every skill touched
    --no-dmi            clear disable-model-invocation on every skill touched
                        (install default: the store's setting; update default: keep each skill's)
    --force             install / update -g: replace a differing real dir with a link or copy
                        (backed up until done); remove: also delete names not in the store.
                        Never replaces foreign symlinks.
    --missing           skip skills already installed, incl. previous names (install)
    -n, --dry-run       install/update/remove: print what would change, touch nothing

  Target: -g -> ~/.agents/skills (links) + ~/.claude/skills mirror; git repo or worktree root ->
  .agents/skills (copies, + .claude/skills/<name> symlink); under ~/.orca/bots/<bot>/ ->
  <bot>/skills; otherwise -o or -g is required.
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
	if (f.global && f.dmi !== 'preserve')
		exit(
			'agent-skills: --dmi/--no-dmi need a copy; -g links follow the store frontmatter (use a project install)'
		);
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
