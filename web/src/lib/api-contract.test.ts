import { describe, expect, it } from 'vitest';
import { fakeTarget, serverTarget } from './contract-targets';

// Each test runs against the fake `Api` and against the server, from an
// empty board, so any difference between them fails a test.
describe.each([fakeTarget, serverTarget])('$name', (target) => {
	it('starts with no tickets and no comments', async () => {
		const { api } = await target.start();
		expect(await api.listTickets()).toEqual([]);
		expect(await api.listComments()).toEqual([]);
	});

	it('keeps a change after a reload', async () => {
		const board = await target.start();
		const created = await board.api.createTicket('Login', null, null);
		const again = await board.reload();
		expect(await again.listTickets()).toEqual([created]);
	});
});
