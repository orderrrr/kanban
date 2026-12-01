// Checks that a carried card scrolls what it is held over, with a real mouse:
// - at 1440 px, held at the To do list's bottom edge, the list scrolls, and
//   the card drops lower than the first screen of cards;
// - at 750 px, held at the board's right edge, the board scrolls sideways;
//   held at the window's bottom edge, the page scrolls, as a ticket's page
//   scrolls as a whole below 1000 px, and the To do list does not;
// - at 390 px (a phone), held at the window's bottom edge, the page scrolls,
//   and the card drops lower than the first screen.
// Usage: node drag-scroll.mjs chromium|zen <origin>
// It makes a probe ticket with sub-tickets at the top level and removes them,
// so run it against a copy of the board, never the operator's. Profiles and
// screenshots go in $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-drag-scroll');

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

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

const box = (selector) =>
	page.evaluate(
		`(() => { const rect = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect(); return { left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom }; })()`
	);

// Gives how many cards of `column` show whole, top to bottom, before the
// first one cut by the bottom of `bottom` (the list's, or the window's).
const wholeCards = (column, bottom) =>
	page.evaluate(`(() => {
		const rows = [...document.querySelectorAll('[data-column="${column}"] [data-ticket]')];
		const edge = ${bottom};
		return rows.filter((row) => row.getBoundingClientRect().bottom <= edge).length;
	})()`);

// Gives where `id` is among the cards of `column`, top to bottom.
const placeOf = (column, id) =>
	page.evaluate(
		`[...document.querySelectorAll('[data-column="${column}"] [data-ticket]')].findIndex((row) => row.dataset.ticket === ${JSON.stringify(id)})`
	);

// Lifts the card at (x, y) and carries it to (toX, toY).
async function lift(x, y, toX, toY) {
	await page.press(x, y);
	for (let step = 1; step <= 10; step++) await page.quickPointerTo(x + step * 3, y);
	for (let step = 1; step <= 10; step++) {
		await page.quickPointerTo(x + 30 + ((toX - x - 30) * step) / 10, y + ((toY - y) * step) / 10);
	}
}

// Opens the probe afresh at the given size, so no scroll is left from before.
async function openProbe(id, width, height) {
	await page.setViewport(width, height);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/#${id}`);
	await pause(1000);
}

const made = [];

try {
	const probe = await call('POST', '/api/tickets', { name: 'Drag scroll probe', schedule: null, parent: null });
	made.push(probe.id);
	// 30 in To do and 30 in In progress: more than a screen of each.
	for (const column of ['todo', 'in_progress']) {
		for (let index = 0; index < 30; index++) {
			const ticket = await call('POST', '/api/tickets', {
				name: `${column === 'todo' ? 'To do' : 'Doing'} ${index + 1}`,
				schedule: null,
				parent: probe.id
			});
			made.unshift(ticket.id);
			await call('PUT', `/api/tickets/${ticket.id}/place`, { column, index });
		}
	}
	await openBrowser(browserName, scratch);

	// 1440 px: the To do list scrolls under a card held at its bottom edge.
	await openProbe(probe.id, 1440, 900);
	const list = '[data-column="todo"] > ul';
	const todo = await box(list);
	const firstScreen = await wholeCards('todo', todo.bottom);
	const first = await box('[data-column="in_progress"] [data-ticket]');
	const dragged = await page.evaluate(
		`document.querySelector('[data-column="in_progress"] [data-ticket]').dataset.ticket`
	);
	const atX = todo.left + 60;
	await lift(first.left + 30, first.bottom - 6, atX, todo.bottom - 8);
	// The speed is by time, whatever the browser's frame rate: measured over
	// 300 ms in the page's own time, with room for rounding. A browser that
	// also scrolled a held list by itself would add to it.
	const sample = `(() => ({ at: performance.now(), top: document.querySelector('${list}').scrollTop }))()`;
	await pause(100);
	const before = await page.evaluate(sample);
	await pause(300);
	const after = await page.evaluate(sample);
	const rate = Math.round(((after.top - before.top) * 1000) / (after.at - before.at));
	// 8px from the edge is 960px a second.
	check('the To do list scrolls at about 960px a second, 8px from its edge', rate >= 800 && rate <= 1250, `${rate}px a second`);
	await pause(400);
	// Mid-scroll, the column the card left holds still: its cards are not
	// gliding, so none leans or stretches.
	const leaning = await page.evaluate(
		`[...document.querySelectorAll('[data-column="in_progress"] [data-ticket]')].filter((row) => getComputedStyle(row).transform !== 'none').length`
	);
	check('the cards of the column the card left hold still while the list scrolls', leaning === 0, `${leaning} moving`);
	const sidewaysBar = await page.evaluate(
		`(() => { const list = document.querySelector('${list}'); return list.offsetHeight - list.clientHeight; })()`
	);
	check('the To do list shows no sideways scroll bar while it scrolls', sidewaysBar === 0, `${sidewaysBar}px`);
	await pause(800);
	const scrolled = await page.evaluate(`document.querySelector('${list}').scrollTop`);
	check('the To do list scrolls while the card is held at its bottom edge', scrolled > 0, `scrollTop ${scrolled}`);
	await page.screenshot(join(scratch, `desktop-drag-todo-edge-${browserName}.png`));
	// Out of the edge zone, so the list stays still, then dropped.
	await page.quickPointerTo(atX, todo.bottom - 60);
	await pause(300);
	await page.release(atX, todo.bottom - 60);
	await pause(1000);
	const landed = await placeOf('todo', dragged);
	check(
		'the card drops lower than the first screen of To do',
		landed >= firstScreen,
		`at ${landed}, ${firstScreen} showed at first`
	);

	// 750 px: four columns do not fit, so the board scrolls sideways under a
	// card held at its right edge.
	await openProbe(probe.id, 750, 900);
	const board = await box('.board');
	const wide = await page.evaluate(
		`(() => { const board = document.querySelector('.board'); return board.scrollWidth > board.clientWidth; })()`
	);
	check('the board is wider than its window at 750 px', wide);
	const card = await box('[data-column="todo"] [data-ticket]');
	await lift(card.left + 30, card.bottom - 6, board.right - 8, card.bottom + 40);
	await pause(1000);
	const sideways = await page.evaluate(`document.querySelector('.board').scrollLeft`);
	check('the board scrolls sideways while the card is held at its right edge', sideways > 0, `scrollLeft ${sideways}`);
	// Dropped above the board, where nothing takes it, so the card goes back.
	await page.quickPointerTo(board.right - 8, 2);
	await pause(200);
	await page.release(board.right - 8, 2);
	await pause(800);

	// 750 px: the page holds the columns, so it scrolls under a card held at
	// the window's bottom edge, and the list under the card does not.
	await openProbe(probe.id, 750, 900);
	const midCard = await box('[data-column="todo"] [data-ticket]');
	await lift(midCard.left + 30, midCard.bottom - 6, midCard.left + 60, 900 - 8);
	await pause(1000);
	const midPage = await page.evaluate('scrollY');
	const midList = await page.evaluate(`document.querySelector('${list}').scrollTop`);
	check(
		'the page, not the To do list, scrolls while the card is held at the window bottom at 750 px',
		midPage > 0 && midList === 0,
		`scrollY ${midPage}, list scrollTop ${midList}`
	);
	await page.quickPointerTo(midCard.left + 60, 2);
	await pause(200);
	await page.release(midCard.left + 60, 2);
	await pause(800);

	// 390 px: the page scrolls under a card held at the window's bottom edge.
	await openProbe(probe.id, 390, 844);
	const phoneFirstScreen = await wholeCards('in_progress', 'innerHeight');
	const phoneCard = await box('[data-column="in_progress"] [data-ticket]');
	const phoneDragged = await page.evaluate(
		`document.querySelector('[data-column="in_progress"] [data-ticket]').dataset.ticket`
	);
	const phoneX = phoneCard.left + 60;
	await lift(phoneCard.left + 30, phoneCard.bottom - 6, phoneX, 844 - 8);
	await pause(1500);
	const pageScrolled = await page.evaluate('scrollY');
	check('the page scrolls while the card is held at the window bottom', pageScrolled > 0, `scrollY ${pageScrolled}`);
	await page.screenshot(join(scratch, `phone-drag-edge-${browserName}.png`));
	await page.quickPointerTo(phoneX, 844 - 80);
	await pause(300);
	await page.release(phoneX, 844 - 80);
	await pause(1000);
	const phoneLanded = await placeOf('in_progress', phoneDragged);
	check(
		'the card drops lower than the first screen of In progress on a phone',
		phoneLanded >= phoneFirstScreen,
		`at ${phoneLanded}, ${phoneFirstScreen} showed at first`
	);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	// A ticket already gone is what the clean-up wants, so a refused remove is fine.
	for (const id of made) await call('DELETE', `/api/tickets/${id}`).catch(() => {});
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
