// Drives the board in one browser against a fresh server of its own, on port
// 4196 with a new file, then reloads and restarts the server and checks the
// changes are still there: create, rename, move by keys, open, a sub-ticket,
// dates, a description, add and remove comments, remove a ticket.
// Usage: node scenario.mjs chromium|zen
// Profiles and the server's file go in $CHECK_SCRATCH (default: a folder in
// the system's temp directory). It never touches the operator's board.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const [browserName] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-scenario');
mkdirSync(scratch, { recursive: true });
const kanban = fileURLToPath(new URL('../../..', import.meta.url));
const serverBinary = `${kanban}/server/zig-out/bin/server`;
const webBuild = `${kanban}/web/build`;
const origin = 'http://127.0.0.1:4196';
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const log = (...parts) => console.log(`[${browserName}]`, ...parts);

const database = join(scratch, `${browserName}-board.db`);
rmSync(database, { force: true });
rmSync(`${database}-wal`, { force: true });
rmSync(`${database}-shm`, { force: true });

let server = null;
async function startServer() {
	server = spawn(serverBinary, ['--db', database, '--web', webBuild, '--port', '4196'], {
		stdio: ['ignore', 'ignore', 'pipe']
	});
	let text = '';
	await new Promise((resolve, reject) => {
		server.stderr.on('data', (chunk) => {
			text += chunk;
			if (text.includes('listening on')) resolve();
		});
		server.once('exit', (code) => reject(new Error(`server exited ${code}: ${text}`)));
	});
}
async function stopServer() {
	await new Promise((resolve) => {
		server.once('exit', resolve);
		server.kill();
	});
}

// --- browsers -------------------------------------------------------------

async function connect(url) {
	const socket = new WebSocket(url);
	await new Promise((resolve, reject) => {
		socket.onopen = resolve;
		socket.onerror = reject;
	});
	let next = 1;
	const waiting = new Map();
	socket.onmessage = (message) => {
		const data = JSON.parse(message.data);
		if (data.id !== undefined && waiting.has(data.id)) {
			waiting.get(data.id)(data);
			waiting.delete(data.id);
		}
	};
	return (method, params) =>
		new Promise((resolve) => {
			const id = next++;
			waiting.set(id, resolve);
			socket.send(JSON.stringify({ id, method, params }));
		});
}

let browser = null;
let evaluate = null;
let navigate = null;
let reload = null;
let closeTab = async () => {};

async function openChromium() {
	// A headless Chromium may already listen on 9333 (a test browser with its
	// own profile); then this opens its own tab there and closes it after.
	const running = await fetch('http://127.0.0.1:9333/json/version').then(() => true).catch(() => false);
	if (!running) {
		const profile = join(scratch, 'chromium-profile');
		rmSync(profile, { recursive: true, force: true });
		mkdirSync(profile, { recursive: true });
		const shell =
			'/Users/nmcintosh/Library/Caches/ms-playwright/chromium_headless_shell-1228/chrome-headless-shell-mac-arm64/chrome-headless-shell';
		browser = spawn(shell, ['--remote-debugging-port=9333', `--user-data-dir=${profile}`, 'about:blank'], {
			stdio: 'ignore'
		});
	}
	let targets = [];
	for (let attempt = 0; attempt < 50 && targets.length === 0; attempt++) {
		await pause(200);
		targets = await fetch('http://127.0.0.1:9333/json/new?about:blank', { method: 'PUT' })
			.then((answer) => answer.json())
			.then((target) => [target])
			.catch(() => []);
	}
	closeTab = () => fetch(`http://127.0.0.1:9333/json/close/${targets[0].id}`).catch(() => {});
	const send = await connect(targets[0].webSocketDebuggerUrl);
	await send('Page.enable', {});
	evaluate = async (expression) => {
		const answer = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
		if (answer.result.exceptionDetails) {
			throw new Error(answer.result.exceptionDetails.exception?.description ?? 'page error');
		}
		return answer.result.result.value;
	};
	navigate = async (url) => {
		await send('Page.navigate', { url });
		await pause(1500);
	};
	reload = async () => {
		await send('Page.reload', {});
		await pause(1500);
	};
}

async function openZen() {
	const profile = join(scratch, 'zen-profile');
	rmSync(profile, { recursive: true, force: true });
	mkdirSync(profile, { recursive: true });
	browser = spawn(
		'/Applications/Zen.app/Contents/MacOS/zen',
		['--headless', '-no-remote', '-profile', profile, '--remote-debugging-port', '9334'],
		{ stdio: 'ignore' }
	);
	let send = null;
	for (let attempt = 0; attempt < 60 && send === null; attempt++) {
		await pause(500);
		send = await connect('ws://127.0.0.1:9334/session').catch(() => null);
	}
	await send('session.new', { capabilities: {} });
	const tree = await send('browsingContext.getTree', {});
	const context = tree.result.contexts[0].context;
	evaluate = async (expression) => {
		const answer = await send('script.evaluate', {
			expression: `(async () => JSON.stringify(await (${expression})))()`,
			target: { context },
			awaitPromise: true
		});
		if (answer.result?.type === 'exception' || answer.error) {
			throw new Error(answer.result?.exceptionDetails?.text ?? answer.message ?? 'page error');
		}
		const value = answer.result.result.value;
		return value === undefined ? undefined : JSON.parse(value);
	};
	navigate = async (url) => {
		await send('browsingContext.navigate', { context, url, wait: 'complete' });
		await pause(1000);
	};
	reload = async () => {
		await send('browsingContext.reload', { context, wait: 'complete' });
		await pause(1000);
	};
}

// --- the page side ----------------------------------------------------------

const helpers = `(() => {
	const t = {};
	t.wait = async (check, what, ms = 6000) => {
		const end = Date.now() + ms;
		while (Date.now() < end) {
			const value = check();
			if (value) return value;
			await new Promise((resolve) => setTimeout(resolve, 50));
		}
		throw new Error('timed out waiting for ' + what);
	};
	t.type = (field, value) => {
		const prototype = field instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
		Object.getOwnPropertyDescriptor(prototype, 'value').set.call(field, value);
		field.dispatchEvent(new Event('input', { bubbles: true }));
	};
	t.key = (element, key, extra = {}) =>
		element.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...extra }));
	t.card = (id) => document.querySelector('article[aria-label^="' + id + ' "]');
	t.column = (title) => document.querySelector('section.column[aria-label="' + title + '"]');
	t.ids = (title) => [...(t.column(title)?.querySelectorAll('article') ?? [])].map((article) => article.getAttribute('aria-label').split(' ')[0]);
	t.buttonByText = (text, root = document) => [...root.querySelectorAll('button')].find((button) => button.textContent.trim() === text);
	t.create = async (name, id) => {
		const backlog = await t.wait(() => t.column('Backlog'), 'Backlog');
		let field = backlog.querySelector('input[placeholder="Name"]');
		if (field === null) {
			t.buttonByText('+ New ticket', backlog).click();
			field = await t.wait(() => backlog.querySelector('input[placeholder="Name"]'), 'new ticket line');
		}
		t.type(field, name);
		t.key(field, 'Enter');
		await t.wait(() => t.card(id), id);
		t.key(field, 'Escape');
	};
	t.openComments = async () => {
		const toggle = await t.wait(() => document.querySelector('button[aria-controls="comments-panel"]'), 'comments toggle');
		if (toggle.getAttribute('aria-expanded') !== 'true') toggle.click();
		await t.wait(() => document.querySelector('textarea[placeholder="Write a comment"]'), 'comments open');
	};
	window.__t = t;
	return true;
})()`;

async function step(what, expression) {
	log('step:', what);
	const limit = pause(15000).then(() => {
		throw new Error(`no answer from the browser in 15 s: ${what}`);
	});
	const value = await Promise.race([evaluate(expression), limit]);
	log('ok:', what, value === undefined ? '' : `(window focus: ${value})`);
}

async function scenario() {
	await evaluate(helpers);
	await step('board empty', `__t.wait(() => __t.column('Backlog') && __t.ids('Backlog').length === 0 && __t.ids('Done').length === 0, 'empty board')`);
	await step('create TL-1', `__t.create('Browser check', 'TL-1')`);
	await step('create TL-2', `__t.create('Second', 'TL-2')`);
	await step('create TL-3', `__t.create('Third', 'TL-3')`);
	await step(
		'rename TL-1',
		`(async () => {
			document.querySelector('button[aria-label="Edit TL-1"]').click();
			const form = await __t.wait(() => __t.card('TL-1')?.querySelector('form'), 'edit form');
			const name = form.querySelector('input:not([type=date])');
			__t.type(name, 'Browser checked');
			form.requestSubmit();
			await __t.wait(() => document.querySelector('article[aria-label="TL-1 Browser checked"]'), 'renamed TL-1');
		})()`
	);
	await step(
		'move TL-1 to To do (Alt+Right)',
		`(async () => {
			__t.key(document.querySelector('button[aria-label="Move TL-1"]'), 'ArrowRight', { altKey: true });
			await __t.wait(() => __t.ids('To do').includes('TL-1'), 'TL-1 in To do');
		})()`
	);
	await step(
		'move TL-3 above TL-2 (Alt+Up)',
		`(async () => {
			__t.key(document.querySelector('button[aria-label="Move TL-3"]'), 'ArrowUp', { altKey: true });
			await __t.wait(() => __t.ids('Backlog').join() === 'TL-3,TL-2', 'Backlog TL-3,TL-2');
		})()`
	);
	await step(
		'open TL-1',
		`(async () => {
			__t.card('TL-1').querySelector('h3 button').click();
			await __t.wait(() => document.querySelector('section.ticket-view[aria-label="TL-1"]'), 'ticket view');
		})()`
	);
	await step('create sub-ticket TL-4', `__t.create('Sub part', 'TL-4')`);
	await step(
		'set dates on TL-1',
		`(async () => {
			const view = document.querySelector('section.ticket-view');
			view.querySelector('button[aria-label="Edit TL-1"]').click();
			const form = await __t.wait(() => view.querySelector('form'), 'view edit form');
			__t.type(form.querySelector('input[title="Start"]'), '2026-11-24');
			__t.type(form.querySelector('input[title="Due"]'), '2026-11-30');
			form.requestSubmit();
			await __t.wait(() => view.textContent.includes('24/11/2026') && !view.querySelector('form'), 'dates shown');
		})()`
	);
	await step(
		'set description',
		`(async () => {
			__t.buttonByText('Add a description').click();
			const box = await __t.wait(() => document.querySelector('textarea[placeholder="Add a description"]'), 'description box');
			__t.type(box, 'Line one\\nLine two');
			__t.key(box, 'Enter', { metaKey: true });
			// The page saves on blur. A headless window without focus fires no
			// blur event for blur(), so send the one a focused window would.
			if (!document.hasFocus()) {
				console.log('no window focus: sending blur by hand');
				box.dispatchEvent(new FocusEvent('blur'));
			}
			await __t.wait(() => document.querySelector('[id="description-TL-1"]')?.textContent.includes('Line two'), 'description shown');
			return document.hasFocus();
		})()`
	);
	await step(
		'add two comments',
		`(async () => {
			await __t.openComments();
			for (const text of ['Looks good', 'To delete']) {
				const box = await __t.wait(() => document.querySelector('textarea[placeholder="Write a comment"]:not([disabled])'), 'comment box');
				__t.type(box, text);
				(await __t.wait(() => [...document.querySelectorAll('#comments-panel button:not([disabled])')].find((button) => button.textContent.trim() === 'Add'), 'Add button')).click();
				await __t.wait(() => [...document.querySelectorAll('li')].some((item) => item.textContent.includes(text)), 'comment ' + text);
			}
		})()`
	);
	await step(
		'remove the second comment',
		`(async () => {
			const item = [...document.querySelectorAll('li')].find((each) => each.textContent.includes('To delete'));
			item.querySelector('button[aria-label^="Delete the comment"]').click();
			await __t.wait(() => ![...document.querySelectorAll('li')].some((each) => each.textContent.includes('To delete')), 'comment gone');
		})()`
	);
	await step(
		'remove sub-ticket TL-4 from its details, pressed twice',
		`(async () => {
			__t.card('TL-4').querySelector('h3 button').click();
			const remove = await __t.wait(() => document.querySelector('button[aria-label="Remove TL-4"]'), 'Remove TL-4');
			remove.click();
			(await __t.wait(() => document.querySelector('button[aria-label="Remove TL-4? Press again to remove it"]'), 'Remove TL-4?')).click();
			await __t.wait(() => location.hash === '#TL-1' && __t.column('Backlog') && !__t.card('TL-4'), 'back on TL-1, TL-4 gone');
		})()`
	);
}

// The board's state as the page would read it: the top level's tickets column
// by column, each whole from its own level, and their comments (with those of
// every ticket below), oldest first.
const expected = `(async () => {
	const read = (path) => fetch(path).then((answer) => answer.json());
	const top = await read('/api/levels/top');
	const ids = ['backlog', 'todo', 'in_progress', 'done'].flatMap((column) =>
		top.columns[column].cards.map((card) => card.id)
	);
	const tickets = await Promise.all(ids.map(async (id) => (await read('/api/levels/' + id)).parent));
	const pages = await Promise.all(ids.map((id) => read('/api/tickets/' + id + '/comments')));
	const comments = pages
		.flatMap((page) => page.comments)
		.toSorted((first, second) => Number(first.id.slice(2)) - Number(second.id.slice(2)));
	return { tickets, comments: comments.map(({ id, ticketId, text }) => ({ id, ticketId, text })) };
})()`;

function checkState(state, when) {
	const byId = Object.fromEntries(state.tickets.map((ticket) => [ticket.id, ticket]));
	const problems = [];
	if (state.tickets.map((ticket) => ticket.id).join() !== 'TL-3,TL-2,TL-1') {
		problems.push(`top-level tickets column by column are ${state.tickets.map((ticket) => ticket.id).join()}`);
	}
	const first = byId['TL-1'];
	if (first?.name !== 'Browser checked') problems.push(`TL-1 name ${first?.name}`);
	if (first?.column !== 'todo') problems.push(`TL-1 column ${first?.column}`);
	if (first?.schedule?.start !== '2026-11-24' || first?.schedule?.due !== '2026-11-30') problems.push('TL-1 schedule');
	if (first?.description !== 'Line one\nLine two') problems.push(`TL-1 description ${JSON.stringify(first?.description)}`);
	if (JSON.stringify(state.comments) !== JSON.stringify([{ id: 'C-1', ticketId: 'TL-1', text: 'Looks good' }])) {
		problems.push(`comments ${JSON.stringify(state.comments)}`);
	}
	if (problems.length > 0) throw new Error(`${when}: ${problems.join('; ')}`);
	log(`ok: server state ${when}`);
}

const shownAfterReload = `(async () => {
	await __t.wait(() => document.querySelector('section.ticket-view[aria-label="TL-1"]'), 'ticket view after reload');
	await __t.wait(() => document.querySelector('[id="description-TL-1"]')?.textContent.includes('Line two'), 'description after reload');
	await __t.openComments();
	await __t.wait(() => [...document.querySelectorAll('li')].some((item) => item.textContent.includes('Looks good')), 'comment after reload');
	await __t.wait(() => document.querySelector('section.ticket-view').textContent.includes('30/11/2026'), 'dates after reload');
	location.hash = '';
	window.dispatchEvent(new HashChangeEvent('hashchange'));
	await __t.wait(() => __t.ids('To do').join() === 'TL-1' && __t.ids('Backlog').join() === 'TL-3,TL-2', 'top level after reload');
	return true;
})()`;

if (process.argv[4] === 'look') {
	// Opens the page on 4173 and reports what it shows; changes nothing.
	try {
		await openChromium();
		await navigate('http://localhost:4173/');
		await evaluate(helpers);
		const shown = await evaluate(`(async () => {
			await __t.wait(() => __t.column('Backlog'), 'Backlog');
			return {
				columns: [...document.querySelectorAll('section.column')].map((column) => column.getAttribute('aria-label')),
				cards: document.querySelectorAll('article').length,
				newLine: Boolean(__t.buttonByText('+ New ticket')),
				alerts: [...document.querySelectorAll('[role=alert]')].map((alert) => alert.textContent)
			};
		})()`);
		log('shown:', JSON.stringify(shown));
	} catch (error) {
		log('FAIL:', error.message);
		process.exitCode = 1;
	} finally {
		await closeTab();
		browser?.kill();
	}
	process.exit();
}

try {
	log('starting the server');
	await startServer();
	log('server up; opening the browser');
	if (browserName === 'chromium') await openChromium();
	else await openZen();
	log('browser open');
	log('navigate');
	await navigate(`${origin}/`);
	log('navigated');
	await scenario();
	checkState(await evaluate(expected), 'after the changes');
	await reload();
	await evaluate(helpers);
	await evaluate(shownAfterReload);
	log('ok: page shows every change after a reload');
	await stopServer();
	await startServer();
	log('server restarted on the same file');
	await navigate(`${origin}/#TL-1`);
	await evaluate(helpers);
	await evaluate(shownAfterReload);
	checkState(await evaluate(expected), 'after a server restart');
	log('PASS');
} catch (error) {
	log('FAIL:', error.message);
	const dump = await evaluate(`(async () => ({
		view: document.querySelector('section.ticket-view')?.innerText.slice(0, 600),
		boxes: [...document.querySelectorAll('textarea')].map((box) => [box.placeholder, box.value, box.disabled]),
		alerts: [...document.querySelectorAll('[role=alert]')].map((alert) => alert.textContent),
		ticket: (await fetch('/api/levels/TL-1').then((answer) => answer.json())).parent
	}))()`).catch((cause) => 'dump failed: ' + cause.message);
	log('page:', JSON.stringify(dump, null, 1));
	process.exitCode = 1;
} finally {
	await closeTab();
	browser?.kill();
	if (server !== null && server.exitCode === null) await stopServer();
}
