// Hovers a card with a real pointer, checks the pencil shows beside the ID and
// never covers it, and that the card has no trash. Also selects cards and
// checks the selected outline is drawn inside the card.
// Usage: node card-controls.mjs chromium|zen <origin> <parent id> [width]
// Run it against a copy of the board (it adds and removes probe tickets
// under <parent id>), never against the operator's board. Profiles go in
// $CHECK_SCRATCH (default: a folder in the system's temp directory).
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin, parent, widthText = '1440'] = process.argv.slice(2);
refuseOperatorBoard(origin);
const width = Number(widthText);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-card-controls');

async function api(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	const text = await answer.text();
	return { status: answer.status, body: text ? JSON.parse(text) : null };
}

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

// The probe ticket, removed at the end whatever happens.
let id = null;
try {
	await openBrowser(browserName, scratch);
	await page.setViewport(width, 900);
	const made = await api('POST', '/api/tickets', { name: `probe ${browserName} ${width}`, schedule: null, parent });
	id = made.body.id;
	// On a phone in In progress, the tab a ticket opens on; wider, in Backlog.
	const column = width < 700 ? 'in_progress' : 'backlog';
	await api('PUT', `/api/tickets/${id}/place`, { column, index: 0 });
	await page.navigate(`${origin}/#${parent}`);
	const rect = (selector) =>
		page.evaluate(`(() => { const r = document.querySelector(${JSON.stringify(selector)})?.getBoundingClientRect(); return r ? { x: r.x, y: r.y, w: r.width, h: r.height } : null; })()`);
	const card = `article[aria-label^="${id} "]`;
	await page.evaluate(`document.querySelector(${JSON.stringify(card)})?.scrollIntoView({ block: 'center' })`);
	await pause(300);
	const box = await rect(card);
	check('card shows', box !== null);
	// Hover the card's lower half, away from the name.
	await page.pointerTo(box.x + box.w / 2, box.y + box.h - 6);
	const opacity = await page.evaluate(`getComputedStyle(document.querySelector(${JSON.stringify(card + ' button[aria-label="Edit ' + id + '"]')})).opacity`);
	check('the pencil shows on hover', opacity === '1', `opacity ${opacity}`);
	const points = (r) => [
		[r.x + r.w / 2, r.y + r.h / 2],
		[r.x + 2, r.y + 2],
		[r.x + r.w - 2, r.y + 2],
		[r.x + 2, r.y + r.h - 2],
		[r.x + r.w - 2, r.y + r.h - 2]
	];
	const meets = (x, y) =>
		page.evaluate(`(() => { const e = document.elementFromPoint(${x}, ${y}); return e?.closest('button')?.getAttribute('aria-label') ?? e?.tagName; })()`);
	{
		const pencil = await rect(`${card} button[aria-label="Edit ${id}"]`);
		const grip = await rect(`${card} button[aria-label="Move ${id}"]`);
		const apart = pencil.x >= grip.x + grip.w || pencil.x + pencil.w <= grip.x || pencil.y >= grip.y + grip.h || pencil.y + pencil.h <= grip.y;
		check('the pencil does not cover the ID', apart, `ID ${grip.x},${grip.y} ${grip.w}x${grip.h}, pencil ${pencil.x},${pencil.y} ${pencil.w}x${pencil.h}`);
		const seen = await page.evaluate(`(() => { const g = document.querySelector('${card} button[aria-label="Move ${id}"]'); const r = g.getBoundingClientRect(); const e = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2); return { top: e === g, opacity: getComputedStyle(g).opacity }; })()`);
		check('the ID stays readable while the card is hovered', seen.top && seen.opacity === '1', `on top ${seen.top}, opacity ${seen.opacity}`);
		const trashes = await page.evaluate(`document.querySelectorAll('${card} button[aria-label^="Remove"]').length`);
		check('the card has no trash', trashes === 0, `${trashes} found`);
	}
	{
		const name = `Edit ${id}`;
		const r = await rect(`${card} button[aria-label="${name}"]`);
		check('pencil area is at least 32px', r.w >= 32 && r.h >= 32, `${r.w}x${r.h}`);
		const met = [];
		for (const [x, y] of points(r)) met.push(await meets(x, y));
		check('pencil: the pointer meets it everywhere in its area', met.every((m) => m === name), met.join(', '));
		// A real mouse in 4px steps across the whole area: each point must
		// hover this control, with a pointer cursor and its own tooltip.
		const bad = [];
		for (let y = r.y + 1; y < r.y + r.h - 1; y += 4) {
			for (let x = r.x + 1; x < r.x + r.w - 1; x += 4) {
				await page.quickPointerTo(x, y);
				const seen = await page.evaluate(`(() => { const b = document.querySelector('${card} button[aria-label="${name}"]'); const e = document.elementFromPoint(${x}, ${y}); const titled = e?.closest('[title]'); return { hovered: b.matches(':hover'), cursor: getComputedStyle(e).cursor, title: titled?.getAttribute('title') ?? null, own: b.getAttribute('title') }; })()`);
				if (!seen.hovered || seen.cursor !== 'pointer' || seen.title !== seen.own) bad.push(`${Math.round(x - r.x)},${Math.round(y - r.y)}:${seen.hovered ? '' : 'not hovered '}${seen.cursor} "${seen.title}"`);
			}
		}
		check('pencil: hover, pointer cursor and its own tooltip at every 4px step', bad.length === 0, bad.slice(0, 4).join('; '));
	}
	// A press on the pencil, then a move: no carry.
	{
		const pencil = await rect(`${card} button[aria-label="Edit ${id}"]`);
		const x = pencil.x + pencil.w / 2;
		const y = pencil.y + pencil.h / 2;
		await page.pointerTo(x, y);
		await page.pressMoveRelease(x, y, x - 60, y + 40);
		const carried = await page.evaluate(`[...document.querySelectorAll('.visually-hidden')].some((e) => e.textContent.trim() === 'Drop here')`);
		const still = await page.evaluate(`document.querySelector(${JSON.stringify(card)}) !== null`);
		check('a press and move on the pencil never carries the card', !carried && still, `carried ${carried}`);
	}
	await page.screenshot(join(scratch, `card-controls-${browserName}-${width}.png`));
	// Selected cards: the outline is drawn inside the card.
	await page.evaluate(`(async () => { for (const g of [...document.querySelectorAll('[data-column="${column}"] [data-move-handle]')].slice(0, 2)) { g.focus(); g.dispatchEvent(new KeyboardEvent('keydown', { key: ' ', bubbles: true })); await new Promise((r) => setTimeout(r, 50)); } })()`);
	const offset = await page.evaluate(`getComputedStyle(document.querySelector('article.selected')).outlineOffset`);
	check('a selected card draws its outline inside itself', offset === '-3px', offset);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	if (id !== null) await api('DELETE', `/api/tickets/${id}`);
	for (const failure of page.failures) report.push(`FAIL ${failure}`);
	console.log(`[${browserName} ${width}]\n` + report.join('\n'));
	page.close?.();
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	process.exit();
}
