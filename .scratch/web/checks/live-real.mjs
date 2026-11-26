// Checks live reload against a real server and a real web build, as the
// operator runs them: changes made from outside the page, through the HTTP API
// and through an MCP tools/call, must show on the open page with no reload
// within 200 ms, at the top level, on a ticket's own level, and on that level
// with its largest column scrolled 20 pages (the page re-reads each loaded
// page after a change, so this is its slowest re-read). Each time is from
// just before the change's request to the paint after the new name shows,
// both by the wall clock. It exits 1 when a line is not a PASS.
// Usage: node live-real.mjs chromium|zen <origin> <ticket id with 20 pages of sub-tickets in one column>
// The bench's one-level file has such a ticket. It renames tickets, then names
// them back, so run it against a copy of a board, never the operator's, and
// run one browser at a time. Profiles go in $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause, scrollColumnTo } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin, parent] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-live-real');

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

// Renames a ticket through the HTTP API, as another page would.
async function renameByApi(id, name) {
	await call('PUT', `/api/tickets/${id}/name`, { name });
}

// Renames a ticket through MCP, as an agent would.
async function renameByMcp(id, name) {
	const version = '2026-07-28';
	const answer = await fetch(`${origin}/mcp`, {
		method: 'POST',
		headers: {
			'content-type': 'application/json',
			accept: 'application/json, text/event-stream',
			'mcp-protocol-version': version,
			'mcp-method': 'tools/call',
			'mcp-name': 'rename_ticket'
		},
		body: JSON.stringify({
			jsonrpc: '2.0',
			id: 1,
			method: 'tools/call',
			params: {
				name: 'rename_ticket',
				arguments: { id, name },
				_meta: {
					'io.modelcontextprotocol/protocolVersion': version,
					'io.modelcontextprotocol/clientCapabilities': {}
				}
			}
		})
	});
	const text = await answer.text();
	if (!answer.ok || text.includes('"isError":true') || text.includes('"error"')) {
		throw new Error(`MCP rename_ticket: ${answer.status} ${text.slice(0, 200)}`);
	}
}

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};
// The steps that put back each name the check changed, run at its end.
const undo = [];

// How long a change may take to show on the page.
const showMillisecondsMax = 200;
// How long a check waits for a change before it says it never showed.
const waitMilliseconds = 3000;
// The pages of the column the deep case scrolls: the level's first page,
// then 19 more.
const scrolledPageCount = 20;

// The two ways a change comes from outside the page.
const viaApi = { label: 'API', rename: renameByApi };
const viaMcp = { label: 'MCP', rename: renameByMcp };

// Starts watching the page for a card named `name`, before the
// change that shows it, so the time it shows is not missed between two looks.
// `window.shownAt` resolves to the wall-clock time it was painted, or to null
// if it does not show within `waitMilliseconds`.
async function watchFor(name) {
	await page.evaluate(`(() => {
		const shown = () => [...document.querySelectorAll('h3 button')].some((each) => each.textContent === ${JSON.stringify(name)});
		if (shown()) throw new Error(${JSON.stringify(`${name} is on the page before the change`)});
		window.shownAt = new Promise((resolve) => {
			const observer = new MutationObserver(() => {
				if (!shown()) return;
				observer.disconnect();
				// After the next paint, which is when the operator sees it.
				requestAnimationFrame(() => setTimeout(() => resolve(Date.now())));
			});
			observer.observe(document.body, { subtree: true, childList: true, characterData: true });
			setTimeout(() => {
				observer.disconnect();
				resolve(null);
			}, ${waitMilliseconds});
		});
	})()`);
}

// Renames `ticket` to `name` through `via`, and checks that the page shows it
// within the limit. The time runs from before the request is sent, so it
// includes the request: an upper bound. The name is put back at the end.
async function renameShows(where, via, ticket, name) {
	undo.push(() => renameByApi(ticket.id, ticket.name));
	await watchFor(name);
	const sentAt = Date.now();
	await via.rename(ticket.id, name);
	const shownAt = await page.evaluate('window.shownAt');
	const showMilliseconds = shownAt === null ? null : shownAt - sentAt;
	check(
		`${where}, a rename through ${via.label} shows within ${showMillisecondsMax} ms`,
		showMilliseconds !== null && showMilliseconds <= showMillisecondsMax,
		showMilliseconds === null ? `not in ${waitMilliseconds} ms` : `${showMilliseconds} ms`
	);
}

// The count of cards the page shows in the column `column`, run in the page.
const shownCount = (column) => `document.querySelectorAll('[data-column="${column}"] article').length`;

// Waits until the page shows the same count of cards in `column` twice in a
// row, so no page load is under way when a timed change starts.
async function settled(column) {
	let before = -1;
	let count = await page.evaluate(shownCount(column));
	while (count !== before) {
		await pause(300);
		before = count;
		count = await page.evaluate(shownCount(column));
	}
}

// Reads the first `pageCount` pages of `column` of `parent`'s level, as the
// page loads them; gives their cards.
async function columnCards(parent, column, pageCount) {
	const level = await call('GET', `/api/levels/${parent}`);
	const cards = [...level.columns[column].cards];
	let cursor = level.columns[column].next;
	for (let pages = 1; pages < pageCount && cursor !== null; pages += 1) {
		const next = await call('GET', `/api/levels/${parent}/columns/${column}?after=${encodeURIComponent(cursor)}`);
		cards.push(...next.cards);
		cursor = next.next;
	}
	return cards;
}

try {
	await openBrowser(browserName, scratch);
	const level = await call('GET', `/api/levels/${parent}`);
	const [column] = Object.entries(level.columns).sort(([, left], [, right]) => right.count - left.count)[0];
	const cards = await columnCards(parent, column, scrolledPageCount);
	if (cards.length < level.columns[column].cards.length + 2) {
		throw new Error(`${parent} has no column of ${scrolledPageCount} pages`);
	}
	const top = await call('GET', '/api/levels/top');
	const topCard = Object.values(top.columns).flatMap((each) => each.cards)[0];
	if (topCard === undefined) throw new Error('the top level has no ticket');

	// A ticket's own level.
	await page.navigate(`${origin}/#${parent}`);
	await pause(1500);
	const [first, second] = cards;
	await renameShows(`on ${parent}'s level`, viaApi, first, `Live ${browserName} api`);
	await renameShows(`on ${parent}'s level`, viaMcp, second, `Live ${browserName} mcp`);

	// The same level, with its largest column scrolled 20 pages.
	const shown = await scrollColumnTo(column, cards.length);
	if (shown < cards.length) throw new Error(`scrolled to ${shown} of ${cards.length} cards`);
	await settled(column);
	const deep = `on ${parent}'s level scrolled to ${shown} cards`;
	await renameShows(deep, viaApi, cards.at(-2), `Deep ${browserName} api`);
	await renameShows(deep, viaMcp, cards.at(-1), `Deep ${browserName} mcp`);
	const kept = await page.evaluate(shownCount(column));
	check(`${deep}, the scrolled pages are kept`, kept >= shown, `${kept} cards`);

	// The top level.
	await page.navigate('about:blank');
	await page.navigate(`${origin}/`);
	await pause(1500);
	await renameShows('at the top level', viaApi, topCard, `Top ${browserName} api`);
	await renameShows('at the top level', viaMcp, topCard, `Top ${browserName} mcp`);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	// The last change first, so a ticket renamed twice ends with its first name.
	for (const step of undo.reverse()) {
		await step().catch((error) => report.push(`ERROR putting a name back: ${error.message}`));
	}
	console.log(`[${browserName}]\n` + report.join('\n'));
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	page.close?.();
	process.exit();
}
