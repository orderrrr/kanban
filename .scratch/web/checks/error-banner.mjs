// Presses Remove twice in the details of a ticket that has a sub-ticket, and
// checks the refusal names the ticket, keeps the ticket open and moves
// nothing on the page: the ticket's name and the header's buttons stay where
// they were. While the banner shows, it also
// checks that the header's "…" list and the comments sidebar's Close button
// take the pointer, and that the page does not scroll sideways; then that
// Dismiss takes the banner away, again with nothing moving.
// Usage: node error-banner.mjs chromium|zen <origin> <parent id> <width>
// Run it against a copy of the board (it adds and removes probe tickets
// under <parent id>), never against the operator's board. Profiles go in
// $CHECK_SCRATCH (default: a folder in the system's temp directory).
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin, parent, widthText] = process.argv.slice(2);
refuseOperatorBoard(origin);
const width = Number(widthText);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-error-banner');

// Sends one request to the board copy, and throws with the server's answer
// when it is refused.
async function api(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	const text = await answer.text();
	if (!answer.ok) throw new Error(`${method} ${path}: ${answer.status} ${text}`);
	return text ? JSON.parse(text) : null;
}

async function make(name, parentId) {
	return (await api('POST', '/api/tickets', { name, schedule: null, parent: parentId })).id;
}

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

// Made under <parent id>, removed in reverse: three levels, so the header's
// trail hides steps behind "…" whose list reaches the banner, then the probe
// with a child of its own, which is the ticket opened.
const made = [];
try {
	await openBrowser(browserName, scratch);
	await page.setViewport(width, 900);
	made.push(await make(`banner level ${width}`, parent));
	made.push(await make('banner middle level', made[0]));
	made.push(await make('banner inner level', made[1]));
	const level = made[2];
	made.push(await make(`banner probe ${width}`, level));
	const probe = made[3];
	made.push(await make('banner child', probe));
	await page.navigate(`${origin}/#${probe}`);
	await pause(600);
	const rect = async (selector) => {
		const box = await page.evaluate(`(() => { const r = document.querySelector(${JSON.stringify(selector)})?.getBoundingClientRect(); return r ? { x: r.x, y: r.y, w: r.width, h: r.height } : null; })()`);
		if (box === null) throw new Error(`${selector} is not on the page`);
		return box;
	};
	// Clicks the first element that matches `selector` and holds `text`, if
	// given; throws naming it when there is none.
	const press = async (selector, text = null) => {
		const found = await page.evaluate(`(() => { const e = [...document.querySelectorAll(${JSON.stringify(selector)})].find((e) => ${JSON.stringify(text)} === null || e.textContent.trim() === ${JSON.stringify(text)}); e?.click(); return e !== undefined; })()`);
		if (!found) throw new Error(`${selector}${text === null ? '' : ` "${text}"`} is not on the page`);
	};
	const name = '.details h1';
	const search = '.page-header button[aria-label^="Search"]';
	const before = await rect(name);
	const searchBefore = await rect(search);
	const remove = await rect(`button[aria-label="Remove ${probe}"]`);
	await page.pointerTo(remove.x + remove.w / 2, remove.y + remove.h / 2);
	await page.clickAt(remove.x + remove.w / 2, remove.y + remove.h / 2);
	await pause(300);
	await page.clickAt(remove.x + remove.w / 2, remove.y + remove.h / 2);
	await pause(600);
	const alert = await page.evaluate(`[...document.querySelectorAll('[role="alert"]')].map((e) => e.textContent.trim()).join(' | ')`);
	check('the refusal names the ticket', alert.includes(`${probe} still has sub-tickets: remove or move them first.`), alert);
	const hash = await page.evaluate('location.hash');
	check('the ticket stays open', hash === `#${probe}`, hash);
	// How far the name has moved since the press, in whole pixels.
	const nameShift = async () => Math.round((await rect(name)).y - before.y);
	const shift = await nameShift();
	check("the ticket's name does not move", shift === 0, `moved ${shift} px`);
	const searchAfter = await rect(search);
	check(
		'the header buttons do not move',
		searchAfter.x === searchBefore.x && searchAfter.y === searchBefore.y,
		`${searchBefore.x},${searchBefore.y} to ${searchAfter.x},${searchAfter.y}`
	);
	// From 700 px the header stays in place, and the banner lies under it.
	if (width >= 700) {
		const header = await rect('.page-header');
		const banner = await rect('[role="alert"]');
		check('the banner leaves the header in sight', banner.y >= header.y + header.h, `banner top ${banner.y}, header bottom ${header.y + header.h}`);
	}
	// The "…" list the user opens from the header lies over the banner.
	await press('.page-header button[aria-label="Hidden steps"]');
	await pause(300);
	const blocked = await page.evaluate(`[...document.querySelectorAll('.page-header .hidden-list a')].filter((a) => { const r = a.getBoundingClientRect(); return document.elementFromPoint(r.x + 4, r.y + r.height / 2)?.closest('a') !== a; }).map((a) => a.textContent.trim())`);
	check('the hidden steps list lies over the banner', blocked.length === 0, `blocked ${blocked.join(', ')}`);
	await press('.page-header button[aria-label="Hidden steps"]');
	await pause(300);
	// A sidebar opened while the banner shows keeps its Close button free.
	await press('.page-header button[aria-label^="Comments"]');
	await pause(600);
	const close = await rect('button[aria-label="Close the comments"]');
	const closeMet = await page.evaluate(`document.elementFromPoint(${close.x + close.w / 2}, ${close.y + close.h / 2})?.closest('button')?.getAttribute('aria-label') ?? null`);
	check("the comments sidebar's Close takes the pointer", closeMet === 'Close the comments', `met ${closeMet}`);
	await press('button[aria-label="Close the comments"]');
	await pause(600);
	const sideways = await page.evaluate(`document.documentElement.scrollWidth - document.documentElement.clientWidth`);
	check('the page does not scroll sideways', sideways === 0, `${sideways} px`);
	await page.screenshot(join(scratch, `error-banner-${browserName}-${width}.png`));
	await press('[role="alert"] button', 'Dismiss');
	await pause(600);
	const remaining = await page.evaluate(`document.querySelectorAll('[role="alert"]').length`);
	const shiftAfterDismiss = await nameShift();
	check('Dismiss takes the banner away, and nothing moves', remaining === 0 && shiftAfterDismiss === 0, `${remaining} left, moved ${shiftAfterDismiss} px`);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	for (const id of made.toReversed()) {
		try {
			await api('DELETE', `/api/tickets/${id}`);
		} catch (error) {
			report.push(`FAIL cleanup ${id}: ${error.message}`);
		}
	}
	for (const failure of page.failures) report.push(`FAIL ${failure}`);
	console.log(`[${browserName} ${width}]\n` + report.join('\n'));
	page.close?.();
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	process.exit();
}
