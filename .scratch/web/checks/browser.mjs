// Opens a headless Chromium or Zen and drives one page with a real pointer,
// for the browser checks in this folder.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

export const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// What a check calls: evaluate, navigate, setViewport, screenshot, pointerTo,
// quickPointerTo, clickAt, pressMoveRelease, press, release, key, type, and
// close. `key` presses one named key (one of `keyCodes`); `type` types text
// into what has focus.
// `press` and `release` hold the left button down between them, so a check
// can move with `quickPointerTo` and look at the page while a card is
// carried. A failure seen during a press is put in `page.failures`.
export const page = { failures: [] };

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


async function openChromium(scratch) {
	const profile = join(scratch, 'chromium-profile');
	rmSync(profile, { recursive: true, force: true });
	mkdirSync(profile, { recursive: true });
	const shell =
		'/Users/nmcintosh/Library/Caches/ms-playwright/chromium_headless_shell-1228/chrome-headless-shell-mac-arm64/chrome-headless-shell';
	page.browser = spawn(shell, ['--remote-debugging-port=9335', `--user-data-dir=${profile}`, 'about:blank'], { stdio: 'ignore' });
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
	page.evaluate = async (expression) => {
		const a = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
		if (a.result.exceptionDetails) throw new Error(a.result.exceptionDetails.exception?.description);
		return a.result.result.value;
	};
	page.setViewport = async (width, height) => {
		await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: width < 600 });
	};
	page.screenshot = async (file) => {
		const shot = await send('Page.captureScreenshot', { format: 'png' });
		writeFileSync(file, Buffer.from(shot.result.data, 'base64'));
	};
	page.navigate = async (url) => {
		await send('Page.navigate', { url });
		await pause(1500);
	};
	page.pointerTo = async (x, y) => {
		await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
		await pause(400);
	};
	page.pressMoveRelease = async (x, y, x2, y2) => {
		await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
		await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: x2, y: y2, button: 'left', buttons: 1 });
		await pause(200);
		const during = await page.evaluate(`[...document.querySelectorAll('.visually-hidden')].some((e) => e.textContent.trim() === 'Drop here')`);
		await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: x2, y: y2, button: 'left', clickCount: 1 });
		await pause(300);
		if (during) page.failures.push('a carry started during the press on the controls');
	};
	page.clickAt = async (x, y) => {
		await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
		await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
		await pause(800);
	};
	// While the button is held, a move must say so, or Chromium sends a move
	// with no button.
	let held = false;
	page.press = async (x, y) => {
		await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
		await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 });
		held = true;
	};
	page.quickPointerTo = async (x, y) => {
		await send('Input.dispatchMouseEvent', held ? { type: 'mouseMoved', x, y, button: 'left', buttons: 1 } : { type: 'mouseMoved', x, y });
		await pause(15);
	};
	page.release = async (x, y) => {
		await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 });
		held = false;
	};
	page.key = async (name) => {
		const { code, windows } = keyCodes[name];
		for (const type of ['rawKeyDown', 'keyUp']) {
			await send('Input.dispatchKeyEvent', { type, key: name, code, windowsVirtualKeyCode: windows });
		}
		await pause(150);
	};
	page.type = async (text) => {
		await send('Input.insertText', { text });
		await pause(150);
	};
}

async function openZen(scratch) {
	const profile = join(scratch, 'zen-profile');
	rmSync(profile, { recursive: true, force: true });
	mkdirSync(profile, { recursive: true });
	page.browser = spawn(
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
	page.evaluate = async (expression) => {
		const a = await send('script.evaluate', {
			expression: `(async () => JSON.stringify(await (${expression})))()`,
			target: { context },
			awaitPromise: true
		});
		if (a.result?.type === 'exception' || a.error) throw new Error(a.result?.exceptionDetails?.text ?? a.message);
		const value = a.result.result.value;
		return value === undefined ? undefined : JSON.parse(value);
	};
	page.setViewport = async (width, height) => {
		await send('browsingContext.setViewport', { context, viewport: { width, height } });
	};
	page.screenshot = async (file) => {
		const shot = await send('browsingContext.captureScreenshot', { context });
		writeFileSync(file, Buffer.from(shot.result.data, 'base64'));
	};
	page.navigate = async (url) => {
		await send('browsingContext.navigate', { context, url, wait: 'complete' });
		await pause(1500);
	};
	const act = (actions) =>
		send('input.performActions', { context, actions: [{ type: 'pointer', id: 'mouse', parameters: { pointerType: 'mouse' }, actions }] });
	page.pointerTo = async (x, y) => {
		await act([{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 }]);
		await pause(400);
	};
	page.pressMoveRelease = async (x, y, x2, y2) => {
		await act([
			{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 },
			{ type: 'pointerDown', button: 0 },
			{ type: 'pointerMove', x: Math.round(x2), y: Math.round(y2), duration: 100 }
		]);
		await pause(200);
		const during = await page.evaluate(`[...document.querySelectorAll('.visually-hidden')].some((e) => e.textContent.trim() === 'Drop here')`);
		await act([{ type: 'pointerUp', button: 0 }]);
		await pause(300);
		if (during) page.failures.push('a carry started during the press on the controls');
	};
	page.quickPointerTo = async (x, y) => {
		await act([{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 }]);
		await pause(15);
	};
	page.clickAt = async (x, y) => {
		await act([
			{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 },
			{ type: 'pointerDown', button: 0 },
			{ type: 'pointerUp', button: 0 }
		]);
		await pause(800);
	};
	page.press = async (x, y) => {
		await act([
			{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 },
			{ type: 'pointerDown', button: 0 }
		]);
	};
	page.release = async (x, y) => {
		await act([
			{ type: 'pointerMove', x: Math.round(x), y: Math.round(y), duration: 0 },
			{ type: 'pointerUp', button: 0 }
		]);
	};
	const keys = (values) =>
		send('input.performActions', {
			context,
			actions: [{ type: 'key', id: 'keyboard', actions: values.flatMap((value) => [
				{ type: 'keyDown', value },
				{ type: 'keyUp', value }
			]) }]
		});
	page.key = async (name) => {
		await keys([keyCodes[name].webdriver]);
		await pause(150);
	};
	page.type = async (text) => {
		await keys([...text]);
		await pause(150);
	};
}

// The keys a check can press, with the codes each protocol wants.
const keyCodes = {
	ArrowLeft: { code: 'ArrowLeft', windows: 37, webdriver: '\uE012' },
	ArrowUp: { code: 'ArrowUp', windows: 38, webdriver: '\uE013' },
	ArrowRight: { code: 'ArrowRight', windows: 39, webdriver: '\uE014' },
	ArrowDown: { code: 'ArrowDown', windows: 40, webdriver: '\uE015' },
	Enter: { code: 'Enter', windows: 13, webdriver: '\uE007' },
	Escape: { code: 'Escape', windows: 27, webdriver: '\uE00C' },
	Tab: { code: 'Tab', windows: 9, webdriver: '\uE004' }
};


export async function openBrowser(name, scratch) {
	if (name === 'zen') await openZen(scratch);
	else await openChromium(scratch);
	page.close = () => page.browser?.kill();
}

// How many looks in a row with no new card end a scroll.
const scrollStillLooksMax = 20;

// Scrolls the list of the column `column` to its end until it holds `target`
// cards or stops growing; gives the count of cards it holds.
export function scrollColumnTo(column, target) {
	const listExpression = `document.querySelector('[data-column="${column}"] > ul')`;
	return scrollUntil(`(() => { const list = ${listExpression}; list.scrollTop = list.scrollHeight; })()`, column, target);
}

// Scrolls the window to its end, where the page scrolls as a whole, until the
// column `column` holds `target` cards or stops growing; gives the count of
// cards it holds.
export function scrollWindowTo(column, target) {
	return scrollUntil('window.scrollTo(0, document.documentElement.scrollHeight)', column, target);
}

// Gives how many cards the column `column` holds in the page.
export function cardsIn(column) {
	return page.evaluate(`document.querySelectorAll('[data-column="${column}"] article').length`);
}

// Runs `scrollExpression` in the page until the column `column` holds
// `target` cards or stops growing; gives the count of cards it holds.
async function scrollUntil(scrollExpression, column, target) {
	let shown = 0;
	let stillLooks = 0;
	while (stillLooks < scrollStillLooksMax) {
		await page.evaluate(scrollExpression);
		await pause(100);
		const cardCount = await cardsIn(column);
		if (cardCount >= target) return cardCount;
		stillLooks = cardCount === shown ? stillLooks + 1 : 0;
		shown = cardCount;
	}
	return shown;
}

