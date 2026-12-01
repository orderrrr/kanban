// Removes a ticket from its own details with a real pointer: the first press
// asks "Remove?" in red and removes nothing; Escape, a press elsewhere, focus
// that leaves it and the end of the wait each put the button back; the second
// press removes the ticket and shows its parent's level, or all tickets for a
// top-level one, and Back does not return to the removed ticket.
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
	const label = (id, asking) => (asking ? `Remove ${id}? Press again to remove it` : `Remove ${id}`);
	// Ticket `id`'s Remove button as it shows: its words, background and box,
	// or null.
	const button = (id, asking) =>
		page.evaluate(`(() => { const b = document.querySelector(${JSON.stringify(`button[aria-label="${label(id, asking)}"]`)}); if (b === null) return null; b.scrollIntoView({ block: 'center' }); const r = b.getBoundingClientRect(); return { text: b.textContent.trim(), background: getComputedStyle(b).backgroundColor, x: r.x + r.width / 2, y: r.y + r.height / 2, inDetails: b.closest('.details') !== null }; })()`);
	const pressRemove = async (id, asking) => {
		const shown = await button(id, asking);
		if (shown === null) throw new Error(`"${label(id, asking)}" is not on the page`);
		await page.pointerTo(shown.x, shown.y);
		await page.clickAt(shown.x, shown.y);
		await pause(300);
	};
	await page.navigate(`${origin}/#${probe}`);
	await pause(800);
	const ready = await button(probe, false);
	check('the details show Remove', ready?.text === 'Remove' && ready.inDetails, JSON.stringify(ready));
	await pressRemove(probe, false);
	const asking = await button(probe, true);
	// Red, or the darker red of a red button under the pointer.
	const reds = ['rgb(207, 34, 46)', 'rgb(164, 14, 38)'];
	check('the first press asks "Remove?" in red', asking?.text === 'Remove?' && reds.includes(asking.background), JSON.stringify(asking));
	check('the first press removes nothing', (await api('GET', `/api/tickets/${probe}`)).status === 200);
	await page.screenshot(join(scratch, `details-remove-${browserName}-${width}.png`));
	await page.evaluate(`document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }))`);
	await pause(300);
	check('Escape puts it back', (await button(probe, false)) !== null);
	await pressRemove(probe, false);
	const name = await page.evaluate(`(() => { const r = document.querySelector('.details h1').getBoundingClientRect(); return { x: r.x + 10, y: r.y + r.height / 2 }; })()`);
	await page.clickAt(name.x, name.y);
	await pause(300);
	check('a press elsewhere puts it back', (await button(probe, false)) !== null);
	await pressRemove(probe, false);
	check('it asks again after a press elsewhere', (await button(probe, true)) !== null);
	// Focus that moves away, as Tab would move it, puts it back too. A
	// headless window without focus fires no focus events for focus(), so
	// there the check sends the one a focused window would.
	await page.evaluate(`(() => { const remove = document.querySelector(${JSON.stringify(`button[aria-label="${label(probe, true)}"]`)}); const edit = document.querySelector('.details button[aria-label^="Edit"]'); remove.focus(); edit.focus(); if (!document.hasFocus()) remove.dispatchEvent(new FocusEvent('focusout', { bubbles: true, relatedTarget: edit })); })()`);
	await pause(300);
	check('focus that leaves it puts it back', (await button(probe, false)) !== null);
	await pressRemove(probe, false);
	// `clickAt` waits 800 ms and `pressRemove` 300 ms more, so about 3.1 s
	// have passed at the first look and about 4.6 s at the second.
	await pause(2000);
	check('it still asks after about 3 s', (await button(probe, true)) !== null);
	await pause(1500);
	check('it is back after about 4.6 s', (await button(probe, false)) !== null);
	await pressRemove(probe, false);
	await pressRemove(probe, true);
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
	await pressRemove(top, false);
	await pressRemove(top, true);
	await pause(500);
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
