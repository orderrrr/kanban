// Checks the line that adds a ticket, with a real mouse:
// - at 390 px (a phone), on every stage tab, one "+ New ticket" line shows
//   under the tabs, in sight without a scroll, and none in the stage shown;
// - a ticket added there from the In progress tab goes to Backlog, under the
//   open ticket;
// - at 750 and 1440 px, the one line is at the end of Backlog.
// Usage: node phone-new-ticket.mjs chromium|zen <origin>
// It makes a probe ticket with sub-tickets at the top level and removes them,
// so run it against a copy of the board, never the operator's. Profiles and
// screenshots go in $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-phone-new-ticket');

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

// Gives each "+ New ticket" line: whether it is in sight, and the stage
// whose column holds it, or null when no column does.
const lines = () =>
	page.evaluate(`[...document.querySelectorAll('button')]
		.filter((button) => button.textContent.trim() === '+ New ticket')
		.map((button) => {
			const rect = button.getBoundingClientRect();
			return {
				inSight: rect.top >= 0 && rect.bottom <= innerHeight,
				column: button.closest('[data-column]')?.dataset.column ?? null,
				x: rect.left + rect.width / 2,
				y: rect.top + rect.height / 2
			};
		})`);

// Opens the probe afresh at the given size, so no scroll is left from before.
async function openProbe(id, width, height) {
	await page.setViewport(width, height);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/#${id}`);
	await pause(1000);
}

const made = [];

try {
	const probe = await call('POST', '/api/tickets', { name: 'New ticket probe', schedule: null, parent: null });
	made.push(probe.id);
	await call('PUT', `/api/tickets/${probe.id}/description`, {
		description: 'A probe for the line that adds a ticket.\n\nIt has three sub-tickets in each stage.'
	});
	for (const column of ['backlog', 'todo', 'in_progress', 'done']) {
		for (let index = 0; index < 3; index++) {
			const ticket = await call('POST', '/api/tickets', {
				name: `${column} ${index + 1}`,
				schedule: null,
				parent: probe.id
			});
			made.unshift(ticket.id);
			await call('PUT', `/api/tickets/${ticket.id}/place`, { column, index });
		}
	}
	await openBrowser(browserName, scratch);

	await openProbe(probe.id, 390, 844);
	await page.screenshot(join(scratch, `phone-fixture-${browserName}.png`));
	for (const stage of ['In progress', 'Backlog', 'To do', 'Done']) {
		await page.evaluate(
			`[...document.querySelectorAll('[role="tab"]')].find((tab) => tab.textContent.trim().startsWith(${JSON.stringify(stage)})).click()`
		);
		await pause(300);
		const found = await lines();
		check(
			`on the ${stage} tab, one line, under the tabs and in sight`,
			found.length === 1 && found[0].column === null && found[0].inSight,
			JSON.stringify(found.map(({ inSight, column }) => ({ inSight, column })))
		);
	}

	// Added from the In progress tab.
	await page.evaluate(
		`[...document.querySelectorAll('[role="tab"]')].find((tab) => tab.textContent.trim().startsWith('In progress')).click()`
	);
	await pause(300);
	const [line] = await lines();
	await page.clickAt(line.x, line.y);
	await pause(300);
	const backlogBefore = await page.evaluate(
		`document.querySelector('#stage-tab-backlog').textContent.replace(/\\D/g, '')`
	);
	await page.evaluate(`(() => {
		const field = document.activeElement;
		field.value = 'Added on In progress';
		field.dispatchEvent(new Event('input', { bubbles: true }));
		field.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
	})()`);
	await pause(800);
	await page.screenshot(join(scratch, `phone-top-${browserName}.png`));
	const level = await call('GET', `/api/levels/${probe.id}`);
	const added = level.columns.backlog.cards.find((card) => card.name === 'Added on In progress');
	if (added !== undefined) made.unshift(added.id);
	check('the ticket added from the In progress tab is in Backlog, under the probe', added !== undefined);
	const backlogAfter = await page.evaluate(
		`document.querySelector('#stage-tab-backlog').textContent.replace(/\\D/g, '')`
	);
	check(
		'the Backlog tab counts one more',
		Number(backlogAfter) === Number(backlogBefore) + 1,
		`${backlogBefore} to ${backlogAfter}`
	);

	for (const width of [750, 1440]) {
		await openProbe(probe.id, width, 900);
		const found = await lines();
		check(
			`at ${width} px, one line, at the end of Backlog`,
			found.length === 1 && found[0].column === 'backlog',
			JSON.stringify(found.map(({ column }) => column))
		);
	}
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	// A ticket already gone is what the clean-up wants, so a refused remove is fine.
	for (const id of made) await call('DELETE', `/api/tickets/${id}`).catch(() => {});
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
