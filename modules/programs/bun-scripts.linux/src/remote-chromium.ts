import meow from 'meow';
import { chromium } from 'playwright-core';
import { dryFlag, helpFlag } from './utils/cli';

if (import.meta.main) {
	const { flags, showHelp } = meow(
		`
    Usage:
    $ remote-chromium [options]

    Options:
    -h, --help       Show help
    --headless       Run the browser in headless mode. Default: false
    --port           The port to run the remote debugging server on. Default: 9222
    -n, --dry-run    Print what would be launched; launch nothing
  `,
		{
			importMeta: import.meta,
			allowUnknownFlags: false,
			flags: {
				...helpFlag,
				...dryFlag,
				headless: {
					type: 'boolean',
					default: false
				},
				port: {
					type: 'number',
					default: 9222
				}
			}
		}
	);
	if (flags.help) showHelp(0);
	if (flags.dryRun) {
		console.log(
			`Dry run: would launch Chromium server on 127.0.0.1:${flags.port} (headless: ${flags.headless})`
		);
		process.exit(0);
	}

	const server = await chromium.launchServer({
		port: flags.port,
		headless: flags.headless,
		host: '127.0.0.1'
		// args: [
		// 	`--remote-debugging-port=${flags.port}`
		// 	// '--remote-debugging-address=127.0.0.1'
		// ]
	});
	const endpoint = server.wsEndpoint();
	console.log(`Chromium server started on ${endpoint}`);
	// const browser = await launchBrowser({
	// 	headless: flags.headless,
	// 	args: [
	// 		`--remote-debugging-port=${flags.port}`,
	// 		'--remote-debugging-address=127.0.0.1'
	// 	]
	// });
	// const context = await browser.newContext({ storageState: DEFAULT_AUTH_FILE });
	// const page = await context.newPage();
	// await page.goto('https://www.seek.com.au/');
	// console.log(
	// 	`Browser launched on remote debugging port ${flags.port}, you can connect to it with the following URL: http://localhost:${flags.port}`
	// );
}
