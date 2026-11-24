import { describe, expect, it } from 'vitest';
import type { Api } from './api';
import { fakeTarget, serverTarget } from './contract-targets';
import { childrenOf } from './tickets';
import type { ApiErrorCode, Column, Schedule } from './types';
import { ApiError, depthMax, textCharsMax } from './types';

const backwards: Schedule = { start: '2026-11-05', due: '2026-11-04' };

async function expectRefused(request: Promise<unknown>, code: ApiErrorCode): Promise<void> {
	const error = await request.then(
		() => null,
		(reason: unknown) => reason
	);
	expect(error).toBeInstanceOf(ApiError);
	if (error instanceof ApiError) expect(error.code).toBe(code);
}

// Returns the IDs under `parent` in `column`, in board order.
async function columnIds(api: Api, parent: string | null, column: Column): Promise<string[]> {
	return childrenOf(await api.listTickets(), parent)
		.filter((ticket) => ticket.column === column)
		.map((ticket) => ticket.id);
}

// Makes a chain `length` deep, TL-1 at the top down to TL-(length), on an
// empty board.
async function chain(api: Api, length: number): Promise<void> {
	let parent: string | null = null;
	for (let level = 1; level <= length; level += 1) {
		parent = (await api.createTicket(`Level ${level}`, null, parent)).id;
	}
}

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

	describe('createTicket', () => {
		it('adds a trimmed top-level ticket at the end of Backlog, with the next ID and no sub-tickets', async () => {
			const { api } = await target.start();
			await api.createTicket('First', null, null);
			const created = await api.createTicket(' \tNew work\n', null, null);
			expect(created).toEqual({
				id: 'TL-2',
				name: 'New work',
				column: 'backlog',
				schedule: null,
				parent: null,
				description: ''
			});
			expect(await columnIds(api, null, 'backlog')).toEqual(['TL-1', 'TL-2']);
			expect(childrenOf(await api.listTickets(), 'TL-2')).toEqual([]);
		});

		it('adds a sub-ticket at the end of Backlog under its parent', async () => {
			const { api } = await target.start();
			await api.createTicket('Parent', null, null);
			await api.createTicket('Older', null, 'TL-1');
			const schedule = { start: '2026-11-03', due: '2026-11-04' };
			const created = await api.createTicket('Draft email', schedule, 'TL-1');
			expect(created).toEqual({
				id: 'TL-3',
				name: 'Draft email',
				column: 'backlog',
				schedule,
				parent: 'TL-1',
				description: ''
			});
			expect(await columnIds(api, 'TL-1', 'backlog')).toEqual(['TL-2', 'TL-3']);
			expect(await columnIds(api, null, 'backlog')).toEqual(['TL-1']);
		});

		it('never reuses a number, even after removal and a reload', async () => {
			const board = await target.start();
			expect((await board.api.createTicket('First', null, null)).id).toBe('TL-1');
			await board.api.removeTicket('TL-1');
			expect((await board.api.createTicket('Second', null, null)).id).toBe('TL-2');
			await board.api.removeTicket('TL-2');
			const again = await board.reload();
			expect((await again.createTicket('Third', null, null)).id).toBe('TL-3');
		});

		it('trims only ASCII whitespace, keeping other Unicode spaces', async () => {
			const { api } = await target.start();
			expect((await api.createTicket('\u00a0x\u00a0', null, null)).name).toBe('\u00a0x\u00a0');
		});

		it('takes exactly textCharsMax characters of name and refuses one more', async () => {
			const { api } = await target.start();
			const longest = 'é'.repeat(textCharsMax);
			expect((await api.createTicket(longest, null, null)).name).toBe(longest);
			await expectRefused(api.createTicket(longest + 'x', null, null), 'too_long');
		});

		it.each([
			['a malformed parent ID', 'TL-0', 'invalid_id'],
			['a parent ID with another prefix', 'DEV-1234', 'invalid_id'],
			['a parent not on the board', 'TL-5555', 'not_found']
		] satisfies [string, string, ApiErrorCode][])(
			'refuses %s',
			async (_description, parent, code) => {
				const { api } = await target.start();
				await expectRefused(api.createTicket('Name', null, parent), code);
			}
		);

		it('refuses a blank name and a bad schedule', async () => {
			const { api } = await target.start();
			await expectRefused(api.createTicket(' \t\r\n ', null, null), 'blank');
			await expectRefused(api.createTicket('Name', backwards, null), 'bad_schedule');
			const notADate = { start: '2026-02-30', due: '2026-03-01' };
			await expectRefused(api.createTicket('Name', notADate, null), 'bad_schedule');
		});

		it('nests a sub-ticket at depthMax, and refuses one deeper', async () => {
			const { api } = await target.start();
			await chain(api, depthMax - 1);
			const last = `TL-${depthMax - 1}`;
			expect((await api.createTicket('At the limit', null, last)).parent).toBe(last);
			await expectRefused(api.createTicket('Too deep', null, `TL-${depthMax}`), 'depth_limit');
		});

		it('refuses each rule in the order the Api gives', async () => {
			const { api } = await target.start();
			await chain(api, depthMax);
			const deepest = `TL-${depthMax}`;
			const long = 'é'.repeat(textCharsMax + 1);
			await expectRefused(api.createTicket('', backwards, 'TL-0'), 'invalid_id');
			await expectRefused(api.createTicket('', backwards, 'TL-5555'), 'not_found');
			await expectRefused(api.createTicket('', backwards, deepest), 'blank');
			await expectRefused(api.createTicket(long, backwards, deepest), 'too_long');
			await expectRefused(api.createTicket('x', backwards, deepest), 'bad_schedule');
			await expectRefused(api.createTicket('x', null, deepest), 'depth_limit');
		});
	});
});
