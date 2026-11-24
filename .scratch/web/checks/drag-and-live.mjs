// Checks two things with a real browser on a copy of a board:
// - a card dragged with a real mouse from Backlog to To do lands there;
// - a ticket made through the API, as another client would, shows on the
//   open page within about a second, with no reload.
// Usage: node drag-and-live.mjs chromium|zen <origin> <ticket id>
// It adds probe tickets under <ticket id> and removes them, so run it against
// a copy of the board, never the operator's. Profiles go in $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin, parent] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-drag-and-live');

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
const probes = [];

try {
	await openBrowser(browserName, scratch);
	const dragged = await call('POST', '/api/tickets', {
		name: `Drag ${browserName}`,
		schedule: null,
		parent
	});
	probes.push(dragged.id);
	await page.navigate(`${origin}/#${parent}`);
	await pause(800);
	const centre = (selector) =>
		page.evaluate(
			`(() => { const r = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`
		);
	const card = `article[aria-label^="${dragged.id} "]`;
	await page.evaluate(`document.querySelector(${JSON.stringify(card)}).scrollIntoView({ block: 'center' })`);
	await pause(300);
	// Pressed on the card's lower edge, away from its name and controls.
	const [x, y] = await page.evaluate(
		`(() => { const r = document.querySelector(${JSON.stringify(card)}).getBoundingClientRect(); return [r.x + r.width / 2, r.bottom - 6]; })()`
	);
	const [toX, toY] = await centre('[data-column="todo"] > ul');
	await page.pressMoveRelease(x, y, toX, toY);
	// The press helper reports a carry as a failure of its own check; here a
	// carry is what is wanted.
	page.failures.length = 0;
	await pause(800);
	const after = await call('GET', `/api/tickets/${dragged.id}`);
	check('a card dragged with a real mouse lands in To do', after.column === 'todo', after.column);

	// An open editor with text typed in it, which the re-read must keep.
	await page.evaluate(`(async () => {
		[...document.querySelectorAll('button')].find((b) => b.getAttribute('aria-label') === 'Edit the description').click();
		await new Promise((resolve) => setTimeout(resolve, 200));
		const box = document.querySelector('textarea');
		Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(box, 'Typed, not saved');
		box.dispatchEvent(new Event('input', { bubbles: true }));
	})()`);
	const started = Date.now();
	const made = await call('POST', '/api/tickets', {
		name: `Live ${browserName}`,
		schedule: null,
		parent
	});
	probes.push(made.id);
	let shownAfter = null;
	while (Date.now() - started < 3000) {
		const shown = await page.evaluate(
			`document.querySelector('article[aria-label^="${made.id} "]') !== null`
		);
		if (shown) {
			shownAfter = Date.now() - started;
			break;
		}
		await pause(50);
	}
	const kept = await page.evaluate(`document.querySelector('textarea')?.value ?? null`);
	check('the open editor keeps what was typed', kept === 'Typed, not saved', String(kept));
	check(
		'a ticket made elsewhere shows on the open page within a second',
		shownAfter !== null && shownAfter <= 1000,
		shownAfter === null ? 'not shown in 3 s' : `${shownAfter} ms`
	);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	for (const id of probes) await call('DELETE', `/api/tickets/${id}`);
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
