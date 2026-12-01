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
// - (d) lifting a card moves no other card;
// - (e) with the pointer in the space between two columns a gap stays open,
//   and a drop there lands in the nearer column.
// Usage: node drag-gaps.mjs chromium|zen <origin> [width]
// Widths: 1440 (the lists scroll), 750 (the page scrolls, four columns) and
// 390 (a phone, one column); all three without a width.
// It makes a probe ticket with sub-tickets at the top level and removes them,
// so run it against a copy of the board, never the operator's. Profiles go
// in $CHECK_SCRATCH. It exits 1 when any part fails.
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

// The slow sweeps move 2 px a step; a gap change may come up to a step late,
// plus rounding, and up to 1 px early, as boxes are rounded to the pixel.
const slowStep = 2;
const edgeSlack = slowStep + 3;
const edgeEarlyMax = 1;

async function call(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	if (!answer.ok) throw Object.assign(new Error(`${method} ${path}: ${answer.status}`), { status: answer.status });
	const text = await answer.text();
	return text ? JSON.parse(text) : null;
}

const report = [];
const check = (what, ok, detail = null) => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail === null ? '' : ` (${detail})`}`);
};

// Gives one look at the page. For each column shown, it gives the column's
// sides, its live rows (the gap included) and the gap's index among them, or
// null when it has no gap. Each row has the box it rests in (its drawn box
// less the glide's translate) and says whether it is gliding. It also gives
// the carried card's box without its lift scale, or null when none is carried,
// and the page's own time in milliseconds.
const look = () =>
	page.evaluate(`(() => {
		// The same reading as \`glideDown\` in lift.ts, which the page cannot
		// import here: change both together.
		const glideDown = (transform) => {
			if (!transform.startsWith('matrix')) return 0;
			const values = transform.slice(transform.indexOf('(') + 1, -1).split(',').map(Number);
			const down = transform.startsWith('matrix3d') ? values[13] : values[5];
			return down ?? 0;
		};
		const columns = {};
		for (const section of document.querySelectorAll('[data-column]')) {
			const rows = [...section.querySelectorAll(':scope > ul > li')].filter((row) => !row.inert).map((row) => {
				const box = row.getBoundingClientRect();
				const transform = getComputedStyle(row).transform;
				const top = box.top - glideDown(transform);
				return {
					id: row.dataset.ticket ?? null,
					left: box.left,
					top,
					bottom: top + box.height,
					middle: top + box.height / 2,
					gliding: transform !== 'none' || row.getAnimations().length > 0
				};
			});
			const gap = rows.findIndex((row) => row.id === null);
			const box = section.getBoundingClientRect();
			columns[section.dataset.column] = { rows, gap: gap === -1 ? null : gap, right: box.right };
		}
		const element = document.querySelector('.carried');
		const carried = element === null ? null : (() => {
			const top = parseFloat(element.style.top);
			return { top, bottom: top + element.offsetHeight };
		})();
		return { columns, carried, at: performance.now() };
	})()`);

// Gives the gap's index in the cards' column, and stops the check when there
// is none, so a part never measures the wrong card.
function gapOf(seen) {
	const gap = seen.columns[column].gap;
	if (gap === null) throw new Error('no gap opened in the cards column');
	return gap;
}

// Puts the cards back in their first order, then opens the probe afresh at
// `size`, scrolled so the first card is near the top of the window.
async function reset(probe, cards, size) {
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

// Presses the card `id` `grip.by` px from its `grip.from` edge ('top' or
// 'bottom') and lifts it with a few small moves. Gives where it was pressed.
async function lift(id, grip) {
	const row = (await look()).columns[column].rows.find((each) => each.id === id);
	const pointerX = Math.round(row.left + 40);
	const pointerY = Math.round(grip.from === 'top' ? row.top + grip.by : row.bottom - grip.by);
	await page.press(pointerX, pointerY);
	for (let step = 1; step <= 3; step++) await page.quickPointerTo(pointerX + step * 2, pointerY);
	await page.quickPointerTo(pointerX, pointerY);
	await pause(400);
	return { pointerX, pointerY };
}

// Moves the pointer from `fromY` to `toY` in `step` px steps, looking after
// each. Gives each change of the gap: the look before and the look after.
async function sweep(pointerX, fromY, toY, step) {
	const changes = [];
	let before = await look();
	const direction = Math.sign(toY - fromY);
	const steps = Math.floor(Math.abs(toY - fromY) / step);
	for (let move = 1; move <= steps; move++) {
		await page.quickPointerTo(pointerX, fromY + move * step * direction);
		const after = await look();
		if (after.columns[column].gap !== before.columns[column].gap) changes.push({ before, after });
		before = after;
	}
	return changes;
}

// Gives one fault for each change in `changes` that did not come as the
// carried card's leading edge passed the middle of the card it passed, from
// `edgeEarlyMax` px before it to `slack` px after it, and one for each change
// that closed the gap or opened it again.
function leadingEdgeFaults(changes, slack) {
	const faults = [];
	for (const { before, after } of changes) {
		const from = before.columns[column].gap;
		const to = after.columns[column].gap;
		if (from === null || to === null) {
			faults.push(`${from} to ${to}: the gap ${to === null ? 'closed' : 'opened again'}`);
			continue;
		}
		const down = to > from;
		const passed = before.columns[column].rows[down ? from + 1 : from - 1];
		const edge = down ? after.carried.bottom : after.carried.top;
		const past = down ? edge - passed.middle : passed.middle - edge;
		if (past < -edgeEarlyMax || past > slack) faults.push(`${from} to ${to}: ${Math.round(past)} px past the middle`);
	}
	return faults;
}

// Counts the changes in a sweep that move the gap against the sweep's
// `direction` (1 down, -1 up), or close it or open it again: each is the gap
// going back.
function backAndForth(changes, direction) {
	return changes.filter(({ before, after }) => {
		const from = before.columns[column].gap;
		const to = after.columns[column].gap;
		return from === null || to === null || Math.sign(to - from) !== direction;
	}).length;
}

// (a) and (b): carries a short card grabbed near its top, then near its
// bottom, and then a tall card, slowly down and back up.
async function checkLeadingEdge(probe, cards, size, at) {
	for (const [what, index, grip] of [
		['a short card grabbed near its top', 1, { from: 'top', by: 8 }],
		['a short card grabbed near its bottom', 1, { from: 'bottom', by: 6 }],
		['a tall card', 3, { from: 'top', by: 10 }]
	]) {
		await reset(probe, cards, size);
		const pressed = await lift(cards[index], grip);
		const down = await sweep(pressed.pointerX, pressed.pointerY, pressed.pointerY + 260, slowStep);
		const up = await sweep(pressed.pointerX, pressed.pointerY + 260, pressed.pointerY - 60, slowStep);
		const faults = leadingEdgeFaults([...down, ...up], edgeSlack);
		check(
			`${at}, ${what}: the gap moves as the card's leading edge passes a middle`,
			down.length > 0 && up.length > 0 && faults.length === 0,
			faults.length === 0 ? `${down.length} down, ${up.length} up` : faults.join('; ')
		);
		check(`${at}, ${what}: the gap never goes back while the card keeps going`, backAndForth(down, 1) + backAndForth(up, -1) === 0);
		await page.release(pressed.pointerX, pressed.pointerY - 60);
		await pause(600);
	}
}

// (b): carries the card quickly, 12 px a move, down and up, then jitters it
// 1 px either side of where its bottom meets a card's middle.
async function checkNoBackAndForth(probe, cards, size, at) {
	await reset(probe, cards, size);
	const pressed = await lift(cards[1], { from: 'top', by: 20 });
	const quickDown = await sweep(pressed.pointerX, pressed.pointerY, pressed.pointerY + 420, 12);
	const quickUp = await sweep(pressed.pointerX, pressed.pointerY + 420, pressed.pointerY, 12);
	check(
		`${at}: carried quickly, the gap never goes back while the card keeps going`,
		quickDown.length > 0 && quickUp.length > 0 && backAndForth(quickDown, 1) + backAndForth(quickUp, -1) === 0,
		`${quickDown.length} down, ${quickUp.length} up`
	);
	const seen = await look();
	const target = seen.columns[column].rows[gapOf(seen) + 3];
	const bottomBelowPointer = seen.carried.bottom - pressed.pointerY;
	const lineY = Math.round(target.middle - bottomBelowPointer);
	const gaps = new Set();
	for (let move = 0; move < 20; move++) {
		await page.quickPointerTo(pressed.pointerX, lineY + (move % 2 === 0 ? -1 : 1));
		await pause(20);
		if (move >= 2) gaps.add((await look()).columns[column].gap);
	}
	check(`${at}: a 1 px jitter on a middle line keeps the gap still`, gaps.size === 1, [...gaps].join(' '));
	await page.release(pressed.pointerX, pressed.pointerY);
	await pause(600);
}

// (c): times the glide of the card the gap passes while the pointer moves
// 1 px a look, in the page's own time, from the first look that shows the gap
// past it. A gap that never passes it, or a card that never glides, fails.
async function checkGlide(probe, cards, size, at) {
	await reset(probe, cards, size);
	const pressed = await lift(cards[1], { from: 'top', by: 20 });
	const start = await look();
	const next = start.columns[column].rows[gapOf(start) + 1];
	// Far enough down that the carried card's bottom and the pointer are both
	// past the next card's middle, however the gap is decided.
	const grabOffset = pressed.pointerY - start.carried.top;
	const carriedHeight = start.carried.bottom - start.carried.top;
	const bottomPastMiddle = next.middle - carriedHeight + grabOffset + 20;
	const pointerPastMiddle = next.middle + 6;
	let pointerY = Math.round(Math.max(bottomPastMiddle, pointerPastMiddle));
	await page.quickPointerTo(pressed.pointerX, pointerY);
	const passed = await look();
	const passedRow = passed.columns[column].rows.find((each) => each.id === next.id);
	const passedIndex = passed.columns[column].rows.indexOf(passedRow);
	// The outcome is a failure's cause, or how long the glide took.
	let outcome = null;
	if (passed.columns[column].gap === null || passed.columns[column].gap < passedIndex) {
		outcome = { failure: 'the gap did not pass the card' };
	} else if (!passedRow.gliding) {
		outcome = { failure: 'the card did not glide' };
	}
	while (outcome === null) {
		pointerY += 1;
		await page.quickPointerTo(pressed.pointerX, pointerY);
		const seen = await look();
		const row = seen.columns[column].rows.find((each) => each.id === next.id);
		const since = seen.at - passed.at;
		if (!row.gliding) outcome = { settledAfter: Math.round(since) };
		else if (since >= 1000) outcome = { failure: 'still gliding after 1000 ms' };
	}
	check(
		`${at}: the card the gap passes ends its glide within 300 ms while the pointer moves`,
		'settledAfter' in outcome && outcome.settledAfter <= 300,
		outcome.failure ?? `${outcome.settledAfter} ms`
	);
	await page.release(pressed.pointerX, pointerY);
	await pause(600);
}

// (d): lifts a card and compares where every other card rests before and after.
async function checkLift(probe, cards, size, at) {
	await reset(probe, cards, size);
	const resting = (await look()).columns[column].rows;
	const pressed = await lift(cards[1], { from: 'top', by: 20 });
	const lifted = (await look()).columns[column].rows.filter((row) => row.id !== null);
	const shifts = lifted
		.map((row) => row.top - resting.find((each) => each.id === row.id).top)
		.filter((shift) => Math.abs(shift) > 0.5);
	check(`${at}: lifting a card moves no other card`, shifts.length === 0, shifts.length === 0 ? null : `${shifts.length} moved, by ${Math.round(shifts[0])} px`);
	await page.release(pressed.pointerX, pressed.pointerY);
	await pause(600);
}

// (e): holds and drops the card in the space between the empty column and
// the cards' column, 3 px from the empty one.
async function checkBetweenColumns(probe, cards, size, at) {
	await reset(probe, cards, size);
	const pressed = await lift(cards[1], { from: 'top', by: 20 });
	const betweenX = Math.round((await look()).columns[emptyColumn].right + 3);
	for (let move = 1; move <= 10; move++) {
		await page.quickPointerTo(pressed.pointerX + ((betweenX - pressed.pointerX) * move) / 10, pressed.pointerY);
	}
	await pause(300);
	const open = Object.entries((await look()).columns)
		.filter(([, each]) => each.gap !== null)
		.map(([name]) => name);
	check(`${at}: between two columns a gap stays open, in the nearer one`, open.length === 1 && open[0] === emptyColumn, open.length === 0 ? 'none' : open.join(' '));
	await page.release(betweenX, pressed.pointerY);
	await pause(1200);
	const dropped = await call('GET', `/api/tickets/${cards[1]}`);
	check(`${at}: a drop between two columns lands in the nearer one`, dropped.column === emptyColumn, dropped.column);
}

// Gives the local date `days` from today as an `IsoDate`, so the tall cards'
// dates are never overdue and keep their height whenever the check runs.
function dayFromToday(days) {
	const now = new Date();
	const day = new Date(now.getFullYear(), now.getMonth(), now.getDate() + days);
	const twoDigits = (number) => String(number).padStart(2, '0');
	return `${day.getFullYear()}-${twoDigits(day.getMonth() + 1)}-${twoDigits(day.getDate())}`;
}

const made = [];
const cards = [];

try {
	const probe = await call('POST', '/api/tickets', { name: 'Drag gaps probe', schedule: null, parent: null });
	made.push(probe.id);
	for (let index = 0; index < 20; index++) {
		const tall = index % 5 === 3;
		const ticket = await call('POST', '/api/tickets', {
			name: tall ? `Card ${index + 1}, tall, a longer name` : `Card ${index + 1}`,
			schedule: tall ? { start: dayFromToday(-10), due: dayFromToday(20) } : null,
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
		await checkLeadingEdge(probe.id, cards, size, at);
		await checkNoBackAndForth(probe.id, cards, size, at);
		await checkGlide(probe.id, cards, size, at);
		await checkLift(probe.id, cards, size, at);
		// A phone shows one column, so there is no space between two.
		if (size.width >= 700) await checkBetweenColumns(probe.id, cards, size, at);
	}
} catch (error) {
	report.push(`ERROR ${error.stack}`);
} finally {
	// A ticket already gone is what the clean-up wants; any other failure
	// leaves a probe on the board, so the report says so.
	for (const id of made) {
		await call('DELETE', `/api/tickets/${id}`).catch((error) => {
			if (error.status !== 404) report.push(`ERROR clean-up: ${error.message}`);
		});
	}
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	process.exit();
}
