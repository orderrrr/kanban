// Checks the search on the real server and a real build: on a phone it fills
// the screen with its Close button and no line about keys; on a desktop it
// sits near the top, 640px wide, with no Close button. It saves a screenshot
// of each.
// Usage: node search.mjs chromium|zen <server binary> <build> <shots dir>
// It starts its own server on port 4197, on a new board in $CHECK_SCRATCH,
// never the operator's, and stops only that server. It exits with 1 when a
// check fails.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, binary, build, shots] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-search');
const port = '4197';
const origin = `http://localhost:${port}`;

const report = [];
const check = (what, passed) => report.push(`${passed ? 'PASS' : 'FAIL'} ${what}`);

// An evaluate during a navigation throws; it counts as not yet true.
async function within(test) {
	const started = Date.now();
	while (Date.now() - started < 5000) {
		if (await page.evaluate(test).catch(() => false)) return true;
		await pause(50);
	}
	return false;
}

// This finds the search's Close button, in page JS.
const closeButton = `document.querySelector('#search-dialog button[aria-label="Close the search"]')`;

// What the page shows of the open search, measured in the page.
const measure = `(() => {
	const dialog = document.getElementById('search-dialog');
	const shown = (element) => element !== null && element.getClientRects().length > 0;
	const box = dialog.getBoundingClientRect();
	const close = ${closeButton};
	return JSON.stringify({
		x: box.x, y: box.y, width: box.width, height: box.height,
		viewport: { width: innerWidth, height: innerHeight },
		close: shown(close ?? null),
		keys: shown(dialog.querySelector('.keys')),
		focus: document.activeElement?.id ?? ''
	});
})()`;

mkdirSync(scratch, { recursive: true });
mkdirSync(shots, { recursive: true });
const database = join(scratch, `${browserName}-search.db`);
for (const suffix of ['', '-wal', '-shm']) rmSync(database + suffix, { force: true });
const server = spawn(binary, ['--db', database, '--port', port, '--web', build], {
	stdio: ['ignore', 'ignore', 'pipe']
});
try {
	await new Promise((resolve, reject) => {
		let text = '';
		const slow = setTimeout(() => reject(new Error('the server did not start in 10 s')), 10000);
		server.stderr.on('data', (chunk) => {
			text += chunk;
			if (!text.includes('listening on')) return;
			clearTimeout(slow);
			resolve();
		});
		server.once('exit', (code) => reject(new Error(`the server exited ${code}: ${text}`)));
	});
	await openBrowser(browserName, scratch);

	for (const [size, width, height] of [
		['phone', 390, 844],
		['desktop', 1440, 900]
	]) {
		await page.setViewport(width, height);
		await page.navigate('about:blank');
		await page.navigate(`${origin}/`);
		await within(`!!document.querySelector('header button[aria-controls="search-dialog"]')`);
		await page.evaluate(`document.querySelector('header button[aria-controls="search-dialog"]').click()`);
		const opened = await within(`!!document.getElementById('search-dialog')?.open`);
		check(`${size}: the Search button opens the search`, opened);
		if (!opened) continue;
		await pause(300);
		const seen = JSON.parse(await page.evaluate(measure));
		check(`${size}: focus is in the box (${seen.focus})`, seen.focus === 'search-box');
		if (width < 700) {
			check(
				`phone: the search fills the screen (${seen.width}x${seen.height} at ${seen.x},${seen.y})`,
				seen.x === 0 && seen.y === 0 && Math.abs(seen.width - seen.viewport.width) < 1 &&
					Math.abs(seen.height - seen.viewport.height) < 1
			);
			check('phone: it has its Close button', seen.close);
			check('phone: it has no line about keys', !seen.keys);
		} else {
			check(`desktop: it is 640px wide (${seen.width})`, Math.abs(seen.width - 640) < 1);
			check('desktop: it has no Close button', !seen.close);
			check('desktop: it has the line about keys', seen.keys);
		}
		await page.screenshot(join(shots, `${browserName}-search-${size}.png`));
		if (width < 700) {
			await page.evaluate(`${closeButton}.click()`);
			check('phone: Close closes it', await within(`!document.getElementById('search-dialog')`));
		}
	}
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	page.close?.();
	server.kill();
	process.exit();
}
