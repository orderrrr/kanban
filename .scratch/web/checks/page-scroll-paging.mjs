// Checks that a column loads its next page only when the operator scrolls
// near its end, at each layout width:
// - at 1440 px the lists scroll: a ticket's view opens with one page in each
//   column, and scrolling a list loads its next page;
// - at 750 px (the page scrolls as a whole) and 390 px (a phone) the view
//   opens with one page in each column, and scrolling the window to the end
//   loads the next pages.
// Usage: node page-scroll-paging.mjs chromium|zen
// It starts its own server on port $CHECK_PORT (4201 by default) on a new
// board in $CHECK_SCRATCH. It never touches the operator's board.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { openBrowser, page, pause, scrollColumnTo } from './browser.mjs';

const [browserName] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-page-scroll-paging');
mkdirSync(scratch, { recursive: true });
const kanban = process.env.CHECK_KANBAN ?? fileURLToPath(new URL('../../..', import.meta.url));
const port = process.env.CHECK_PORT ?? '4201';
const origin = `http://127.0.0.1:${port}`;
// Three pages of 50 in Backlog and in In progress.
const cardCount = 150;
const pageSize = 50;

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

async function call(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	if (!answer.ok) throw new Error(`${method} ${path}: ${answer.status}`);
	const text = await answer.text();
	return text ? JSON.parse(text) : null;
}

const database = join(scratch, `${browserName}-paging.db`);
for (const suffix of ['', '-wal', '-shm']) rmSync(database + suffix, { force: true });
const server = spawn(
	`${kanban}/server/zig-out/bin/server`,
	['--db', database, '--web', `${kanban}/web/build`, '--port', port],
	{ stdio: ['ignore', 'ignore', 'pipe'] }
);
await new Promise((resolve, reject) => {
	let text = '';
	server.stderr.on('data', (chunk) => {
		text += chunk;
		if (text.includes('listening on')) resolve();
	});
	server.once('exit', (code) => reject(new Error(`server exited ${code}: ${text}`)));
});

const loaded = (column) => page.evaluate(`document.querySelectorAll('[data-column="${column}"] article').length`);

async function openAt(path, width) {
	await page.setViewport(width, 900);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/${path}`);
	// Time for any page the watch would ask for at once to arrive.
	await pause(1500);
}

// Scrolls the window to its end until `column` holds `target` cards or stops
// growing, and gives how many it holds.
async function scrollWindowTo(column, target) {
	let shown = 0;
	let stillLooks = 0;
	while (stillLooks < 10) {
		await page.evaluate('window.scrollTo(0, document.documentElement.scrollHeight)');
		await pause(150);
		const count = await loaded(column);
		if (count >= target) return count;
		stillLooks = count === shown ? stillLooks + 1 : 0;
		shown = count;
	}
	return shown;
}

try {
	const probe = await call('POST', '/api/tickets', { name: 'Paging probe', schedule: null, parent: null });
	for (const column of ['backlog', 'in_progress']) {
		for (let index = 0; index < cardCount; index++) {
			const ticket = await call('POST', '/api/tickets', {
				name: `${column} ${index + 1}`,
				schedule: null,
				parent: probe.id
			});
			if (column !== 'backlog') await call('PUT', `/api/tickets/${ticket.id}/place`, { column, index });
		}
	}
	await openBrowser(browserName, join(scratch, `profile-${browserName}`));

	await openAt(`#${probe.id}`, 1440);
	const wideOpen = [await loaded('backlog'), await loaded('in_progress')];
	check('1440: opens with one page in each column', wideOpen.every((count) => count === pageSize), wideOpen.join(', '));
	const wideScrolled = await scrollColumnTo('in_progress', cardCount);
	check('1440: scrolling the list loads every page', wideScrolled === cardCount, String(wideScrolled));

	for (const width of [750, 390]) {
		await openAt(`#${probe.id}`, width);
		const columns = width === 390 ? ['in_progress'] : ['backlog', 'in_progress'];
		const opened = [];
		for (const column of columns) opened.push(await loaded(column));
		check(`${width}: opens with one page in each column shown`, opened.every((count) => count === pageSize), opened.join(', '));
		const scrolled = await scrollWindowTo('in_progress', cardCount);
		check(`${width}: scrolling the window loads every page`, scrolled === cardCount, String(scrolled));
	}
} finally {
	page.close();
	server.kill();
}

console.log(report.join('\n'));
const failed = report.filter((line) => line.startsWith('FAIL')).length;
console.log(`${report.length - failed} of ${report.length} pass`);
process.exitCode = failed === 0 ? 0 : 1;
