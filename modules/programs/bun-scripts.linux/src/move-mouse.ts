#! bun
import { noop, raise, randInteger, sleep } from '@danoaky/js-utils';
import { moveMouse } from './utils/mouse';
import meow from 'meow';
import { dryFlag, helpFlag } from './utils/cli';

function toMs(str: string): number {
	if (/^\d+$/.test(str)) return parseInt(str);
	const n = str.match(/\d+/)?.[0] ?? raise(`Invalid arg "${str}"`);
	if (str.endsWith('ms')) return parseInt(n);
	if (str.endsWith('s')) return parseInt(n) * 1000;
	if (str.endsWith('m')) return parseInt(n) * 1000 * 60;
	if (str.endsWith('h')) return parseInt(n) * 1000 * 60 * 60;
	if (str.endsWith('d')) return parseInt(n) * 1000 * 60 * 60 * 24;
	raise(`Invalid arg "${str}"`);
}

function prettyTime(ms: number): string {
	if (ms < 1000) return `${ms}ms`;
	if (ms < 1000 * 60) return `${ms / 1000}s`;
	if (ms < 1000 * 60 * 60) return `${ms / 1000 / 60}m`;
	if (ms < 1000 * 60 * 60 * 24) return `${ms / 1000 / 60 / 60}h`;
	return `${ms / 1000 / 60 / 60 / 24}d`;
}

if (import.meta.main) {
	const {
		flags: { duration, interval, silent, help, dryRun },
		showHelp
	} = meow(
		`
    Usage:
      $ move-mouse [Options]

    Options:
      -h, --help        Show help
      -d, --duration    How long the mouse is moved for (500ms, 1s, 1m, etc). Default: 1d
      -i, --interval    How often the mouse is moved (500ms, 1s, 1m, etc). Default: 1m
      -s, --silent      Silent mode, no output.
      -n, --dry-run     Print the moves without moving the mouse.
    `,
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			flags: {
				...helpFlag,
				...dryFlag,
				duration: {
					type: 'string',
					shortFlag: 'd',
					default: '1d'
				},
				interval: {
					type: 'string',
					shortFlag: 'i',
					default: '1m'
				},
				silent: {
					type: 'boolean',
					shortFlag: 's',
					default: false
				}
			}
		}
	);
	if (help) showHelp(0);
	const d = toMs(duration);
	const i = toMs(interval);
	if (silent) console.log = noop;
	console.log(`Moving mouse for ${prettyTime(d)} with interval ${prettyTime(i)}.`);
	sleep(d).then(() => {
		console.log('Done');
		process.exit(0);
	});
	while (true) {
		const x = randInteger(-50, 50);
		const y = randInteger(-50, 50);
		console.log(`${dryRun ? 'Would move' : 'Moving'} mouse ${x}x, ${y}y`);
		if (!dryRun) await moveMouse(x, y);
		await sleep(i);
	}
}
