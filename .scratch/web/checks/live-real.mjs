// Checks live reload against a real server and a real web build, as the
// operator runs them: changes made from outside the page, through the HTTP API
// and through an MCP tools/call, must show on the open page with no reload, at
// the top level and on a ticket's own level.
// Usage: node live-real.mjs chromium|zen <origin> <ticket id with a sub-ticket>
// It renames a sub-ticket and a top-level ticket, then names them back, so run
// it against a copy of the board, never the operator's. Profiles go in
// $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin, parent] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-live-real');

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

// Renames a ticket through MCP, as an agent would.
async function renameByMcp(id, name) {
	const version = '2026-07-28';
	const answer = await fetch(`${origin}/mcp`, {
		method: 'POST',
		headers: {
			'content-type': 'application/json',
			accept: 'application/json, text/event-stream',
			'mcp-protocol-version': version,
			'mcp-method': 'tools/call',
			'mcp-name': 'rename_ticket'
		},
		body: JSON.stringify({
			jsonrpc: '2.0',
			id: 1,
			method: 'tools/call',
			params: {
				name: 'rename_ticket',
				arguments: { id, name },
				_meta: {
					'io.modelcontextprotocol/protocolVersion': version,
					'io.modelcontextprotocol/clientCapabilities': {}
				}
			}
		})
	});
	const text = await answer.text();
	if (!answer.ok || text.includes('"isError":true') || text.includes('"error"')) {
		throw new Error(`MCP rename_ticket: ${answer.status} ${text.slice(0, 200)}`);
	}
}

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

// Waits up to 3 s for a card or heading with `name` to show; gives the time.
async function shows(name) {
	const started = Date.now();
	while (Date.now() - started < 3000) {
		const seen = await page.evaluate(
			`[...document.querySelectorAll('h1, h3 button, article')].some((each) => each.textContent.includes(${JSON.stringify(name)}))`
		);
		if (seen) return Date.now() - started;
		await pause(50);
	}
	return null;
}

const undo = [];
try {
	await openBrowser(browserName, scratch);
	const level = await call('GET', `/api/levels/${parent}`);
	const child = Object.values(level.columns).flatMap((column) => column.cards)[0];
	if (child === undefined) throw new Error(`${parent} has no sub-ticket`);
	const top = await call('GET', '/api/levels/top');
	const topCard = Object.values(top.columns).flatMap((column) => column.cards)[0];

	// A ticket's own level.
	await page.navigate(`${origin}/#${parent}`);
	await pause(1500);
	undo.push(() => call('PUT', `/api/tickets/${child.id}/name`, { name: child.name }));
	let name = `Live ${browserName} api`;
	await call('PUT', `/api/tickets/${child.id}/name`, { name });
	let after = await shows(name);
	check(`on ${parent}'s level, a rename through the API shows`, after !== null, after === null ? 'not in 3 s' : `${after} ms`);
	name = `Live ${browserName} mcp`;
	await renameByMcp(child.id, name);
	after = await shows(name);
	check(`on ${parent}'s level, a rename through MCP shows`, after !== null, after === null ? 'not in 3 s' : `${after} ms`);

	// The top level.
	await page.navigate('about:blank');
	await page.navigate(`${origin}/`);
	await pause(1500);
	undo.push(() => call('PUT', `/api/tickets/${topCard.id}/name`, { name: topCard.name }));
	name = `Top ${browserName}`;
	await call('PUT', `/api/tickets/${topCard.id}/name`, { name });
	after = await shows(name);
	check('at the top level, a rename through the API shows', after !== null, after === null ? 'not in 3 s' : `${after} ms`);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	for (const step of undo) await step().catch(() => {});
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
