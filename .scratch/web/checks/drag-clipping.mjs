// Checks a drag with a real mouse across a column that scrolls:
// - the carried card paints above every column and card it passes over, and
//   none shows through it;
// - while a gap opens or closes and while a card leaves or lands, no column
//   cuts off a card that shows whole once the cards settle.
// Usage: node drag-clipping.mjs chromium|zen <origin>
// It makes a probe ticket with sub-tickets at the top level and removes them,
// so run it against a copy of the board, never the operator's. Profiles go in
// $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-drag-clipping');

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

// Starts recording, in the page, where each card of each column is at every
// frame for 400 ms: longer than the glide (200 ms).
const recordFrames = `(() => {
	window.frames_recorded = [];
	const started = performance.now();
	const frame = () => {
		window.frames_recorded.push([...document.querySelectorAll('[data-column] ul')].map((list) => {
			const box = list.getBoundingClientRect();
			return {
				column: list.closest('[data-column]').dataset.column,
				cards: [...list.querySelectorAll(':scope > [data-ticket]')].map((row) => {
					const card = row.getBoundingClientRect();
					return { id: row.dataset.ticket, top: card.top - box.top, bottom: card.bottom - box.top, height: box.height };
				})
			};
		}));
		if (performance.now() - started < 400) requestAnimationFrame(frame);
	};
	requestAnimationFrame(frame);
	return true;
})()`;

// Gives each card cut off at a frame although it shows whole both before the
// change (the first frame) and once the cards settle (the last frame). A card
// the scroll cuts before or after may be cut on its way: it glides in from, or
// out to, the part of the list scrolled out of sight.
const cutCards = `(() => {
	const frames = window.frames_recorded;
	const whole = (card) => card !== undefined && card.top >= -0.5 && card.bottom <= card.height + 0.5;
	const find = (frame, column, id) => frame.find((list) => list.column === column).cards.find((card) => card.id === id);
	const cut = [];
	for (const frame of frames.slice(1, -1)) {
		for (const list of frame) {
			for (const card of list.cards) {
				if (!whole(find(frames[0], list.column, card.id))) continue;
				if (!whole(find(frames.at(-1), list.column, card.id))) continue;
				if (!whole(card)) cut.push(list.column + ' ' + card.id + ' ' + Math.round(card.bottom) + '>' + Math.round(card.height));
			}
		}
	}
	return [...new Set(cut)];
})()`;

const made = [];

try {
	// A probe ticket: 3 sub-tickets in In progress and 12 in Done, so Done
	// scrolls in a 640px high window.
	const probe = await call('POST', '/api/tickets', { name: 'Drag clipping probe', schedule: null, parent: null });
	made.push(probe.id);
	const placed = { in_progress: 3, done: 12 };
	for (const [column, count] of Object.entries(placed)) {
		for (let index = 0; index < count; index++) {
			const ticket = await call('POST', '/api/tickets', {
				name: `${column === 'done' ? 'Done' : 'Doing'} ${index + 1}`,
				schedule: null,
				parent: probe.id
			});
			made.unshift(ticket.id);
			await call('PUT', `/api/tickets/${ticket.id}/place`, { column, index });
		}
	}
	await openBrowser(browserName, scratch);
	await page.setViewport(1440, 640);
	await page.navigate(`${origin}/#${probe.id}`);
	await pause(800);
	const scrolls = await page.evaluate(
		`(() => { const list = document.querySelector('[data-column="done"] ul'); return list.scrollHeight > list.clientHeight; })()`
	);
	check('the Done column scrolls', scrolls);

	// Pressed on the first In progress card's lower edge, away from its controls.
	const box = (selector) =>
		page.evaluate(
			`(() => { const r = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect(); return { left: r.left, top: r.top, right: r.right, bottom: r.bottom }; })()`
		);
	const first = await box('[data-column="in_progress"] [data-ticket]');
	const dragged = await page.evaluate(`document.querySelector('[data-column="in_progress"] [data-ticket]').dataset.ticket`);
	const fromX = first.left + 30;
	const fromY = first.bottom - 6;
	const doneCard = await box('[data-column="done"] [data-ticket]:nth-child(2)');
	const overX = doneCard.left + 40;
	const overY = doneCard.bottom - 10;
	// Carried within In progress first, so its gap is there; then it crosses
	// into Done: no card in either column is cut while the cards glide.
	await page.press(fromX, fromY);
	for (let step = 1; step <= 10; step++) await page.quickPointerTo(fromX + step * 3, fromY);
	await pause(300);
	await page.evaluate(recordFrames);
	for (let step = 1; step <= 5; step++) {
		await page.quickPointerTo(fromX + 30 + ((overX - fromX - 30) * step) / 5, fromY + ((overY - fromY) * step) / 5);
	}
	await pause(500);
	const leaving = await page.evaluate(cutCards);
	check('no card is cut off while the carried card leaves its column and a gap opens in Done', leaving.length === 0, leaving.join('; '));

	// Moved on within Done for half a second, In progress is as high as its
	// cards again: the list holds its old height only for the glide, however
	// the pointer moves.
	for (let step = 1; step <= 30; step++) await page.quickPointerTo(overX + (step % 2) * 4, overY);
	const settled = await page.evaluate(`(() => {
		const list = document.querySelector('[data-column="in_progress"] ul');
		const last = list.lastElementChild.getBoundingClientRect();
		return { gap: Math.round(list.getBoundingClientRect().bottom - last.bottom), held: list.style.minHeight };
	})()`);
	check('the column the card left is as high as its cards while the carry goes on', settled.gap <= 1 && settled.held === '', `${settled.gap}px below the last card, min-height "${settled.held}"`);

	// Over Done's cards, the carried card is what the pointer would meet at its
	// corners and middle, were it not inert and let through, and it and what
	// holds it are fully opaque.
	const above = await page.evaluate(`(() => {
		const carried = document.querySelector('.carried');
		const r = carried.getBoundingClientRect();
		carried.inert = false;
		carried.style.pointerEvents = 'auto';
		const met = [[r.left + 8, r.top + 8], [r.left + r.width / 2, r.top + r.height / 2], [r.right - 8, r.bottom - 8]]
			.map(([x, y]) => document.elementFromPoint(x, y))
			.filter((element) => element === null || !carried.contains(element))
			.map((element) => element?.closest('[data-ticket]')?.dataset.ticket ?? element?.tagName);
		carried.style.pointerEvents = '';
		carried.inert = true;
		let opacity = 1;
		for (let element = carried; element !== null; element = element.parentElement) opacity *= Number(getComputedStyle(element).opacity);
		return { met, opacity };
	})()`);
	check('the carried card paints above the cards of the column it passes over', above.met.length === 0, above.met.join(', '));
	check('the carried card is fully opaque, so no card shows through it', above.opacity === 1, String(above.opacity));
	await page.screenshot(join(scratch, `over-done-${browserName}.png`));

	// The gap leaves Done, which scrolls: no card there is cut while the cards
	// below it glide up.
	const todo = await box('[data-column="todo"] ul');
	await page.evaluate(recordFrames);
	for (let step = 1; step <= 10; step++) {
		await page.quickPointerTo(overX + ((todo.left + 40 - overX) * step) / 10, overY);
	}
	await pause(500);
	const closing = await page.evaluate(cutCards);
	check('no card is cut off while the gap leaves a column that scrolls', closing.length === 0, closing.join('; '));

	// Back into Done and dropped there: the card lands with no card cut.
	await page.quickPointerTo(overX, overY);
	await pause(300);
	await page.evaluate(recordFrames);
	await page.release(overX, overY);
	await pause(800);
	const landing = await page.evaluate(cutCards);
	check('no card is cut off while the dropped card lands in a column that scrolls', landing.length === 0, landing.join('; '));
	const moved = await call('GET', `/api/tickets/${dragged}`);
	check('the dragged card landed in Done', moved.column === 'done', moved.column);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	for (const id of made) await call('DELETE', `/api/tickets/${id}`).catch(() => {});
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
