// Checks rolled-up progress on the real server and a real build: a ticket
// moved to Done three levels down changes the bar and the "d/t done" of the
// top card and of the header of each ticket above it, with no reload, and a
// move back changes them back.
// Usage: node rolled-progress.mjs chromium|zen <server binary> <build>
// It starts its own server on port 4193, on a new board in $CHECK_SCRATCH,
// never the operator's. It exits with 1 when a check fails.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, binary, build] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-rolled-progress');
const port = '4193';
const origin = `http://localhost:${port}`;
// How long a change has to show on the open page.
const waitMilliseconds = 3000;

async function call(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: { 'content-type': 'application/json' },
		body: JSON.stringify(body)
	});
	if (!answer.ok) throw new Error(`${method} ${path}: ${answer.status}`);
	return answer.json();
}

// Waits up to `waitMilliseconds` for `test` (page JS) to be true; gives the
// time taken, or null if `test` was not true in that time.
async function within(test) {
	const started = Date.now();
	while (Date.now() - started < waitMilliseconds) {
		// evaluate rejects while the page navigates or reloads; that counts as
		// "not yet".
		if (await page.evaluate(test).catch(() => false)) return Date.now() - started;
		await pause(50);
	}
	return null;
}

const report = [];
const check = (what, waited) => {
	const result = waited === null ? `not in ${waitMilliseconds} ms` : `${waited} ms`;
	report.push(`${waited === null ? 'FAIL' : 'PASS'} ${what} (${result})`);
};

// Gives page JS that is true when the same tab still runs (no reload) and the
// progress bar in `scope` (a CSS selector) shows `done` of `all` done, both in
// its value and in its "d/t done" text.
function shows(scope, done, all) {
	return `(() => {
		const box = document.querySelector(${JSON.stringify(scope)});
		const bar = box?.querySelector('[role=progressbar]');
		if (window.__sameTab !== true || bar === null || bar === undefined) return false;
		const value = bar.getAttribute('aria-valuenow') === '${done}' && bar.getAttribute('aria-valuemax') === '${all}';
		return value && box.textContent.includes('${done}/${all} done');
	})()`;
}

// Opens `hash` on the page and marks the tab, so a reload would show.
async function open(hash) {
	await page.navigate(`${origin}/${hash}`);
	await page.evaluate('window.__sameTab = true');
}

mkdirSync(scratch, { recursive: true });
const database = join(scratch, `${browserName}-rolled-progress.db`);
for (const suffix of ['', '-wal', '-shm']) rmSync(database + suffix, { force: true });
const server = spawn(binary, ['--db', database, '--port', port, '--web', build], {
	stdio: ['ignore', 'ignore', 'pipe']
});
try {
	await new Promise((resolve, reject) => {
		let text = '';
		server.stderr.on('data', (chunk) => {
			text += chunk;
			if (text.includes('listening on')) resolve();
		});
		server.once('error', reject);
		server.once('exit', (code) => reject(new Error(`the server exited ${code}: ${text}`)));
	});
	// Add a chain of four new tickets: the top one, then three levels under it.
	const tickets = [];
	let parent = null;
	for (const name of ['Rolled top', 'Rolled 2', 'Rolled 3', 'Rolled 4']) {
		const ticket = await call('POST', '/api/tickets', { name, schedule: null, parent });
		tickets.push(ticket);
		parent = ticket.id;
	}
	const deepest = tickets[3];
	const moveDeepest = (column) =>
		call('PUT', `/api/tickets/${deepest.id}/place`, { column, index: 0 });
	await openBrowser(browserName, scratch);

	// The top level: the card's bar counts the 3 tickets below it.
	const card = `article[aria-label^="${tickets[0].id} "]`;
	await open('');
	check('the top card counts the 3 tickets below it', await within(shows(card, 0, 3)));
	await moveDeepest('done');
	check('a ticket moved to Done three levels down shows on the top card', await within(shows(card, 1, 3)));
	await moveDeepest('todo');
	check('its move back shows on the top card', await within(shows(card, 0, 3)));

	// Each ticket above the deepest: its header counts the tickets below it.
	for (const [index, ticket] of tickets.slice(0, 3).entries()) {
		const all = 3 - index;
		const header = `[role=group][aria-label="Progress of ${ticket.name}"]`;
		await open(`#${ticket.id}`);
		check(`${ticket.name}'s header counts the ${all} below it`, await within(shows(header, 0, all)));
		await moveDeepest('done');
		check(`the move to Done shows in ${ticket.name}'s header`, await within(shows(header, 1, all)));
		await moveDeepest('todo');
		check(`the move back shows in ${ticket.name}'s header`, await within(shows(header, 0, all)));
	}
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	page.close?.();
	server.kill();
	process.exit();
}
