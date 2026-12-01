// Checks that the board pane does not scroll where the page does not:
// - at 2470, 1440 and 1000 px (the narrowest width where the details sit
//   beside the board), with a ticket open and on the view of all tickets,
//   the board pane is as high as its content, so it never scrolls up and
//   down, and each column fills the pane's height and scrolls its own list,
//   with lists long enough to scroll and cards with comments;
// - at 999, 750 and 390 px, with a ticket open, the page scrolls as a
//   whole, so the lists do not scroll on their own, and the board pane does
//   not scroll up and down either.
// Usage: node board-pane-fill.mjs chromium|zen
// It starts its own server on port $CHECK_PORT (4212 by default) on a new
// board in $CHECK_SCRATCH. It never touches the operator's board.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-board-pane-fill');
mkdirSync(scratch, { recursive: true });
const kanban = process.env.CHECK_KANBAN ?? fileURLToPath(new URL('../../..', import.meta.url));
const port = process.env.CHECK_PORT ?? '4212';
const origin = `http://127.0.0.1:${port}`;
const cardsPerLevel = 40;
// The first this many cards at each level go in Backlog; the rest are
// spread over all four columns.
const backlogCardCount = 25;
const columns = ['backlog', 'todo', 'in_progress', 'done'];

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

const database = join(scratch, `${browserName}-pane.db`);
for (const suffix of ['', '-wal', '-shm']) rmSync(database + suffix, { force: true });
const server = spawn(
	`${kanban}/server/zig-out/bin/server`,
	['--db', database, '--web', `${kanban}/web/build`, '--port', port],
	{
		stdio: ['ignore', 'ignore', 'pipe']
	}
);
await new Promise((resolve, reject) => {
	let text = '';
	const slow = setTimeout(() => reject(new Error('the server did not start in 10 s')), 10000);
	server.stderr.on('data', (chunk) => {
		text += chunk;
		if (!text.includes('listening on')) return;
		clearTimeout(slow);
		resolve();
	});
	server.once('exit', (code) => reject(new Error(`server exited ${code}: ${text}`)));
});

// Measures the board pane (the box the board lies in) and its columns in one go.
const measure = () =>
	page.evaluate(`(() => {
		const board = document.querySelector('.board');
		const area = board.closest('.board-area');
		const shown = [...document.querySelectorAll('[data-column]')];
		const root = document.documentElement;
		const pane = board.getBoundingClientRect();
		return {
			boardScrolls: board.scrollHeight > board.clientHeight + 1,
			boardHeights: board.scrollHeight + ' / ' + board.clientHeight,
			areaScrolls: area.scrollHeight > area.clientHeight + 1,
			// The pane's edges are those of its inside, so the bottom is measured
			// above a sideways scroll bar, which shows when the columns are wider
			// than the board.
			boardTop: pane.top + board.clientTop,
			boardBottom: pane.top + board.clientTop + board.clientHeight,
			columnBottoms: shown.map((column) => Math.round(column.getBoundingClientRect().bottom)),
			columnTops: shown.map((column) => Math.round(column.getBoundingClientRect().top)),
			pageScrolls: root.scrollHeight > innerHeight + 1,
			listsScroll: shown.some((column) => {
				const list = column.querySelector(':scope > ul');
				return list.scrollHeight > list.clientHeight + 1;
			})
		};
	})()`);

async function openAt(path, width, height) {
	await page.setViewport(width, height);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/${path}`);
	// The board can take a moment to come after the load, up to 10 s.
	let shown = false;
	for (let tries = 0; tries < 50 && !shown; tries++) {
		shown = await page.evaluate(`document.querySelector('.board') !== null`);
		if (!shown) await pause(200);
	}
	if (!shown) throw new Error(`the board did not show at ${width} px within 10 s`);
	// Time for the first page of each list to arrive and the layout to settle.
	await pause(1500);
}

try {
	const probe = await call('POST', '/api/tickets', {
		name: 'Pane probe',
		schedule: null,
		parent: null
	});
	const paragraph = 'A long description line that wraps across the details panel. '.repeat(3);
	await call('PUT', `/api/tickets/${probe.id}/description`, {
		description: Array.from({ length: 18 }, (_, index) => `${index + 1}. ${paragraph}`).join('\n\n')
	});
	// Most cards go in Backlog, so its list is longer than the pane even at
	// 2470 by 1300 and scrolls; every card has a comment, as a card with
	// comments holds text that is only for a screen reader.
	const addCard = async (name, parent, index) => {
		const ticket = await call('POST', '/api/tickets', { name, schedule: null, parent });
		await call('POST', `/api/tickets/${ticket.id}/comments`, { text: 'A comment.' });
		const column = index < backlogCardCount ? 'backlog' : columns[index % columns.length];
		if (column !== 'backlog')
			await call('PUT', `/api/tickets/${ticket.id}/place`, { column, index: 0 });
	};
	for (let index = 0; index < cardsPerLevel; index++)
		await addCard(`Sub-ticket ${index + 1}`, probe.id, index);
	// The same at the top level, for the view of all tickets.
	for (let index = 0; index < cardsPerLevel; index++)
		await addCard(`Top ${index + 1}`, null, index);
	await openBrowser(browserName, join(scratch, `profile-${browserName}`));

	for (const [width, height] of [
		[2470, 1300],
		[1440, 900],
		[1000, 900]
	]) {
		for (const [path, view] of [
			[`#${probe.id}`, 'ticket open'],
			['', 'all tickets']
		]) {
			await openAt(path, width, height);
			const seen = await measure();
			check(
				`${width}, ${view}: the board pane does not scroll`,
				!seen.boardScrolls && !seen.areaScrolls,
				seen.boardHeights
			);
			check(`${width}, ${view}: the page does not scroll`, !seen.pageScrolls);
			check(`${width}, ${view}: a list scrolls on its own`, seen.listsScroll);
			const filled = seen.columnBottoms.every((bottom) => Math.abs(bottom - seen.boardBottom) <= 1);
			const fromTop = seen.columnTops.every((top) => Math.abs(top - seen.boardTop) <= 1);
			check(
				`${width}, ${view}: the columns fill the pane`,
				filled && fromTop,
				`columns ${seen.columnTops.join(',')} to ${seen.columnBottoms.join(',')}, pane ${Math.round(seen.boardTop)} to ${Math.round(seen.boardBottom)}`
			);
		}
	}

	for (const width of [999, 750, 390]) {
		await openAt(`#${probe.id}`, width, 900);
		const seen = await measure();
		check(`${width}, ticket open: the lists do not scroll on their own`, !seen.listsScroll);
		check(
			`${width}, ticket open: the board pane does not scroll`,
			!seen.boardScrolls && !seen.areaScrolls,
			seen.boardHeights
		);
	}
} finally {
	server.kill();
	page.close?.();
}

console.log(report.join('\n'));
const failed = report.filter((line) => line.startsWith('FAIL')).length;
console.log(`${report.length - failed} of ${report.length} pass`);
process.exitCode = failed === 0 ? 0 : 1;
