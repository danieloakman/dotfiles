export function exit(message?: string, code = 1): never {
	if (message) console.error(message);
	process.exit(code);
}

/** Shared meow flag so `-h` / `--help` work the same on every script. */
export const helpFlag = {
	help: {
		type: 'boolean' as const,
		shortFlag: 'h' as const,
		default: false
	}
};

/** Shared meow flag: `--dry-run` / `-n` previews a side effect without performing it. */
export const dryFlag = {
	dryRun: {
		type: 'boolean' as const,
		shortFlag: 'n' as const,
		default: false
	}
};

/**
 * Dispatcher meow calls must tolerate subcommand flags, so reject only unknown flags
 * placed before the subcommand (e.g. `tool --bogus list`).
 */
export function rejectLeadingUnknownFlags(
	argv: string[],
	known: string[] = ['-h', '--help']
): void {
	for (const a of argv) {
		if (!a.startsWith('-')) return;
		if (a === '--') return;
		if (!known.includes(a.split('=')[0]!)) exit(`Unknown flag\n${a.split('=')[0]}`, 2);
	}
}
