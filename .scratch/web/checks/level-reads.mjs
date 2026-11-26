// Checks level reads with a real browser on a big board of its own: a fresh
// server on port 4198 with a new file, filled through the API with 5,000
// top-level tickets in Backlog and a ticket with 120 comments over it and its
// sub-ticket. It checks:
// - the top level opens with 50 cards in Backlog and the count 5,000;
// - a change from another client keeps a column scrolled to its third page;
// - scrolling loads Backlog page by page to its end, each card once, in order;
// - a card dragged between two loaded cards lands there, and stays after a reload;
// - on a phone, a card dropped on a stage tab goes to the true bottom;
// - the comments sidebar loads all 120 comments when scrolled up;
// - GET /api/board and GET /api/comments are gone: 400, as any unknown route.
// Usage: node level-reads.mjs chromium|zen
// Profiles and the server's file go in $CHECK_SCRATCH. It never touches the
// operator's board.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-level-reads');
mkdirSync(scratch, { recursive: true });
const kanban = fileURLToPath(new URL('../../..', import.meta.url));
const origin = 'http://127.0.0.1:4198';
const wide = 5000;
const commentCount = 120;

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

// The IDs of a column of a level, read page by page to its end.
async function columnIds(parent, column) {
	const level = await call('GET', `/api/levels/${parent ?? 'top'}`);
	const ids = level.columns[column].cards.map((card) => card.id);
	let after = level.columns[column].next;
	while (after !== null) {
		const next = await call('GET', `/api/levels/${parent ?? 'top'}/columns/${column}?after=${encodeURIComponent(after)}`);
		ids.push(...next.cards.map((card) => card.id));
		after = next.next;
	}
	return ids;
}

const database = join(scratch, `${browserName}-level-reads.db`);
for (const suffix of ['', '-wal', '-shm']) rmSync(database + suffix, { force: true });
const server = spawn(
	`${kanban}/server/zig-out/bin/server`,
	['--db', database, '--web', `${kanban}/web/build`, '--port', '4198'],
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

// The page's own calls, run in the page.
const backlog = `document.querySelector('[data-column="backlog"] > ul')`;
const shownIn = (column) =>
	`[...document.querySelectorAll('[data-column="${column}"] article')].map((card) => card.getAttribute('aria-label').split(' ')[0])`;

// Scrolls Backlog's list to its end until it holds `target` cards or stops growing.
async function scrollBacklogTo(target) {
	let shown = 0;
	let still = 0;
	while (still < 20) {
		await page.evaluate(`(() => { const list = ${backlog}; list.scrollTop = list.scrollHeight; })()`);
		await pause(100);
		const now = await page.evaluate(`${shownIn('backlog')}.length`);
		if (now >= target) return now;
		still = now === shown ? still + 1 : 0;
		shown = now;
	}
	return shown;
}

try {
	const filling = Date.now();
	for (let number = 1; number <= wide; number += 1) {
		await call('POST', '/api/tickets', { name: `Row ${number}`, schedule: null, parent: null });
	}
	const talked = (await call('POST', '/api/tickets', { name: 'Talked about', schedule: null, parent: null })).id;
	await call('PUT', `/api/tickets/${talked}/place`, { column: 'todo', index: 0 });
	const part = (await call('POST', '/api/tickets', { name: 'Part of it', schedule: null, parent: talked })).id;
	for (let index = 0; index < commentCount; index += 1) {
		await call('POST', `/api/tickets/${index % 2 === 0 ? talked : part}/comments`, { text: `Note ${index + 1}` });
	}
	report.push(`filled ${wide} tickets and ${commentCount} comments in ${Date.now() - filling} ms`);

	await openBrowser(browserName, join(scratch, `profile-${browserName}`));
	await page.setViewport(1440, 900);
	const opening = Date.now();
	await page.navigate(`${origin}/`);
	let first = 0;
	while (first === 0 && Date.now() - opening < 5000) {
		first = await page.evaluate(`${shownIn('backlog')}.length`);
		await pause(20);
	}
	const count = await page.evaluate(`document.querySelector('[data-column="backlog"] .count span')?.textContent`);
	check('the top level opens with 50 cards in Backlog', first === 50, `${first} in ${Date.now() - opening} ms`);
	check('Backlog says 5,000', count === String(wide), String(count));

	// A third page, then a change from another client.
	const third = await scrollBacklogTo(250);
	await call('PUT', '/api/tickets/TL-200/name', { name: 'Renamed elsewhere' });
	const changed = Date.now();
	let seen = false;
	while (!seen && Date.now() - changed < 3000) {
		seen = await page.evaluate(`[...document.querySelectorAll('h3 button')].some((b) => b.textContent === 'Renamed elsewhere')`);
		if (!seen) await pause(50);
	}
	const kept = await page.evaluate(`${shownIn('backlog')}.length`);
	check(
		'a change from another client shows, with the third page kept',
		seen && kept >= 250 && third >= 250,
		`${seen ? `${Date.now() - changed} ms` : 'not seen'}, ${kept} cards`
	);

	// To the end.
	const scrolling = Date.now();
	const all = await scrollBacklogTo(wide);
	const ids = await page.evaluate(shownIn('backlog'));
	const inOrder = ids.every((id, index) => id === `TL-${index + 1}`);
	check('scrolling loads Backlog to its end, each card once, in order', all === wide && inOrder && new Set(ids).size === wide, `${all} cards in ${Date.now() - scrolling} ms`);

	// A drag between two loaded cards: TL-10 dropped between TL-2 and TL-3.
	await page.navigate('about:blank');
	await page.navigate(`${origin}/`);
	await pause(800);
	const box = (id) =>
		page.evaluate(`(() => { const r = document.querySelector('article[aria-label^="${id} "]').getBoundingClientRect(); return [r.x + r.width / 2, r.y, r.bottom]; })()`);
	const [fromX, , fromBottom] = await box('TL-10');
	const [, , twoBottom] = await box('TL-2');
	const [, threeTop] = await box('TL-3');
	await page.pressMoveRelease(fromX, fromBottom - 6, fromX, (twoBottom + threeTop) / 2);
	page.failures.length = 0;
	await pause(1000);
	const head = (await columnIds(null, 'backlog')).slice(0, 4);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/`);
	await pause(800);
	const shownHead = (await page.evaluate(shownIn('backlog'))).slice(0, 4);
	check(
		'a card dragged between two loaded cards lands there, and stays after a reload',
		head.join() === 'TL-1,TL-2,TL-10,TL-3' && shownHead.join() === head.join(),
		`${head.join(' ')}; shown ${shownHead.join(' ')}`
	);

	// On a phone: the To do card dropped on the Backlog tab goes to the true bottom.
	await page.setViewport(390, 844);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/`);
	await pause(800);
	await page.evaluate(`document.getElementById('stage-tab-todo').click()`);
	await pause(400);
	const [cardX, , cardBottom] = await box(talked);
	const [tabX, tabY] = await page.evaluate(
		`(() => { const r = document.getElementById('stage-tab-backlog').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`
	);
	await page.pressMoveRelease(cardX, cardBottom - 6, tabX, tabY);
	page.failures.length = 0;
	await pause(1000);
	const bottom = (await columnIds(null, 'backlog')).at(-1);
	check('on a phone, a card dropped on a stage tab goes to the true bottom', bottom === talked, `last is ${bottom}`);
	await call('PUT', `/api/tickets/${talked}/place`, { column: 'todo', index: 0 });

	// The sidebar, scrolled up to the oldest comment.
	await page.setViewport(1440, 900);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/#${talked}`);
	await pause(800);
	await page.evaluate(`document.querySelector('button[aria-controls="comments-panel"]').click()`);
	await pause(600);
	let comments = 0;
	let still = 0;
	while (still < 20 && comments < commentCount) {
		await page.evaluate(`(() => { const list = document.querySelector('aside ol'); if (list) list.scrollTop = 0; })()`);
		await pause(100);
		const now = await page.evaluate(`document.querySelectorAll('aside ol > li').length`);
		still = now === comments ? still + 1 : 0;
		comments = now;
	}
	const oldest = await page.evaluate(`document.querySelector('aside ol > li')?.textContent ?? ''`);
	check('the sidebar loads all 120 comments when scrolled up', comments === commentCount && oldest.includes('Note 1'), `${comments} comments`);

	const gone = await Promise.all(['/api/board', '/api/comments'].map((path) => fetch(origin + path)));
	check(
		'GET /api/board and GET /api/comments answer 400, as any unknown route',
		gone.every((answer) => answer.status === 400),
		gone.map((answer) => answer.status).join(' ')
	);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	server.kill();
	process.exit();
}
