import { describe, expect, it, vi } from 'vitest';
import { serverTarget } from './contract-targets';

// The HTTP `Api` watching the real server's event stream.
describe('watching the server', () => {
	// Every request is a client of its own to the server, so a change made
	// through the same `Api` stands for one made elsewhere.
	it('hears a change made by another client within a second', async () => {
		const board = await serverTarget.start();
		let calls = 0;
		const stop = board.api.watch(
			() => calls++,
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

	it('hears of the server again after it restarts', async () => {
		const board = await serverTarget.start();
		let calls = 0;
		const stop = board.api.watch(
			() => calls++,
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
