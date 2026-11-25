// Checks the shared sidebar on the real server and a real build: a press
// outside the comments sidebar, and outside the decisions pane, closes it and
// does nothing else; a click just after a sidebar closes, while it still slides
// out, goes where it was meant; and a comment's ticket link, followed with the
// sidebar open, leaves one sidebar on the page, not the old view's as well.
// Usage: node sidebars.mjs chromium|zen <server binary> <build>
// It starts its own server on port 4195, on a new board in $CHECK_SCRATCH,
// never the operator's. It exits with 1 when a check fails.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, binary, build] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-sidebars');
const port = '4195';
const origin = `http://localhost:${port}`;
const waitMilliseconds = 3000;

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
	while (Date.now() - started < waitMilliseconds) {
		if (await page.evaluate(test).catch(() => false)) return true;
		await pause(50);
	}
	return false;
}

// Gives the centre of the element that `find` (page JS) gives.
async function centre(find) {
	const box = await page.evaluate(`(() => {
		const element = ${find};
		if (!element) return null;
		const r = element.getBoundingClientRect();
		return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
	})()`);
	if (box === null) throw new Error(`nothing at ${find}`);
	return box;
}

async function clickOn(find) {
	const { x, y } = await centre(find);
	await page.clickAt(x, y);
}

const button = (text) =>
	`[...document.querySelectorAll('button')].find((b) => b.textContent.trim().startsWith(${JSON.stringify(text)}))`;
const commentsButton = `document.querySelector('button[aria-controls="comments-panel"]')`;
const sidebars = `document.querySelectorAll('aside.sidebar, aside[id="comments-panel"], aside[id="decisions-pane"]').length`;

mkdirSync(scratch, { recursive: true });
const database = join(scratch, `${browserName}-sidebars.db`);
for (const suffix of ['', '-wal', '-shm']) rmSync(database + suffix, { force: true });
const server = spawn(binary, ['--db', database, '--port', port, '--web', build], {
	stdio: ['ignore', 'ignore', 'pipe']
});
try {
	await new Promise((resolve, reject) => {
		let text = '';
		const slow = setTimeout(() => {
			server.kill();
			reject(new Error('the server did not start in 10 s'));
		}, 10000);
		server.stderr.on('data', (chunk) => {
			text += chunk;
			if (!text.includes('listening on')) return;
			clearTimeout(slow);
			resolve();
		});
		server.once('exit', (code) => reject(new Error(`the server exited ${code}: ${text}`)));
	});
	// A ticket in progress with one sub-ticket, and a comment on the sub-ticket.
	const top = await call('POST', '/api/tickets', { name: 'Sidebar top', schedule: null, parent: null });
	await call('PUT', `/api/tickets/${top.id}/place`, { column: 'in_progress', index: 0 });
	const sub = await call('POST', '/api/tickets', { name: 'Sidebar sub', schedule: null, parent: top.id });
	await call('POST', `/api/tickets/${sub.id}/comments`, { text: 'On the sub-ticket.' });
	await openBrowser(browserName, scratch);

	for (const [size, width, height] of [
		['desktop', 1440, 900],
		['phone', 390, 844]
	]) {
		await page.setViewport(width, height);
		await page.navigate('about:blank');
		await page.navigate(`${origin}/#${top.id}`);
		await page.evaluate('window.__sameTab = true');

		// The comments: a press outside, on the sub-ticket's name, only closes.
		await clickOn(commentsButton);
		check(`${size}: the comments open`, await within(`!!document.getElementById('comments-panel')`));
		await pause(400);
		if (width >= 700) {
			await clickOn(button('Sidebar sub'));
			check(
				`${size}: a press outside closes the comments and opens no ticket`,
				await within(`!document.getElementById('comments-panel') && location.hash === '#${top.id}'`)
			);
		} else {
			// On a phone a sidebar covers the screen, header included.
			await clickOn(`document.querySelector('button[aria-label="Close the comments"]')`);
			await within(`!document.getElementById('comments-panel')`);
		}

		// The decisions pane: the same.
		await clickOn(`document.querySelector('button[aria-controls="decisions-pane"]')`);
		check(`${size}: the decisions pane opens`, await within(`!!document.getElementById('decisions-pane')`));
		await pause(400);
		if (width >= 700) {
			await clickOn(button('Sidebar sub'));
			check(
				`${size}: a press outside closes the decisions pane and opens no ticket`,
				await within(`!document.getElementById('decisions-pane') && location.hash === '#${top.id}'`)
			);
		} else {
			await clickOn(`document.querySelector('button[aria-label="Close decisions"]')`);
		}
	}

	// A click just after a close, while the sidebar slides out, is not eaten.
	await page.setViewport(1440, 900);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/#${top.id}`);
	await clickOn(commentsButton);
	await within(`!!document.getElementById('comments-panel')`);
	await pause(400);
	const close = await centre(`document.querySelector('button[aria-label="Close the comments"]')`);
	const name = await centre(button('Sidebar sub'));
	await page.press(close.x, close.y);
	await page.release(close.x, close.y);
	await page.press(name.x, name.y);
	await page.release(name.x, name.y);
	check(
		'a click on a ticket just after the comments close opens it',
		await within(`location.hash === '#${sub.id}'`)
	);

	// Closed and opened again while it slides out, a sidebar still closes on a
	// press outside.
	await page.navigate('about:blank');
	await page.navigate(`${origin}/#${top.id}`);
	await page.evaluate('window.__sameTab = true');
	await clickOn(commentsButton);
	await within(`!!document.getElementById('comments-panel')`);
	await pause(400);
	const toggle = await centre(commentsButton);
	await page.press(toggle.x, toggle.y);
	await page.release(toggle.x, toggle.y);
	await page.press(toggle.x, toggle.y);
	await page.release(toggle.x, toggle.y);
	await pause(400);
	check('a sidebar closed and opened again quickly is open', await within(`!!document.getElementById('comments-panel')`));
	await clickOn(button('Sidebar sub'));
	check(
		'it still closes on a press outside, which opens no ticket',
		await within(`!document.getElementById('comments-panel') && location.hash === '#${top.id}'`)
	);

	// A comment's ticket link with the comments open leaves one sidebar.
	await page.navigate('about:blank');
	await page.navigate(`${origin}/#${top.id}`);
	await clickOn(commentsButton);
	await within(`!!document.querySelector('#comments-panel li')`);
	await pause(400);
	const link = await centre(
		`[...document.querySelectorAll('#comments-panel button')].find((b) => b.textContent.trim() === 'Sidebar sub')`
	);
	await page.press(link.x, link.y);
	await page.release(link.x, link.y);
	await pause(60);
	const during = await page.evaluate(`[${sidebars}, document.querySelectorAll('.view').length]`);
	check(
		`following a comment's ticket link leaves one sidebar and one view (saw ${during})`,
		during[0] === 1 && during[1] === 1
	);
	check('it opens the sub-ticket', await within(`location.hash === '#${sub.id}'`));
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	page.close?.();
	server.kill();
	process.exit();
}
