// Removes a ticket from its own details with a real pointer: the first press
// asks "Remove?" in red and removes nothing; Escape, a press elsewhere and the
// end of the wait each put the button back; the second press removes the
// ticket and shows its parent's level, or all tickets for a top-level one,
// and Back does not return to the removed ticket.
// Usage: node details-remove.mjs chromium|zen <origin> <parent id> <width>
// Run it against a copy of the board (it adds and removes probe tickets
// under <parent id>, and one at the top level), never against the
// operator's board. Profiles go in $CHECK_SCRATCH (default: a folder in the
// system's temp directory).
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin, parent, widthText] = process.argv.slice(2);
refuseOperatorBoard(origin);
const width = Number(widthText);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-details-remove');

// Sends one request to the board copy and gives the status and the answer.
async function api(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	const text = await answer.text();
	return { status: answer.status, body: text ? JSON.parse(text) : null };
}

async function make(name, parentId) {
	const made = await api('POST', '/api/tickets', { name, schedule: null, parent: parentId });
	if (made.status !== 200 && made.status !== 201) throw new Error(`POST: ${made.status}`);
	return made.body.id;
}

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

// The probes made, removed at the end if a step left them.
const made = [];
try {
	await openBrowser(browserName, scratch);
	await page.setViewport(width, 900);
	const probe = await make(`remove probe ${width}`, parent);
	made.push(probe);
	const label = (asking) => (asking ? `Remove ${probe}? Press again to remove it` : `Remove ${probe}`);
	// The Remove button as it shows: its words, background and box, or null.
	const button = (asking) =>
		page.evaluate(`(() => { const b = document.querySelector(${JSON.stringify(`button[aria-label="${label(asking)}"]`)}); if (b === null) return null; b.scrollIntoView({ block: 'center' }); const r = b.getBoundingClientRect(); return { text: b.textContent.trim(), background: getComputedStyle(b).backgroundColor, x: r.x + r.width / 2, y: r.y + r.height / 2, inDetails: b.closest('.details') !== null }; })()`);
	const pressRemove = async (asking) => {
		const shown = await button(asking);
		if (shown === null) throw new Error(`"${label(asking)}" is not on the page`);
		await page.pointerTo(shown.x, shown.y);
		await page.clickAt(shown.x, shown.y);
		await pause(300);
	};
	await page.navigate(`${origin}/#${probe}`);
	await pause(800);
	const ready = await button(false);
	check('the details show Remove', ready?.text === 'Remove' && ready.inDetails, JSON.stringify(ready));
	await pressRemove(false);
	const asking = await button(true);
	// Red, or the darker red of a red button under the pointer.
	const reds = ['rgb(207, 34, 46)', 'rgb(164, 14, 38)'];
	check('the first press asks "Remove?" in red', asking?.text === 'Remove?' && reds.includes(asking.background), JSON.stringify(asking));
	check('the first press removes nothing', (await api('GET', `/api/tickets/${probe}`)).status === 200);
	await page.screenshot(join(scratch, `details-remove-${browserName}-${width}.png`));
	await page.evaluate(`document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))`);
	await pause(300);
	check('Escape puts it back', (await button(false)) !== null);
	await pressRemove(false);
	const name = await page.evaluate(`(() => { const r = document.querySelector('.details h1').getBoundingClientRect(); return { x: r.x + 10, y: r.y + r.height / 2 }; })()`);
	await page.clickAt(name.x, name.y);
	await pause(300);
	check('a press elsewhere puts it back', (await button(false)) !== null);
	await pressRemove(false);
	check('it asks again after a press elsewhere', (await button(true)) !== null);
	// `clickAt` waits 800 ms and `pressRemove` 300 ms more, so about 3.1 s
	// have passed at the first look and about 4.6 s at the second.
	await pause(2000);
	check('it still asks after about 3 s', (await button(true)) !== null);
	await pause(1500);
	check('it is back after about 4.6 s', (await button(false)) !== null);
	await pressRemove(false);
	await pressRemove(true);
	await pause(600);
	const hash = await page.evaluate('location.hash');
	check("the second press removes it and shows the parent's level", hash === `#${parent}` && (await api('GET', `/api/tickets/${probe}`)).status === 404, hash);
	const alert = await page.evaluate(`[...document.querySelectorAll('[role="alert"]')].map((e) => e.textContent.trim()).join(' | ')`);
	check('no message shows', alert === '', alert);
	await page.evaluate('history.back()');
	await pause(600);
	const back = await page.evaluate('location.hash');
	check('Back does not return to the removed ticket', back !== `#${probe}`, `at "${back}"`);
	const sideways = await page.evaluate(`document.documentElement.scrollWidth - document.documentElement.clientWidth`);
	check('the page does not scroll sideways', sideways === 0, `${sideways} px`);
	// A top-level ticket goes to all tickets.
	const top = await make(`remove top probe ${width}`, null);
	made.push(top);
	await page.navigate(`${origin}/#${top}`);
	await pause(800);
	const topButton = await page.evaluate(`(() => { const b = document.querySelector('button[aria-label="Remove ${top}"]'); b.scrollIntoView({ block: 'center' }); const r = b.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2 }; })()`);
	await page.clickAt(topButton.x, topButton.y);
	await pause(300);
	await page.clickAt(topButton.x, topButton.y);
	await pause(800);
	const topHash = await page.evaluate('location.hash');
	const allTickets = await page.evaluate(`document.querySelector('.details h1') === null`);
	check('a top-level one goes to all tickets', topHash === '' && allTickets && (await api('GET', `/api/tickets/${top}`)).status === 404, `"${topHash}"`);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	for (const id of made) {
		const left = await api('GET', `/api/tickets/${id}`);
		if (left.status === 200) await api('DELETE', `/api/tickets/${id}`);
	}
	for (const failure of page.failures) report.push(`FAIL ${failure}`);
	console.log(`[${browserName} ${width}]\n` + report.join('\n'));
	page.close?.();
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	process.exit();
}
