// Checks the decisions pane on the real server and a real build, in two open
// pages: an agent asks through MCP, and the header count, the card line and
// the pane show it in both pages with no reload; the operator decides by an
// option and by an "Other" answer and the count drops in both pages; an
// agent's recorded decision shows under Decided with Reopen; Reopen moves it
// back to Open. It runs at 1440x900 and at 390x844, each on a new board, and
// takes screenshots, with one of the approved mockup, for comparing.
// Usage: node decisions.mjs chromium|zen <server binary> <build> <out dir>
// It starts its own server on port 4194, on a new board in $CHECK_SCRATCH,
// never the operator's. The second page is the same board in a window the
// main page opens (the server refuses to be framed), with its own event
// stream. It exits with 1 when a check fails.
import { spawn } from 'node:child_process';
import { appendFileSync, copyFileSync, mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, binary, build, out] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-decisions');
const port = '4194';
const origin = `http://localhost:${port}`;
const here = dirname(fileURLToPath(import.meta.url));
// How long a change has to show on a page.
const waitMilliseconds = 3000;

const report = [];
const check = (what, waited) => {
	const result = waited === null ? `not in ${waitMilliseconds} ms` : `${waited} ms`;
	report.push(`${waited === null ? 'FAIL' : 'PASS'} ${what} (${result})`);
};

async function call(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	if (!answer.ok) throw new Error(`${method} ${path}: ${answer.status} ${await answer.text()}`);
	const text = await answer.text();
	return text ? JSON.parse(text) : null;
}

// Calls the MCP tool `name`, as an agent would, and gives its JSON result.
async function tool(name, args) {
	const version = '2026-07-28';
	const answer = await fetch(`${origin}/mcp`, {
		method: 'POST',
		headers: {
			'content-type': 'application/json',
			accept: 'application/json, text/event-stream',
			'mcp-protocol-version': version,
			'mcp-method': 'tools/call',
			'mcp-name': name
		},
		body: JSON.stringify({
			jsonrpc: '2.0',
			id: 1,
			method: 'tools/call',
			params: {
				name,
				arguments: args,
				_meta: {
					'io.modelcontextprotocol/protocolVersion': version,
					'io.modelcontextprotocol/clientCapabilities': {}
				}
			}
		})
	});
	const text = await answer.text();
	if (!answer.ok || text.includes('"isError":true') || text.includes('"error"')) {
		throw new Error(`MCP ${name}: ${answer.status} ${text.slice(0, 300)}`);
	}
	return JSON.parse(JSON.parse(text).result.content[0].text);
}

// Makes a ticket under `parent` at the end of `column`.
async function make(name, parent, column) {
	const ticket = await call('POST', '/api/tickets', { name, schedule: null, parent });
	const level = await call('GET', `/api/levels/${parent ?? 'top'}`);
	const index = level.columns[column].cards.length;
	await call('PUT', `/api/tickets/${ticket.id}/place`, { column, index });
	return ticket.id;
}

// Waits up to `waitMilliseconds` for `test` (page JS) to be true; gives the
// time taken, or null if it was not true in that time.
async function within(test) {
	const started = Date.now();
	while (Date.now() - started < waitMilliseconds) {
		// evaluate rejects while the page navigates; that counts as "not yet".
		if (await page.evaluate(test).catch(() => false)) return Date.now() - started;
		await pause(50);
	}
	return null;
}

// Gives page JS that is true when `test`, run on a page's document `d`, holds
// on the main page and on the second, and neither has reloaded.
function onBoth(test) {
	return `(() => {
		const pages = [window, window.__second].filter(Boolean);
		if (pages.length !== 2 || pages.some((w) => w.__sameTab !== true)) return false;
		return pages.every((w) => ((d) => ${test})(w.document));
	})()`;
}

function onMain(test) {
	return `(() => window.__sameTab === true && ((d) => ${test})(document))()`;
}

// Page JS (with the document `d`) for the header's count.
const headerSays = (label) =>
	`d.querySelector('button[aria-controls="decisions-pane"]')?.getAttribute('aria-label') === ${JSON.stringify(label)}`;
// Page JS for whether the card of `id` shows its "Waiting on a decision".
const cardWaits = (id) =>
	`[...(d.querySelector('article[aria-label^="${id} "]')?.querySelectorAll('button') ?? [])].some((b) => b.textContent.trim() === 'Waiting on a decision')`;
// Page JS for whether the pane lists a decision with `question`.
const paneLists = (question) =>
	`[...d.querySelectorAll('#decisions-pane article h3')].some((h) => h.textContent.trim() === ${JSON.stringify(question)})`;

// Clicks, with the real pointer, the main page's element that `find` (page JS
// giving an element) gives, after scrolling it into view.
async function clickOn(find) {
	const box = await page.evaluate(`(() => {
		const element = ${find};
		if (!element) return null;
		element.scrollIntoView({ block: 'center' });
		const r = element.getBoundingClientRect();
		return { x: r.x + r.width / 2, y: r.y + r.height / 2 };
	})()`);
	if (box === null) throw new Error(`nothing to click: ${find}`);
	await page.clickAt(box.x, box.y);
}

const button = (scope, text) =>
	`[...document.querySelectorAll('${scope} button')].find((b) => b.textContent.trim().startsWith(${JSON.stringify(text)}))`;
const decisionIn = (question) =>
	`[...document.querySelectorAll('#decisions-pane article')].find((a) => a.querySelector('h3')?.textContent.trim() === ${JSON.stringify(question)})`;

async function startServer(database) {
	for (const suffix of ['', '-wal', '-shm', '.log']) rmSync(database + suffix, { force: true });
	const server = spawn(binary, ['--db', database, '--port', port, '--web', build], {
		stdio: ['ignore', 'ignore', 'pipe']
	});
	server.on('exit', (code, signal) => appendFileSync(`${database}.log`, `exit ${code} ${signal}\n`));
	await new Promise((resolve, reject) => {
		let text = '';
		const slow = setTimeout(() => {
			server.kill();
			reject(new Error(`the server did not start in 10 s: ${text}`));
		}, 10000);
		server.stderr.on('data', (chunk) => {
			// The whole log stays beside the board, for a failure after the start.
			appendFileSync(`${database}.log`, chunk);
			text += chunk;
			if (!text.includes('listening on')) return;
			// A server that started must not be stopped by the timer below.
			clearTimeout(slow);
			resolve();
		});
		server.once('error', reject);
		server.once('exit', (code) => reject(new Error(`the server exited ${code}: ${text}`)));
	});
	return server;
}

const diskQuestion = 'Where should the full-size test board go?';
const headerQuestion = 'Should "N sub-tickets" count every ticket below, like the bar?';
const recordedQuestion = 'What should the removed routes answer?';

// Runs the whole scenario at one size, on a new board.
async function scenario(size, width, height) {
	const shot = (name) => page.screenshot(join(out, `${browserName}-${size}-${name}.png`));
	const server = await startServer(join(scratch, `${browserName}-${size}-decisions.db`));
	try {
		// The mockup's level: M21 under Kanban, its cards in To do and Done.
		const kanban = await make('Kanban', null, 'in_progress');
		const m21 = await make('M21: proof of scale', kanban, 'in_progress');
		const cards = {};
		for (const name of ['M21.5: full-size seed', 'M21.6: one-level seed', 'M21.7: file cache and disk check', 'M21.8: server process']) {
			cards[name] = await make(name, m21, 'todo');
		}
		for (const name of ['M21.1: bench step', 'M21.2: percentiles', 'M21.3: targets', 'M21.4: board shape']) {
			await make(name, m21, 'done');
		}
		const cache = cards['M21.7: file cache and disk check'];
		const seed = cards['M21.5: full-size seed'];
		// The disk question sits two levels below the M21.7 card.
		const disk = await make('Disk check', cache, 'todo');
		const free = await make('Free space', disk, 'todo');

		await page.setViewport(width, height);
		await page.navigate('about:blank');
		await page.navigate(`${origin}/#${m21}`);
		// A real click opens the second window, so no popup blocker stops it.
		await page.evaluate(`(() => {
			window.__sameTab = true;
			const opener = document.createElement('button');
			opener.id = 'open-second';
			opener.textContent = 'Open the second page';
			opener.style.cssText = 'position: fixed; left: 0; top: 0; z-index: 99999; width: 200px; height: 40px';
			opener.addEventListener('click', () => {
				window.__second = window.open(location.href, 'second', 'width=${width},height=${height}');
				opener.remove();
			});
			document.body.append(opener);
			return true;
		})()`);
		await page.clickAt(100, 20);
		const loaded = await within(`(() => {
			const w = window.__second;
			if (!w || w.document.readyState !== 'complete' || !w.location.href.startsWith(location.origin)) return false;
			if (!w.document.querySelector('button[aria-controls="decisions-pane"]')) return false;
			w.__sameTab = true;
			return true;
		})()`);
		check(`${size}: the second page opens`, loaded);
		// A phone shows one stage at a time; the cards are in To do.
		if (width < 700) {
			await clickOn(button('[role=tablist]', 'To do'));
			await page.evaluate(`([...window.__second.document.querySelectorAll('[role=tablist] button')].find((b) => b.textContent.trim().startsWith('To do')).click(), true)`);
		}
		check(`${size}: both pages show M21 with no decision`, await within(onBoth(`${headerSays('Decisions')} && !!d.querySelector('article[aria-label^="${cache} "]')`)));
		// The second page's pane is open before any question comes.
		await page.evaluate(`(window.__second.document.querySelector('button[aria-controls="decisions-pane"]').click(), true)`);
		check(`${size}: the second page's pane is open and empty`, await within(`window.__second.document.querySelector('#decisions-pane')?.textContent.includes('Nothing is waiting on you.') === true`));

		// An agent asks two questions through MCP.
		await tool('ask_decision', {
			ticket_id: free,
			question: diskQuestion,
			options: [
				{ label: 'Default folder on this disk', cost: 'Needs about 15 GB free; 36 GB is free now.', recommended: true },
				{ label: 'Another disk with --dir', cost: 'A slower disk makes the numbers worse than real use.', recommended: false },
				{ label: 'A smaller board', cost: 'The 10,000,000-comment target stays unproven.', recommended: false }
			],
			asked_by: 'work-server'
		});
		await tool('ask_decision', {
			ticket_id: seed,
			question: headerQuestion,
			options: [
				{ label: 'Keep the direct count', cost: 'It names the tickets on the level below.', recommended: true },
				{ label: 'Count every ticket below', cost: 'Matches the bar, but no longer matches the columns.', recommended: false }
			],
			asked_by: 'work-3256'
		});
		check(`${size}: the header counts 2 open in both pages`, await within(onBoth(headerSays('Decisions, 2 open'))));
		check(
			`${size}: both questions arrive in the second page's open pane`,
			await within(`((d) => ${paneLists(diskQuestion)} && ${paneLists(headerQuestion)})(window.__second.document)`)
		);
		check(`${size}: the M21.7 card waits, for a question two levels below it, in both pages`, await within(onBoth(cardWaits(cache))));
		check(`${size}: the M21.5 card waits in both pages`, await within(onBoth(cardWaits(seed))));
		const quiet = cards['M21.8: server process'];
		check(`${size}: a card with none does not wait`, await within(onBoth(`!!d.querySelector('article[aria-label^="${quiet} "]') && !(${cardWaits(quiet)})`)));

		// The card line opens the pane on that card's ticket.
		await clickOn(`[...document.querySelectorAll('article[aria-label^="${cache} "] button')].find((b) => b.textContent.trim() === 'Waiting on a decision')`);
		check(
			`${size}: the card line opens the pane titled with M21.7`,
			await within(onMain(`d.querySelector('#decisions-pane h2')?.textContent.trim() === 'Decisions · M21.7: file cache and disk check ${cache}' && ${paneLists(diskQuestion)} && !(${paneLists(headerQuestion)})`))
		);
		await pause(400);
		await shot('1-card-scope');

		// The header's button opens the pane on the level, in both pages. On a
		// phone the pane covers the header, so it is closed first.
		if (width < 700) await clickOn(`document.querySelector('button[aria-label="Close decisions"]')`);
		await clickOn(`document.querySelector('button[aria-controls="decisions-pane"]')`);
		check(
			`${size}: the header's button shows both questions on the level, in both pages`,
			await within(onBoth(`d.querySelector('#decisions-pane h2')?.textContent.trim() === 'Decisions' && ${paneLists(diskQuestion)} && ${paneLists(headerQuestion)}`))
		);
		await pause(400);
		await shot('2-level-pane');

		// The operator decides by an option.
		await clickOn(`[...${decisionIn(diskQuestion)}.querySelectorAll('button')].find((b) => b.textContent.includes('Default folder on this disk'))`);
		check(`${size}: an option decided: 1 open in both pages`, await within(onBoth(headerSays('Decisions, 1 open'))));
		check(`${size}: it leaves Open in both panes and the M21.7 line goes`, await within(onBoth(`!(${paneLists(diskQuestion)}) && !(${cardWaits(cache)})`)));

		// The operator decides by an "Other" answer.
		await page.evaluate(`(() => {
			const box = ${decisionIn(headerQuestion)}.querySelector('textarea');
			box.focus();
			box.value = 'Count both: direct and every ticket below';
			box.dispatchEvent(new Event('input', { bubbles: true }));
			return true;
		})()`);
		await pause(300);
		await clickOn(button('#decisions-pane', 'Use this answer'));
		check(`${size}: an Other answer decided: none open in both pages`, await within(onBoth(`${headerSays('Decisions')} && !(${cardWaits(seed)})`)));
		check(`${size}: both panes say nothing is waiting`, await within(onBoth(`d.querySelector('#decisions-pane')?.textContent.includes('Nothing is waiting on you.')`)));

		// An agent records its own decision; it shows under Decided with Reopen.
		await tool('record_decision', {
			ticket_id: cards['M21.6: one-level seed'],
			question: recordedQuestion,
			options: [
				{ label: '400, like any unknown route', cost: 'Clients see the same answer as for a typo.', recommended: true },
				{ label: '410 Gone', cost: 'A new code for one release.', recommended: false }
			],
			agent: 'work-kanban',
			answer: { option: 0 },
			note: ''
		});
		await clickOn(`document.getElementById('decisions-tab-decided')`);
		check(
			`${size}: the recorded decision shows under Decided, by the agent, with Reopen`,
			await within(onMain(`(() => { const a = [...d.querySelectorAll('#decisions-pane article')].find((x) => x.querySelector('h3')?.textContent.trim() === ${JSON.stringify(recordedQuestion)}); return !!a && a.textContent.includes('Decided by agent (work-kanban)') && [...a.querySelectorAll('button')].some((b) => b.textContent.trim() === 'Reopen'); })()`))
		);
		check(`${size}: Decided counts 3`, await within(onMain(`d.getElementById('decisions-tab-decided')?.textContent.replace(/\\s+/g, ' ').trim() === 'Decided 3'`)));
		const answered = (question, answer) =>
			onMain(`${decisionIn(question).replaceAll('document', 'd')}?.querySelector('.answer')?.textContent.trim() === ${JSON.stringify(answer)}`);
		check(`${size}: the option chosen is the one stored`, await within(answered(diskQuestion, 'Default folder on this disk')));
		check(`${size}: the Other text is the answer stored`, await within(answered(headerQuestion, 'Other: Count both: direct and every ticket below')));
		await pause(400);
		await shot('3-decided');

		// Reopen moves it back to Open, in both pages.
		await clickOn(`[...${decisionIn(recordedQuestion)}.querySelectorAll('button')].find((b) => b.textContent.trim() === 'Reopen')`);
		check(`${size}: Reopen: 1 open in both pages`, await within(onBoth(headerSays('Decisions, 1 open'))));
		check(`${size}: it leaves Decided`, await within(onMain(`d.getElementById('decisions-tab-decided')?.getAttribute('aria-selected') === 'true' && ${paneLists(diskQuestion)} && !(${paneLists(recordedQuestion)})`)));
		await clickOn(`document.getElementById('decisions-tab-open')`);
		check(`${size}: it is back under Open, in both panes`, await within(onBoth(paneLists(recordedQuestion))));
		await pause(400);
		await shot('4-reopened');
	} finally {
		await page.evaluate('(window.__second?.close(), true)').catch(() => {});
		server.kill();
	}
}

mkdirSync(scratch, { recursive: true });
mkdirSync(out, { recursive: true });
try {
	await openBrowser(browserName, scratch);
	await scenario('desktop', 1440, 900);
	await scenario('phone', 390, 844);
	// The approved mockup, drawn with a stand-in for its tool's runtime.
	const mockups = join(scratch, 'mockup');
	mkdirSync(mockups, { recursive: true });
	copyFileSync(join(here, '..', 'mockups', 'Decisions.dc.html'), join(mockups, 'Decisions.dc.html'));
	copyFileSync(join(here, 'mockup-runtime.js'), join(mockups, 'support.js'));
	await page.setViewport(1440, 900);
	await page.navigate(`file://${join(mockups, 'Decisions.dc.html')}`);
	await page.screenshot(join(out, `${browserName}-mockup-desktop.png`));
} catch (error) {
	report.push(`ERROR ${error.message}${error.cause ? ` (${error.cause.code ?? error.cause.message})` : ''}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	page.close?.();
	process.exit();
}
