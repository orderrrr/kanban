// Checks that the "+ New ticket" line never covers a card in a column whose
// cards scroll: at every scroll position the pointer meets the line, not a
// card, over the whole line, and at the end the last card shows in full
// above it, with 8px between the list and the line.
// Usage: node column-end.mjs chromium|zen <origin> <ticket id with a long Backlog>
// It only reads the board. Profiles go in $CHECK_SCRATCH (default: a folder
// in the system's temp directory).
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, origin, parent] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-column-end');

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

try {
	await openBrowser(browserName, scratch);
	await page.navigate(`${origin}/#${parent}`);
	const column = `[data-column="backlog"]`;
	const scrolls = await page.evaluate(
		`(() => { const ul = document.querySelector('${column} ul'); return ul.scrollHeight > ul.clientHeight; })()`
	);
	check('the Backlog column scrolls', scrolls);
	// At each scroll position, the line's whole box is the line.
	const covered = await page.evaluate(`(async () => {
		const ul = document.querySelector('${column} ul');
		const line = document.querySelector('${column} .line');
		const covered = [];
		for (let top = 0; top <= ul.scrollHeight; top += 40) {
			ul.scrollTop = top;
			await new Promise((resolve) => setTimeout(resolve, 20));
			const box = line.getBoundingClientRect();
			for (const [x, y] of [[box.left + 4, box.top + 2], [box.left + box.width / 2, box.top + box.height / 2], [box.right - 4, box.bottom - 2]]) {
				const met = document.elementFromPoint(x, y);
				if (met === null || !line.contains(met)) covered.push(top + ':' + (met?.closest('article')?.getAttribute('aria-label') ?? met?.tagName));
			}
		}
		return covered;
	})()`);
	check('no card covers the "+ New ticket" line at any scroll position', covered.length === 0, covered.slice(0, 3).join('; '));
	const end = await page.evaluate(`(async () => {
		const ul = document.querySelector('${column} ul');
		ul.scrollTop = ul.scrollHeight;
		await new Promise((resolve) => setTimeout(resolve, 100));
		const last = [...ul.querySelectorAll('article')].at(-1).getBoundingClientRect();
		const list = ul.getBoundingClientRect();
		const line = document.querySelector('${column} .line').getBoundingClientRect();
		return { lastBottom: last.bottom, listBottom: list.bottom, lineTop: line.top };
	})()`);
	check('the line keeps 8px clear below the list', end.lineTop - end.listBottom >= 8, `${Math.round(end.lineTop - end.listBottom)}px`);
	check(
		'scrolled to the end, the last card shows in full above the line',
		end.lastBottom <= end.listBottom && end.lastBottom <= end.lineTop,
		`last card ends at ${Math.round(end.lastBottom)}, list at ${Math.round(end.listBottom)}, line starts at ${Math.round(end.lineTop)}`
	);
	await pause(100);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
