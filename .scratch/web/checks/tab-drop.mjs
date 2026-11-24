// Checks with a real mouse, at 390×844: a card in In progress dragged onto
// the Done tab moves to the bottom of Done, the tabs follow it, and it stays
// there after a reload; a drag that ends off any tab and off the column puts
// the card back where it was.
// Usage: node tab-drop.mjs chromium|zen <origin> <ticket id>
// It adds a probe ticket under <ticket id> and removes it, so run it against
// a copy of the board, never the operator's. Profiles go in $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin, parent] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-tab-drop');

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
let probe = null;

try {
	await openBrowser(browserName, scratch);
	await page.setViewport(390, 844);
	probe = (await call('POST', '/api/tickets', { name: `Tab ${browserName}`, schedule: null, parent })).id;
	const level = await call('GET', `/api/levels/${parent}`);
	await call('PUT', `/api/tickets/${probe}/place`, {
		column: 'in_progress',
		index: level.columns.in_progress.cards.length - 1
	});
	await page.navigate(`${origin}/#${parent}`);
	await pause(800);
	const card = `article[aria-label^="${probe} "]`;
	// Both the card and the Done tab are brought into view before either is
	// measured, so the press lands on the card.
	await page.evaluate(`document.getElementById('stage-tab-done').scrollIntoView({ block: 'nearest' })`);
	await page.evaluate(`document.querySelector(${JSON.stringify(card)}).scrollIntoView({ block: 'nearest' })`);
	await pause(300);
	const [x, y] = await page.evaluate(
		`(() => { const r = document.querySelector(${JSON.stringify(card)}).getBoundingClientRect(); return [r.x + r.width / 2, r.bottom - 6]; })()`
	);
	const [toX, toY] = await page.evaluate(
		`(() => { const r = document.getElementById('stage-tab-done').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`
	);
	await page.pressMoveRelease(x, y, toX, toY);
	// The press helper reports a carry as a failure of its own check; here a
	// carry is what is wanted.
	page.failures.length = 0;
	await pause(800);
	const after = await call('GET', `/api/tickets/${probe}`);
	check('a card dropped on the Done tab moves to Done', after.column === 'done', after.column);
	const doneCards = (await call('GET', `/api/levels/${parent}`)).columns.done.cards;
	check('it goes to the bottom of Done', doneCards.at(-1)?.id === probe, doneCards.map((c) => c.id).join(' '));
	const selected = await page.evaluate(
		`document.querySelector('[role="tab"][aria-selected="true"]')?.id ?? null`
	);
	check('the tabs follow it to Done', selected === 'stage-tab-done', String(selected));
	await page.navigate('about:blank');
	await page.navigate(`${origin}/#${parent}`);
	await pause(800);
	await page.evaluate(`document.getElementById('stage-tab-done').click()`);
	await pause(300);
	const shown = await page.evaluate(
		`[...document.querySelectorAll('article')].map((card) => card.getAttribute('aria-label').split(' ')[0])`
	);
	check('after a reload it is still last in Done', shown.at(-1) === probe, shown.join(' '));

	// Off any tab and off the column: over the details panel at the top.
	const [backX, backY] = await page.evaluate(
		`(() => { const r = document.querySelector(${JSON.stringify(card)}).getBoundingClientRect(); return [r.x + r.width / 2, r.bottom - 6]; })()`
	);
	const before = (await call('GET', `/api/levels/${parent}`)).columns.done.cards.map((c) => c.id);
	await page.pressMoveRelease(backX, backY, 200, 60);
	page.failures.length = 0;
	await pause(800);
	const kept = await call('GET', `/api/tickets/${probe}`);
	const now = (await call('GET', `/api/levels/${parent}`)).columns.done.cards.map((c) => c.id);
	check(
		'a drag that ends off the tabs and the column puts the card back',
		kept.column === 'done' && now.join() === before.join(),
		`${kept.column}: ${now.join(' ')}`
	);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	if (probe !== null) await call('DELETE', `/api/tickets/${probe}`).catch(() => {});
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
