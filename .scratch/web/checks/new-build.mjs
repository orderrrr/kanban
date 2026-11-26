// Checks that an open tab picks up a new build of the page when the real
// server restarts with it: with no text in a field, the tab loads the new
// build by itself; with text in the comment box, it keeps the text and says a
// new version is ready.
// Usage: node new-build.mjs chromium|zen <server binary> <board copy> <build A> <build B>
// The two builds must differ (each `npm run build` gets its own version). It
// starts its own server on port 4191, on the given copy of a board, never
// the operator's. Profiles go in $CHECK_SCRATCH.
import { spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, binary, board, buildA, buildB] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-new-build');
const port = '4191';
const origin = `http://localhost:${port}`;
const versionOf = (build) => JSON.parse(readFileSync(join(build, '_app/version.json'), 'utf8')).version;

let server = null;
async function serve(build) {
	if (server !== null) {
		const stopped = new Promise((resolve) => server.once('exit', resolve));
		server.kill();
		await stopped;
	}
	server = spawn(binary, ['--db', board, '--port', port, '--web', build], { stdio: 'ignore' });
	for (let tries = 0; tries < 50; tries += 1) {
		const up = await fetch(`${origin}/api/levels/top`).then(
			(answer) => answer.ok,
			() => false
		);
		if (up) return;
		await pause(100);
	}
	throw new Error('the server did not start');
}

// Waits up to `ms` for `test` (page JS) to be true; gives the time taken.
async function within(ms, test) {
	const started = Date.now();
	while (Date.now() - started < ms) {
		const ok = await page.evaluate(test).catch(() => false);
		if (ok) return Date.now() - started;
		await pause(100);
	}
	return null;
}

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

try {
	const [versionA, versionB] = [versionOf(buildA), versionOf(buildB)];
	if (versionA === versionB) throw new Error('the two builds have the same version');
	const runs = (version) => `document.documentElement.innerHTML.includes(${JSON.stringify(version)})`;
	await openBrowser(browserName, scratch);

	// No text anywhere: the tab loads the new build by itself.
	await serve(buildA);
	await page.navigate(`${origin}/#TL-2`);
	await pause(1500);
	await page.evaluate('window.__oldTab = true');
	await serve(buildB);
	const loaded = await within(30_000, `window.__oldTab === undefined && ${runs(versionB)}`);
	check(
		'an open tab loads the new build after the server restarts with it',
		loaded !== null,
		loaded === null ? 'not in 30 s' : `${loaded} ms`
	);

	// Text in the comment box: the tab keeps it and says a new version is ready.
	await page.evaluate(`(async () => {
		document.querySelector('button[aria-controls="comments-panel"]').click();
		await new Promise((resolve) => setTimeout(resolve, 500));
		const box = document.querySelector('aside textarea');
		Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(box, 'Half written');
		box.dispatchEvent(new Event('input', { bubbles: true }));
		window.__oldTab = true;
	})()`);
	await serve(buildA);
	const said = await within(
		30_000,
		`[...document.querySelectorAll('[role=alert]')].some((alert) => alert.textContent.includes('A new version of the board is ready.'))`
	);
	const kept = await page.evaluate(
		`window.__oldTab === true && document.querySelector('aside textarea')?.value === 'Half written'`
	);
	check(
		'with text in the comment box, it keeps the text and says a new version is ready',
		said !== null && kept,
		said === null ? 'no message in 30 s' : `${said} ms`
	);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	server?.kill();
	process.exit();
}
