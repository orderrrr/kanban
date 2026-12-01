// Checks where a carried card's gap opens, and how the cards it passes glide,
// with a real mouse, against a column of 20 cards (every fifth one tall) and
// an empty column beside it:
// - (a) the gap moves down past a card once the carried card's bottom passes
//   that card's middle, and up once its top does, wherever the card was
//   grabbed, for a short card and a tall one;
// - (b) the gap never goes back to where it just was while the pointer keeps
//   going one way, slowly or quickly, nor at a 1 px jitter on a middle line;
// - (c) a card the gap passes ends its glide within 300 ms while the pointer
//   keeps moving;
// - (d) lifting a card moves no card below it;
// - (e) with the pointer in the space between two columns a gap stays open,
//   and a drop there lands in the nearer column.
// Usage: node drag-gaps.mjs chromium|zen <origin> [width]
// Widths: 1440 (the lists scroll), 750 (the page scrolls, four columns) and
// 390 (a phone, one column); all three without a width.
// It makes a probe ticket with sub-tickets at the top level and removes them,
// so run it against a copy of the board, never the operator's. Profiles and
// screenshots go in $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin, onlyWidth] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-drag-gaps');

const sizes = [
	{ width: 1440, height: 900 },
	{ width: 750, height: 900 },
	{ width: 390, height: 844 }
].filter((size) => onlyWidth === undefined || size.width === Number(onlyWidth));

// The cards are in In progress, which a phone shows first; To do, to its
// left, is the empty column.
const column = 'in_progress';
const emptyColumn = 'todo';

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

// One look at the page. For each column shown: its live rows, gap included,
// each with the box it rests in (its drawn box less the glide's translate),
// and whether it is gliding. The carried card's box, without its lift scale.
const look = () =>
	page.evaluate(`(() => {
		const translateY = (element) => {
			const transform = getComputedStyle(element).transform;
			if (transform === 'none') return 0;
			const values = transform.slice(transform.indexOf('(') + 1, -1).split(',').map(Number);
			return transform.startsWith('matrix3d') ? values[13] : values[5];
		};
		const columns = {};
		for (const section of document.querySelectorAll('[data-column]')) {
			const rows = [...section.querySelectorAll(':scope > ul > li')].filter((row) => !row.inert).map((row) => {
				const box = row.getBoundingClientRect();
				const top = box.top - translateY(row);
				return {
					id: row.dataset.ticket ?? null,
					top,
					bottom: top + box.height,
					middle: top + box.height / 2,
					gliding: getComputedStyle(row).transform !== 'none' || row.getAnimations().length > 0
				};
			});
			const box = section.getBoundingClientRect();
			columns[section.dataset.column] = { rows, gap: rows.findIndex((row) => row.id === null), left: box.left, right: box.right };
		}
		const carried = document.querySelector('.carried');
		const copy = carried === null ? null : (() => {
			const top = parseFloat(carried.style.top);
			return { top, bottom: top + carried.offsetHeight };
		})();
		return { columns, copy };
	})()`);

let cards = [];

// Puts the cards back in their first order, then opens the probe afresh at
// `size`, scrolled so the first card is near the top of the window.
async function reset(probe, size) {
	for (const [index, id] of cards.entries()) {
		await call('PUT', `/api/tickets/${id}/place`, { column, index });
	}
	await page.setViewport(size.width, size.height);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/#${probe}`);
	await pause(1000);
	await page.evaluate(
		`(() => { const top = document.querySelector('[data-column="${column}"] [data-ticket]').getBoundingClientRect().top; scrollTo(0, scrollY + top - 120); })()`
	);
	await pause(300);
}

// Presses the card `id`, `fromTop` px below its top (a negative value counts
// from its bottom), and lifts it with a few small moves. Gives the pointer.
async function lift(id, fromTop) {
	const row = (await look()).columns[column].rows.find((each) => each.id === id);
	const box = await page.evaluate(
		`(() => { const r = document.querySelector('[data-ticket="${id}"]').getBoundingClientRect(); return { left: r.left }; })()`
	);
	const x = Math.round(box.left + 40);
	const y = Math.round(fromTop >= 0 ? row.top + fromTop : row.bottom + fromTop);
	await page.press(x, y);
	for (let step = 1; step <= 3; step++) await page.quickPointerTo(x + step * 2, y);
	await page.quickPointerTo(x, y);
	await pause(400);
	return { x, y };
}

// Moves the pointer from `y` to `toY` in `step` px steps, looking after
// each. Gives each change of the gap: the look before and the look after.
async function sweep(x, y, toY, step) {
	const changes = [];
	let before = await look();
	const direction = Math.sign(toY - y);
	for (let at = y + step * direction; direction > 0 ? at <= toY : at >= toY; at += step * direction) {
		await page.quickPointerTo(x, at);
		const after = await look();
		if (after.columns[column].gap !== before.columns[column].gap) changes.push({ before, after });
		before = after;
	}
	return changes;
}

// Says whether every change in `changes` came as the carried card's leading
// edge passed the middle of the card it passed, within `slack` px.
function leadingEdgeFaults(changes, slack) {
	const faults = [];
	for (const { before, after } of changes) {
		const from = before.columns[column].gap;
		const to = after.columns[column].gap;
		if (from === -1 || to === -1) continue;
		const down = to > from;
		const passed = before.columns[column].rows[down ? from + 1 : from - 1];
		const edge = down ? after.copy.bottom : after.copy.top;
		const past = down ? edge - passed.middle : passed.middle - edge;
		if (past < -1 || past > slack) faults.push(`${from} to ${to}: ${Math.round(past)} px past the middle`);
	}
	return faults;
}

// Counts the changes that put the gap back where it was the change before.
function backAndForth(changes) {
	const gaps = changes.map((change) => change.after.columns[column].gap);
	return gaps.filter((gap, index) => index >= 2 && gap === gaps[index - 2]).length;
}

const made = [];

try {
	const probe = await call('POST', '/api/tickets', { name: 'Drag gaps probe', schedule: null, parent: null });
	made.push(probe.id);
	for (let index = 0; index < 20; index++) {
		const tall = index % 5 === 3;
		const ticket = await call('POST', '/api/tickets', {
			name: tall ? `Card ${index + 1}, tall, a longer name` : `Card ${index + 1}`,
			schedule: tall ? { start: '2026-11-20', due: '2026-12-20' } : null,
			parent: probe.id
		});
		made.unshift(ticket.id);
		if (tall) {
			const child = await call('POST', '/api/tickets', { name: 'Child', schedule: null, parent: ticket.id });
			made.unshift(child.id);
		}
		cards.push(ticket.id);
	}
	await openBrowser(browserName, scratch);

	for (const size of sizes) {
		const at = `at ${size.width} px`;
		const slow = 2;

		// (a) and (b): a short card grabbed near its top, then near its
		// bottom, and a tall card, carried slowly down and back up.
		for (const [what, index, fromTop] of [
			['a short card grabbed near its top', 1, 8],
			['a short card grabbed near its bottom', 1, -6],
			['a tall card', 3, 10]
		]) {
			await reset(probe.id, size);
			const pointer = await lift(cards[index], fromTop);
			const down = await sweep(pointer.x, pointer.y, pointer.y + 260, slow);
			const up = await sweep(pointer.x, pointer.y + 260, pointer.y - 60, slow);
			const faults = leadingEdgeFaults([...down, ...up], slow + 3);
			check(
				`${at}, ${what}: the gap moves as the card's leading edge passes a middle`,
				down.length > 0 && up.length > 0 && faults.length === 0,
				faults.length === 0 ? `${down.length} down, ${up.length} up` : faults.join('; ')
			);
			check(`${at}, ${what}: the gap never goes back while the card keeps going`, backAndForth(down) + backAndForth(up) === 0);
			await page.release(pointer.x, pointer.y - 60);
			await pause(600);
		}

		// (b): quickly, 12 px a move, down and up.
		await reset(probe.id, size);
		let pointer = await lift(cards[1], 20);
		const quickDown = await sweep(pointer.x, pointer.y, pointer.y + 420, 12);
		const quickUp = await sweep(pointer.x, pointer.y + 420, pointer.y, 12);
		check(
			`${at}: carried quickly, the gap never goes back while the card keeps going`,
			quickDown.length > 0 && backAndForth(quickDown) + backAndForth(quickUp) === 0,
			`${quickDown.length} down, ${quickUp.length} up`
		);

		// (b): a 1 px jitter about the middle of a card below.
		const target = (await look()).columns[column].rows[5];
		const gaps = new Set();
		for (let move = 0; move < 20; move++) {
			await page.quickPointerTo(pointer.x, Math.round(target.middle) + (move % 2 === 0 ? -1 : 1));
			await pause(20);
			if (move >= 2) gaps.add((await look()).columns[column].gap);
		}
		check(`${at}: a 1 px jitter on a middle line keeps the gap still`, gaps.size === 1, [...gaps].join(' '));
		await page.release(pointer.x, pointer.y);
		await pause(600);

		// (c): the glide of the card the gap passes, with the pointer moving
		// 1 px a look.
		await reset(probe.id, size);
		pointer = await lift(cards[1], 20);
		const start = await look();
		const next = start.columns[column].rows[start.columns[column].gap + 1];
		const copyHeight = start.copy.bottom - start.copy.top;
		// Far enough down that the carried card's bottom and the pointer are
		// both past the next card's middle, however the gap is decided.
		let y = Math.round(Math.max(next.middle - copyHeight + 20 + (pointer.y - start.copy.top), next.middle + 6));
		await page.quickPointerTo(pointer.x, y);
		const passedAt = Date.now();
		let settledAfter = null;
		while (Date.now() - passedAt < 1000 && settledAfter === null) {
			y += 1;
			await page.quickPointerTo(pointer.x, y);
			const row = (await look()).columns[column].rows.find((each) => each.id === next.id);
			if (!row.gliding) settledAfter = Date.now() - passedAt;
		}
		check(
			`${at}: the card the gap passes ends its glide within 300 ms while the pointer moves`,
			settledAfter !== null && settledAfter <= 300,
			settledAfter === null ? 'still gliding after 1000 ms' : `${settledAfter} ms`
		);
		await page.release(pointer.x, y);
		await pause(600);

		// (d): lifting moves no card below the lifted one.
		await reset(probe.id, size);
		const resting = (await look()).columns[column].rows;
		pointer = await lift(cards[1], 20);
		const lifted = (await look()).columns[column].rows.filter((row) => row.id !== null);
		const shifts = lifted
			.map((row) => row.top - resting.find((each) => each.id === row.id).top)
			.filter((shift) => Math.abs(shift) > 0.5);
		check(`${at}: lifting a card moves no card below it`, shifts.length === 0, shifts.length === 0 ? '' : `${shifts.length} moved, by ${shifts[0]} px`);
		await page.release(pointer.x, pointer.y);
		await pause(600);

		// (e): the space between the empty column and the cards' column.
		if (size.width < 700) continue;
		await reset(probe.id, size);
		pointer = await lift(cards[1], 20);
		const sides = (await look()).columns;
		const between = Math.round(sides[emptyColumn].right + 3);
		for (let move = 1; move <= 10; move++) {
			await page.quickPointerTo(pointer.x + ((between - pointer.x) * move) / 10, pointer.y);
		}
		await pause(300);
		const inGutter = (await look()).columns;
		const open = Object.entries(inGutter).filter(([, each]) => each.gap !== -1).map(([name]) => name);
		check(`${at}: between two columns a gap stays open, in the nearer one`, open.length === 1 && open[0] === emptyColumn, open.join(' ') || 'none');
		await page.release(between, pointer.y);
		await pause(1200);
		const dropped = await call('GET', `/api/tickets/${cards[1]}`);
		check(`${at}: a drop between two columns lands in the nearer one`, dropped.column === emptyColumn, dropped.column);
	}
} catch (error) {
	report.push(`ERROR ${error.stack}`);
} finally {
	// A ticket already gone is what the clean-up wants, so a refused remove is fine.
	for (const id of made) await call('DELETE', `/api/tickets/${id}`).catch(() => {});
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
