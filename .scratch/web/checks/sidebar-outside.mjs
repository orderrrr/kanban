// Checks with a real mouse that a click outside the open comments sidebar
// only closes it: the card name clicked does not open, and the next click
// works as usual.
// Usage: node sidebar-outside.mjs chromium|zen <origin> <ticket id with sub-tickets>
// It only reads the board. Profiles go in $CHECK_SCRATCH (default: a folder
// in the system's temp directory).
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, origin, parent] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-sidebar-outside');

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

const centre = (selector) =>
	page.evaluate(
		`(() => { const r = document.querySelector(${JSON.stringify(selector)}).getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`
	);
const open = () => page.evaluate(`document.querySelector('aside.sidebar') !== null`);

try {
	await openBrowser(browserName, scratch);
	await page.navigate(`${origin}/#${parent}`);
	const toggle = await centre('button[aria-controls="comments-panel"]');
	await page.clickAt(...toggle);
	check('the Comments button opens the sidebar', await open());
	const toggleBox = await page.evaluate(
		`(() => { const r = document.querySelector('button[aria-controls=\"comments-panel\"]').getBoundingClientRect(); const e = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2); return e?.closest('button')?.getAttribute('aria-controls') === 'comments-panel'; })()`
	);
	check('the sidebar leaves the Comments button free', toggleBox);
	// The first card's name, left of the sidebar.
	const name = await centre('[data-column] article button.name');
	await page.clickAt(...name);
	await pause(300);
	const hash = await page.evaluate('location.hash');
	check('a click on a card name outside closes the sidebar', !(await open()));
	check('and does not open that card', hash === `#${parent}`, hash);
	await page.clickAt(...name);
	await pause(500);
	const after = await page.evaluate('location.hash');
	check('the next click on the name opens it as usual', after !== `#${parent}`, after);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
