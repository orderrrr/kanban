// Hovers a card with a real pointer, checks the pencil and trash show, clicks
// the trash, and checks the ticket is gone. Also selects cards and checks the
// selected outline is drawn inside the card.
// Usage: node card-controls.mjs chromium|zen <origin> <parent id>
// Run it against a copy of the board (it adds and removes probe tickets
// under <parent id>), never against the operator's board. Profiles go in
// $CHECK_SCRATCH (default: a folder in the system's temp directory).
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [browserName, origin, parent] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-card-controls');
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function api(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	const text = await answer.text();
	return { status: answer.status, body: text ? JSON.parse(text) : null };
}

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

let browser;
let evaluate;
let navigate;
let pointerTo;
let clickAt;
let quickPointerTo;
let pressMoveRelease;

async function openChromium() {
	const profile = join(scratch, 'chromium-profile');
	rmSync(profile, { recursive: true, force: true });
	mkdirSync(profile, { recursive: true });
	const shell =
		'/Users/nmcintosh/Library/Caches/ms-playwright/chromium_headless_shell-1228/chrome-headless-shell-mac-arm64/chrome-headless-shell';
	browser = spawn(shell, ['--remote-debugging-port=9335', `--user-data-dir=${profile}`, 'about:blank'], { stdio: 'ignore' });
	let target = null;
	for (let i = 0; i < 50 && target === null; i++) {
		await pause(200);
		target = await fetch('http://127.0.0.1:9335/json/list')
			.then((a) => a.json())
			.then((list) => list.find((t) => t.type === 'page') ?? null)
			.catch(() => null);
	}
	const send = await connect(target.webSocketDebuggerUrl);
	await send('Page.enable', {});
	await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false });
	evaluate = async (expression) => {
		const a = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
		if (a.result.exceptionDetails) throw new Error(a.result.exceptionDetails.exception?.description);
		return a.result.result.value;
	};
	navigate = async (url) => {
		await send('Page.navigate', { url });
		await pause(1500);
	};
	pointerTo = async (x, y) => {
		await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
		await pause(400);
	};
	pressMoveRelease = async (x, y, x2, y2) => {
		await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
		await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: x2, y: y2, button: 'left', buttons: 1 });
		await pause(200);
		const during = await evaluate(`[...document.querySelectorAll('.visually-hidden')].some((e) => e.textContent.trim() === 'Drop here')`);
		await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: x2, y: y2, button: 'left', clickCount: 1 });
		await pause(300);
		if (during) report.push('FAIL a carry started during the press on the controls');
	};
	quickPointerTo = async (x, y) => {
		await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
		await pause(15);
	};
	clickAt = async (x, y) => {
		await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
		await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
		await pause(800);
	};
}

async function openZen() {
	const profile = join(scratch, 'zen-profile');
	rmSync(profile, { recursive: true, force: true });
	mkdirSync(profile, { recursive: true });
	browser = spawn(
		'/Applications/Zen.app/Contents/MacOS/zen',
		['--headless', '-no-remote', '-profile', profile, '--remote-debugging-port', '9336', '--width', '1440', '--height', '900'],
		{ stdio: 'ignore' }
	);
	let send = null;
	for (let i = 0; i < 60 && send === null; i++) {
		await pause(500);
		send = await connect('ws://127.0.0.1:9336/session').catch(() => null);
	}
	await send('session.new', { capabilities: {} });
	const tree = await send('browsingContext.getTree', {});
	const context = tree.result.contexts[0].context;
	await send('browsingContext.setViewport', { context, viewport: { width: 1440, height: 900 } });
	evaluate = async (expression) => {
		const a = await send('script.evaluate', {
			expression: `(async () => JSON.stringify(await (${expression})))()`,
			target: { context },
			awaitPromise: true
		});
		if (a.result?.type === 'exception' || a.error) throw new Error(a.result?.exceptionDetails?.text ?? a.message);
		const value = a.result.result.value;
		return value === undefined ? undefined : JSON.parse(value);
	};
	navigate = async (url) => {
		await send('browsingContext.navigate', { context, url, wait: 'complete' });
		await pause(1500);
	};
	const act = (actions) =>
		send('input.performActions', { context, actions: [{ type: 'pointer', id: 'mouse', parameters: { pointerType: 'mouse' }, actions }] });
	pointerTo = async (x, y) => {
		await act([{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 }]);
		await pause(400);
	};
	pressMoveRelease = async (x, y, x2, y2) => {
		await act([
			{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 },
			{ type: 'pointerDown', button: 0 },
			{ type: 'pointerMove', x: Math.round(x2), y: Math.round(y2), duration: 100 }
		]);
		await pause(200);
		const during = await evaluate(`[...document.querySelectorAll('.visually-hidden')].some((e) => e.textContent.trim() === 'Drop here')`);
		await act([{ type: 'pointerUp', button: 0 }]);
		await pause(300);
		if (during) report.push('FAIL a carry started during the press on the controls');
	};
	quickPointerTo = async (x, y) => {
		await act([{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 }]);
		await pause(15);
	};
	clickAt = async (x, y) => {
		await act([
			{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 },
			{ type: 'pointerDown', button: 0 },
			{ type: 'pointerUp', button: 0 }
		]);
		await pause(800);
	};
}

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

try {
	if (browserName === 'zen') await openZen();
	else await openChromium();
	const made = await api('POST', '/api/tickets', { name: `probe ${browserName}`, schedule: null, parent });
	const id = made.body.id;
	await navigate(`${origin}/#${parent}`);
	const rect = (selector) =>
		evaluate(`(() => { const r = document.querySelector(${JSON.stringify(selector)})?.getBoundingClientRect(); return r ? { x: r.x, y: r.y, w: r.width, h: r.height } : null; })()`);
	const card = `article[aria-label^="${id} "]`;
	await evaluate(`document.querySelector(${JSON.stringify(card)})?.scrollIntoView({ block: 'center' })`);
	await pause(300);
	const box = await rect(card);
	check('card shows', box !== null);
	// Hover the card's lower half, away from the name.
	await pointerTo(box.x + box.w / 2, box.y + box.h - 6);
	const opacity = await evaluate(`getComputedStyle(document.querySelector(${JSON.stringify(card + ' .actions')})).opacity`);
	check('pencil and trash show on hover', opacity === '1', `opacity ${opacity}`);
	const points = (r) => [
		[r.x + r.w / 2, r.y + r.h / 2],
		[r.x + 2, r.y + 2],
		[r.x + r.w - 2, r.y + 2],
		[r.x + 2, r.y + r.h - 2],
		[r.x + r.w - 2, r.y + r.h - 2]
	];
	const meets = (x, y) =>
		evaluate(`(() => { const e = document.elementFromPoint(${x}, ${y}); return e?.closest('button')?.getAttribute('aria-label') ?? e?.tagName; })()`);
	for (const [label, name] of [['pencil', `Edit ${id}`], ['trash', `Remove ${id}`]]) {
		const r = await rect(`${card} button[aria-label="${name}"]`);
		check(`${label} area is at least 32px`, r.w >= 32 && r.h >= 32, `${r.w}x${r.h}`);
		const met = [];
		for (const [x, y] of points(r)) met.push(await meets(x, y));
		check(`${label}: the pointer meets it everywhere in its area`, met.every((m) => m === name), met.join(', '));
		// A real mouse in 4px steps across the whole area: each point must
		// hover this control, with a pointer cursor and its own tooltip.
		const bad = [];
		for (let y = r.y + 1; y < r.y + r.h - 1; y += 4) {
			for (let x = r.x + 1; x < r.x + r.w - 1; x += 4) {
				await quickPointerTo(x, y);
				const seen = await evaluate(`(() => { const b = document.querySelector('${card} button[aria-label="${name}"]'); const e = document.elementFromPoint(${x}, ${y}); const titled = e?.closest('[title]'); return { hovered: b.matches(':hover'), cursor: getComputedStyle(e).cursor, title: titled?.getAttribute('title') ?? null, own: b.getAttribute('title') }; })()`);
				if (!seen.hovered || seen.cursor !== 'pointer' || seen.title !== seen.own) bad.push(`${Math.round(x - r.x)},${Math.round(y - r.y)}:${seen.hovered ? '' : 'not hovered '}${seen.cursor} "${seen.title}"`);
			}
		}
		check(`${label}: hover, pointer cursor and its own tooltip at every 4px step`, bad.length === 0, bad.slice(0, 4).join('; '));
	}
	// A press on the controls' strip, between the two, then a move: no carry.
	{
		const pencil = await rect(`${card} button[aria-label="Edit ${id}"]`);
		const x = pencil.x + pencil.w + 1;
		const y = pencil.y + pencil.h / 2;
		await pointerTo(x, y);
		await pressMoveRelease(x, y, x - 60, y + 40);
		const carried = await evaluate(`[...document.querySelectorAll('.visually-hidden')].some((e) => e.textContent.trim() === 'Drop here')`);
		const still = await evaluate(`document.querySelector(${JSON.stringify(card)}) !== null`);
		check('a press and move on the controls never carries the card', !carried && still, `carried ${carried}`);
	}
	const trash = await rect(`${card} button[aria-label="Remove ${id}"]`);
	await pointerTo(trash.x + trash.w / 2, trash.y + trash.h / 2);
	const red = await evaluate(`getComputedStyle(document.querySelector('${card} .remove')).color`);
	check('the trash turns red under the pointer', red === 'rgb(207, 34, 46)', red);
	// A click near a corner, where it used to miss.
	await clickAt(trash.x + trash.w - 3, trash.y + trash.h - 3);
	const gone = await evaluate(`document.querySelector(${JSON.stringify(card)}) === null`);
	const server = await api('GET', `/api/tickets/${id}`);
	check('a click on the trash removes the ticket', gone && server.status === 404, `on page gone ${gone}, server ${server.status}`);
	// Selected cards: the outline is drawn inside the card.
	await evaluate(`(async () => { for (const g of [...document.querySelectorAll('[data-column="backlog"] [data-move-handle]')].slice(0, 2)) { g.focus(); g.dispatchEvent(new KeyboardEvent('keydown', { key: ' ', bubbles: true })); await new Promise((r) => setTimeout(r, 50)); } })()`);
	const offset = await evaluate(`getComputedStyle(document.querySelector('article.selected')).outlineOffset`);
	check('a selected card draws its outline inside itself', offset === '-3px', offset);
	if (!gone) await api('DELETE', `/api/tickets/${id}`);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	browser?.kill();
	process.exit();
}
