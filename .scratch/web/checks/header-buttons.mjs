// Checks the header buttons on the real server and a real build, at a phone's
// width, at 750 px and on a desktop: on a ticket, the Decisions and Comments
// buttons sit side by side in the header, each an icon with its count, the
// same height; the Comments button is not beside the ticket's name; the
// trail and the buttons fit the header. It saves a screenshot of each width.
// Usage: node header-buttons.mjs chromium|zen <server binary> <build> <shots dir>
// It starts its own server on port 4196, on a new board in $CHECK_SCRATCH,
// never the operator's, and stops only that server. It exits with 1 when a
// check fails.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, binary, build, shots] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-header-buttons');
const port = '4196';
const origin = `http://localhost:${port}`;

const report = [];
const check = (what, passed) => report.push(`${passed ? 'PASS' : 'FAIL'} ${what}`);

async function call(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: { 'content-type': 'application/json' },
		body: JSON.stringify(body)
	});
	if (!answer.ok) throw new Error(`${method} ${path}: ${answer.status}`);
	return answer.json();
}

async function within(test) {
	const started = Date.now();
	while (Date.now() - started < 5000) {
		if (await page.evaluate(test).catch(() => false)) return true;
		await pause(50);
	}
	return false;
}

// What the page shows of the header buttons, measured in the page.
const measure = `(() => {
	const header = document.querySelector('header');
	const box = (element) => {
		if (!element) return null;
		const r = element.getBoundingClientRect();
		return { x: r.x, y: r.y, width: r.width, height: r.height, text: element.textContent.trim() };
	};
	const decisions = header.querySelector('button[aria-controls="decisions-pane"]');
	const comments = header.querySelector('button[aria-controls="comments-panel"]');
	const details = document.querySelector('[aria-label="Ticket details"]');
	return JSON.stringify({
		decisions: box(decisions),
		comments: box(comments),
		commentsInDetails: !!details?.querySelector('button[aria-controls="comments-panel"]'),
		header: box(header),
		overflow: header.scrollWidth > header.clientWidth
	});
})()`;

mkdirSync(scratch, { recursive: true });
mkdirSync(shots, { recursive: true });
const database = join(scratch, `${browserName}-header-buttons.db`);
for (const suffix of ['', '-wal', '-shm']) rmSync(database + suffix, { force: true });
const server = spawn(binary, ['--db', database, '--port', port, '--web', build], {
	stdio: ['ignore', 'ignore', 'pipe']
});
try {
	await new Promise((resolve, reject) => {
		let text = '';
		const slow = setTimeout(() => reject(new Error('the server did not start in 10 s')), 10000);
		server.stderr.on('data', (chunk) => {
			text += chunk;
			if (!text.includes('listening on')) return;
			clearTimeout(slow);
			resolve();
		});
		server.once('exit', (code) => reject(new Error(`the server exited ${code}: ${text}`)));
	});
	// A ticket with a long name, sub-tickets in two stages, 12 comments and 3
	// open decisions, so the header holds the trail, the progress and counts.
	const options = [
		{ label: 'Yes', cost: 'Some', recommended: true },
		{ label: 'No', cost: 'None', recommended: false }
	];
	const top = await call('POST', '/api/tickets', { name: 'Kanban board', schedule: null, parent: null });
	await call('PUT', `/api/tickets/${top.id}/place`, { column: 'in_progress', index: 0 });
	for (const name of ['Search', 'Ticket colours', 'Live updates']) {
		const sub = await call('POST', '/api/tickets', { name, schedule: null, parent: top.id });
		if (name !== 'Search') await call('PUT', `/api/tickets/${sub.id}/place`, { column: 'done', index: 0 });
	}
	for (let count = 1; count <= 12; count++) {
		await call('POST', `/api/tickets/${top.id}/comments`, { text: `Comment ${count}` });
	}
	for (let count = 1; count <= 3; count++) {
		await call('POST', `/api/tickets/${top.id}/decisions`, {
			question: `Question ${count}?`,
			options,
			askedBy: 'agent-a'
		});
	}
	await openBrowser(browserName, scratch);

	for (const [size, width, height] of [
		['phone', 390, 844],
		['750px', 750, 900],
		['desktop', 1440, 900]
	]) {
		await page.setViewport(width, height);
		await page.navigate('about:blank');
		await page.navigate(`${origin}/#${top.id}`);
		await within(`!!document.querySelector('header button[aria-controls="comments-panel"]')`);
		await pause(500);
		const seen = JSON.parse(await page.evaluate(measure));
		const { decisions, comments } = seen;
		check(`${size}: Decisions and Comments are in the header`, decisions !== null && comments !== null);
		if (decisions === null || comments === null) continue;
		check(`${size}: Decisions shows its count only (${decisions.text})`, decisions.text === '3');
		check(`${size}: Comments shows its count only (${comments.text})`, comments.text === '12');
		check(
			`${size}: they are the same height (${decisions.height}, ${comments.height})`,
			Math.abs(decisions.height - comments.height) < 0.5
		);
		check(
			`${size}: they sit side by side (${decisions.y}, ${comments.y})`,
			Math.abs(decisions.y - comments.y) < 0.5 && comments.x > decisions.x
		);
		if (width < 700) {
			check(
				`${size}: both are at least 44px (${decisions.width}x${decisions.height}, ${comments.width}x${comments.height})`,
				[decisions.width, decisions.height, comments.width, comments.height].every((side) => side >= 44)
			);
		}
		check(`${size}: the Comments button is not beside the name`, !seen.commentsInDetails);
		check(`${size}: the header does not overflow`, !seen.overflow);
		await page.screenshot(join(shots, `${browserName}-${size}.png`));
	}
	await page.setViewport(1440, 900);
	await page.navigate(`${origin}/#`);
	await within(`!!document.querySelector('header button[aria-controls="decisions-pane"]')`);
	await pause(500);
	await page.screenshot(join(shots, `${browserName}-top-level.png`));
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	page.close?.();
	server.kill();
	process.exit();
}
