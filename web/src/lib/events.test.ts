import { describe, expect, it, vi } from 'vitest';
import { startServer } from './contract-targets';

// The HTTP `Api` watching the real server's event stream.
describe('watching the server', () => {
	// Every request is a client of its own to the server, so a change made
	// through the same `Api` stands for one made elsewhere.
	it('hears a change made by another client within a second', async () => {
		const board = await startServer();
		let calls = 0;
		const stop = board.api.watch(
			() => calls++,
			() => {},
			() => {}
		);
		try {
			// The first open counts as a change, as a change may come before it.
			await vi.waitFor(() => expect(calls).toBe(1), { timeout: 1000 });
			await board.api.createTicket('Made elsewhere', null, null);
			await vi.waitFor(() => expect(calls).toBe(2), { timeout: 1000 });
		} finally {
			stop();
		}
	});

	it('hears a change an agent made through MCP within a second', async () => {
		const board = await startServer();
		let calls = 0;
		const stop = board.api.watch(
			() => calls++,
			() => {},
			() => {}
		);
		try {
			// The first open counts as a change, as a change may come before it.
			await vi.waitFor(() => expect(calls).toBe(1), { timeout: 1000 });
			await createTicketByMcp(board.address, 'Made by an agent');
			await vi.waitFor(() => expect(calls).toBe(2), { timeout: 1000 });
		} finally {
			stop();
		}
	});

	it('hears of the server again after it restarts', async () => {
		const board = await startServer();
		let calls = 0;
		const stop = board.api.watch(
			() => calls++,
			() => {},
			() => {}
		);
		try {
			await vi.waitFor(() => expect(calls).toBe(1), { timeout: 1000 });
			await board.reload();
			// The stream reconnects, and the open counts as a change.
			await vi.waitFor(() => expect(calls).toBe(2), { timeout: 2000 });
		} finally {
			stop();
		}
	});
});

// Makes a ticket through the server's MCP tool, as an agent would.
async function createTicketByMcp(address: string, name: string): Promise<void> {
	const version = '2026-07-28';
	// MCP revision 2026-07-28 wants the method, the tool and the revision both
	// in the headers and in the body; the server refuses a request whose two
	// copies differ.
	const answer = await fetch(`${address}/mcp`, {
		method: 'POST',
		headers: {
			'content-type': 'application/json',
			accept: 'application/json, text/event-stream',
			'mcp-protocol-version': version,
			'mcp-method': 'tools/call',
			'mcp-name': 'create_ticket'
		},
		body: JSON.stringify({
			jsonrpc: '2.0',
			id: 1,
			method: 'tools/call',
			params: {
				name: 'create_ticket',
				arguments: { name },
				_meta: {
					'io.modelcontextprotocol/protocolVersion': version,
					'io.modelcontextprotocol/clientCapabilities': {}
				}
			}
		})
	});
	const text = await answer.text();
	expect(answer.status, text).toBe(200);
	const result: unknown = JSON.parse(text);
	expect(result).toMatchObject({ result: { structuredContent: { name } } });
}
