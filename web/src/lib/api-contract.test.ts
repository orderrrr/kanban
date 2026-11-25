import { describe, expect, it } from 'vitest';
import type { Api } from './api';
import type { ContractTarget } from './contract-targets';
import { fakeTarget, serverTarget } from './contract-targets';
import type {
	ApiErrorCode,
	Column,
	Level,
	PagedComment,
	Schedule,
	Ticket,
	TicketComment
} from './types';
import {
	ApiError,
	columnPageCards,
	columns,
	commentCharsMax,
	commentPageComments,
	depthMax,
	descriptionCharsMax,
	levelPageCards,
	textCharsMax
} from './types';

const backwards: Schedule = { start: '2026-11-05', due: '2026-11-04' };

async function expectRefused(request: Promise<unknown>, code: ApiErrorCode): Promise<void> {
	const error = await request.then(
		() => null,
		(reason: unknown) => reason
	);
	expect(error).toBeInstanceOf(ApiError);
	if (error instanceof ApiError) expect(error.code).toBe(code);
}

// A malformed request fails as a fault in the page, not as a refusal, and in
// the way `target` fails one: a crash or a server fault does not pass.
async function expectMalformed(target: ContractTarget, request: Promise<unknown>): Promise<void> {
	const error = await request.then(
		() => null,
		(reason: unknown) => reason
	);
	expect(error).not.toBeInstanceOf(ApiError);
	expect(target.isMalformed(error), String(error)).toBe(true);
}

// Returns the IDs under `parent` in `column`, in board order, read a page at
// a time as the page reads them.
async function columnIds(api: Api, parent: string | null, column: Column): Promise<string[]> {
	const first = (await api.getLevel(parent)).columns[column];
	const ids = first.cards.map((card) => card.id);
	let after = first.next;
	while (after !== null) {
		const page = await api.listColumn(parent, column, after);
		ids.push(...page.cards.map((card) => card.id));
		after = page.next;
	}
	return ids;
}

// Returns the ticket `id` whole, as its own level gives it.
async function ticketOf(api: Api, id: string): Promise<Ticket> {
	const { parent } = await api.getLevel(id);
	if (parent === null) throw new Error(`no ticket ${id}`);
	return parent;
}

// Returns how many tickets each column of the level under `parent` holds.
async function countsOf(api: Api, parent: string | null): Promise<number[]> {
	const level = await api.getLevel(parent);
	return columns.map((column) => level.columns[column].count);
}

// Returns the IDs of the comments on `ticketId` and below, newest first.
async function commentIds(api: Api, ticketId: string): Promise<string[]> {
	return (await api.listComments(ticketId, null)).comments.map((comment) => comment.id);
}

// Makes `count` top-level tickets, TL-1 to TL-(count), in Backlog in that
// order, on an empty board.
async function topLevelTickets(api: Api, count: number): Promise<void> {
	for (let number = 1; number <= count; number += 1) {
		await api.createTicket(`Ticket ${number}`, null, null);
	}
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
	it('starts with no tickets', async () => {
		const { api } = await target.start();
		expect(await countsOf(api, null)).toEqual([0, 0, 0, 0]);
	});

	it('keeps a change after a reload', async () => {
		const board = await target.start();
		const created = await board.api.createTicket('Login', null, null);
		const again = await board.reload();
		expect(await ticketOf(again, 'TL-1')).toEqual(created);
		expect(await countsOf(again, null)).toEqual([1, 0, 0, 0]);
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
			expect(await countsOf(api, 'TL-2')).toEqual([0, 0, 0, 0]);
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

	describe('renameTicket and setSchedule', () => {
		it('renames and reschedules a ticket at any level', async () => {
			const { api } = await target.start();
			await chain(api, depthMax);
			const deepest = `TL-${depthMax}`;
			expect((await api.renameTicket('TL-1', '  Renamed ')).name).toBe('Renamed');
			const before = await ticketOf(api, deepest);
			expect(await api.renameTicket(deepest, 'Deepest')).toEqual({ ...before, name: 'Deepest' });
			const schedule = { start: '2026-12-01', due: '2026-12-01' };
			expect((await api.setSchedule(deepest, schedule)).schedule).toEqual(schedule);
			expect((await api.setSchedule(deepest, null)).schedule).toBeNull();
		});

		it('takes exactly textCharsMax characters and refuses one more', async () => {
			const { api } = await target.start();
			await api.createTicket('Name', null, null);
			const longest = 'é'.repeat(textCharsMax);
			expect((await api.renameTicket('TL-1', longest)).name).toBe(longest);
			await expectRefused(api.renameTicket('TL-1', longest + 'é'), 'too_long');
		});

		it('refuses a malformed ID before an unknown one, and an unknown one before bad text', async () => {
			const { api } = await target.start();
			await api.createTicket('Name', null, null);
			await expectRefused(api.renameTicket('TL-01', ''), 'invalid_id');
			await expectRefused(api.renameTicket('TL-0', ''), 'invalid_id');
			await expectRefused(api.renameTicket('TL-5555', ''), 'not_found');
			const long = 'é'.repeat(textCharsMax + 1);
			await expectRefused(api.renameTicket('TL-5555', long), 'not_found');
			await expectRefused(api.renameTicket('TL-1', ' '), 'blank');
			await expectRefused(api.setSchedule('TL-01', backwards), 'invalid_id');
			await expectRefused(api.setSchedule('TL-5555', backwards), 'not_found');
			await expectRefused(api.setSchedule('TL-1', backwards), 'bad_schedule');
			const notADate = { start: '2026-02-30', due: '2026-03-01' };
			await expectRefused(api.setSchedule('TL-1', notADate), 'bad_schedule');
		});

		it("stores a copy of the schedule, so changing the caller's object later changes nothing", async () => {
			const { api } = await target.start();
			await api.createTicket('Name', null, null);
			const schedule = { start: '2026-11-03', due: '2026-11-04' };
			await api.setSchedule('TL-1', schedule);
			schedule.due = '2000-01-01';
			const stored = await ticketOf(api, 'TL-1');
			expect(stored.schedule).toEqual({ start: '2026-11-03', due: '2026-11-04' });
		});

		it('accepts a proxy, as Svelte state passes one', async () => {
			const { api } = await target.start();
			await api.createTicket('Name', null, null);
			const schedule = new Proxy({ start: '2026-11-03', due: '2026-11-04' }, {});
			const changed = await api.setSchedule('TL-1', schedule);
			expect(changed.schedule).toEqual({ start: '2026-11-03', due: '2026-11-04' });
		});

		it("keeps only a schedule's two dates", async () => {
			const { api } = await target.start();
			await api.createTicket('Name', null, null);
			const schedule = { start: '2026-11-03', due: '2026-11-04', note: 'extra' };
			const changed = await api.setSchedule('TL-1', schedule);
			expect(changed.schedule).toEqual({ start: '2026-11-03', due: '2026-11-04' });
		});
	});

	describe('moveTicket', () => {
		it('moves a ticket to the top of another column, keeping its parent', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 2);
			await api.moveTicket('TL-2', 'done', 0);
			const moved = await api.moveTicket('TL-1', 'done', 0);
			expect(moved.column).toBe('done');
			expect(moved.parent).toBeNull();
			expect(await columnIds(api, null, 'done')).toEqual(['TL-1', 'TL-2']);
		});

		it('moves a ticket to the bottom with an index equal to the column without it', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 3);
			await api.moveTicket('TL-1', 'in_progress', 0);
			await api.moveTicket('TL-2', 'in_progress', 1);
			await api.moveTicket('TL-3', 'in_progress', 2);
			expect(await columnIds(api, null, 'in_progress')).toEqual(['TL-1', 'TL-2', 'TL-3']);
		});

		it('reorders within a column, counting as if the ticket were already taken out', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 4);
			await api.moveTicket('TL-1', 'backlog', 3);
			expect(await columnIds(api, null, 'backlog')).toEqual(['TL-2', 'TL-3', 'TL-4', 'TL-1']);
			await api.moveTicket('TL-1', 'backlog', 0);
			expect(await columnIds(api, null, 'backlog')).toEqual(['TL-1', 'TL-2', 'TL-3', 'TL-4']);
		});

		it('moves a sub-ticket among its siblings only, under the same parent', async () => {
			const { api } = await target.start();
			await api.createTicket('Parent', null, null);
			await api.createTicket('First part', null, 'TL-1');
			await api.createTicket('Second part', null, 'TL-1');
			await api.createTicket('Elsewhere', null, null);
			// Done holds TL-4 at the top level; it does not count under TL-1.
			await api.moveTicket('TL-4', 'done', 0);
			await api.moveTicket('TL-2', 'done', 0);
			await api.moveTicket('TL-3', 'done', 1);
			expect(await columnIds(api, 'TL-1', 'done')).toEqual(['TL-2', 'TL-3']);
			const moved = await api.moveTicket('TL-3', 'done', 0);
			expect(moved).toMatchObject({ id: 'TL-3', column: 'done', parent: 'TL-1' });
			expect(await columnIds(api, 'TL-1', 'done')).toEqual(['TL-3', 'TL-2']);
			expect(await columnIds(api, null, 'done')).toEqual(['TL-4']);
			await expectRefused(api.moveTicket('TL-3', 'done', 2), 'bad_position');
			// Done holds two sub-tickets, but only TL-4 at the top level.
			await expectRefused(api.moveTicket('TL-1', 'done', 2), 'bad_position');
		});

		it('repeats a move without changing anything', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 3);
			await api.moveTicket('TL-1', 'done', 0);
			await api.moveTicket('TL-2', 'done', 1);
			const once = await api.getLevel(null);
			await api.moveTicket('TL-2', 'done', 1);
			expect(await api.getLevel(null)).toEqual(once);
		});

		it('refuses a whole-number index outside the siblings in the column', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 2);
			const before = await api.getLevel(null);
			await expectRefused(api.moveTicket('TL-1', 'done', -1), 'bad_position');
			await expectRefused(api.moveTicket('TL-1', 'done', 1), 'bad_position');
			await expectRefused(api.moveTicket('TL-1', 'backlog', 2), 'bad_position');
			const largest = Number.MAX_SAFE_INTEGER;
			await expectRefused(api.moveTicket('TL-1', 'done', largest), 'bad_position');
			await expectRefused(api.moveTicket('TL-1', 'done', -largest), 'bad_position');
			expect(await api.getLevel(null)).toEqual(before);
			expect((await api.moveTicket('TL-1', 'backlog', 1)).column).toBe('backlog');
			expect(await columnIds(api, null, 'backlog')).toEqual(['TL-2', 'TL-1']);
		});

		it('refuses a malformed ID before an unknown one, and both before a bad position', async () => {
			const { api } = await target.start();
			await expectRefused(api.moveTicket('TL-01', 'done', 99), 'invalid_id');
			await expectRefused(api.moveTicket('TL-5555', 'done', 99), 'not_found');
		});

		it('keeps the new order after a reload', async () => {
			const board = await target.start();
			await topLevelTickets(board.api, 3);
			await board.api.moveTicket('TL-3', 'backlog', 0);
			const again = await board.reload();
			expect(await columnIds(again, null, 'backlog')).toEqual(['TL-3', 'TL-1', 'TL-2']);
		});
	});

	describe('removeTicket', () => {
		it('removes a ticket with no sub-tickets, and the removal is kept after a reload', async () => {
			const board = await target.start();
			await topLevelTickets(board.api, 3);
			await board.api.createTicket('Part', null, 'TL-3');
			await board.api.removeTicket('TL-1');
			await board.api.removeTicket('TL-4');
			const again = await board.reload();
			expect(await columnIds(again, null, 'backlog')).toEqual(['TL-2', 'TL-3']);
			expect(await countsOf(again, null)).toEqual([2, 0, 0, 0]);
			expect(await countsOf(again, 'TL-3')).toEqual([0, 0, 0, 0]);
		});

		it('refuses a ticket that has sub-tickets, until they are gone', async () => {
			const { api } = await target.start();
			await chain(api, 3);
			await api.createTicket('Second part', null, 'TL-1');
			await expectRefused(api.removeTicket('TL-1'), 'has_sub_tickets');
			await expectRefused(api.removeTicket('TL-2'), 'has_sub_tickets');
			await api.removeTicket('TL-3');
			await api.removeTicket('TL-2');
			await expectRefused(api.removeTicket('TL-1'), 'has_sub_tickets');
			await api.removeTicket('TL-4');
			await api.removeTicket('TL-1');
			expect(await countsOf(api, null)).toEqual([0, 0, 0, 0]);
		});

		it('refuses a malformed ID before an unknown one, and a removed ticket as unknown', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			await expectRefused(api.removeTicket('TL-0'), 'invalid_id');
			// TL-1 is on the board, so reading this as TL-1 would remove it.
			await expectRefused(api.removeTicket('TL-01'), 'invalid_id');
			await expectRefused(api.removeTicket('TL-5555'), 'not_found');
			await api.removeTicket('TL-1');
			await expectRefused(api.removeTicket('TL-1'), 'not_found');
		});
	});

	describe('setDescription', () => {
		it('keeps line breaks, trims the ends, and is kept after a reload', async () => {
			const board = await target.start();
			await topLevelTickets(board.api, 1);
			const changed = await board.api.setDescription('TL-1', '  First line\nSecond line \n');
			expect(changed.description).toBe('First line\nSecond line');
			const again = await board.reload();
			const reloaded = await ticketOf(again, 'TL-1');
			expect(reloaded.description).toBe('First line\nSecond line');
		});

		it('clears the description when only whitespace is left', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			await api.setDescription('TL-1', 'Something');
			expect((await api.setDescription('TL-1', ' \n ')).description).toBe('');
		});

		it(`takes exactly ${descriptionCharsMax} characters and refuses one more`, async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			// Each '𝄞' is one code point but two UTF-16 units, so a count of
			// units would refuse this text at half the limit.
			const longest = '𝄞'.repeat(descriptionCharsMax);
			expect((await api.setDescription('TL-1', longest)).description).toBe(longest);
			await expectRefused(api.setDescription('TL-1', longest + 'x'), 'too_long');
		});

		it('refuses a malformed ID before an unknown one, and an unknown one before too-long text', async () => {
			const { api } = await target.start();
			const long = 'x'.repeat(descriptionCharsMax + 1);
			await expectRefused(api.setDescription('TL-0', long), 'invalid_id');
			await expectRefused(api.setDescription('TL-01', long), 'invalid_id');
			await expectRefused(api.setDescription('TL-5555', long), 'not_found');
		});
	});

	describe('comments', () => {
		it("adds one with the next ID, trimmed, stamped with the API's clock, kept after a reload", async () => {
			const board = await target.start();
			await topLevelTickets(board.api, 1);
			const before = Date.now();
			const added = await board.api.addComment('TL-1', '  Looks good\nShip it \n');
			const after = Date.now();
			expect(added).toMatchObject({ id: 'C-1', ticketId: 'TL-1', text: 'Looks good\nShip it' });
			// The time is the API's own, so it falls within the call, as UTC.
			const at = new Date(added.at).getTime();
			expect(at).toBeGreaterThanOrEqual(before);
			expect(at).toBeLessThanOrEqual(after);
			expect(added.at).toBe(new Date(at).toISOString());
			const again = await board.reload();
			const page = await again.listComments('TL-1', null);
			expect(page.comments).toEqual([{ ...added, ticketName: 'Ticket 1' }]);
		});

		it("lists a ticket's comments newest first, numbered and timed in the order written", async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 2);
			await api.addComment('TL-2', 'First');
			await api.addComment('TL-1', 'Second');
			await api.addComment('TL-2', 'Third');
			const { comments } = await api.listComments('TL-2', null);
			expect(comments.map((comment) => [comment.id, comment.text])).toEqual([
				['C-3', 'Third'],
				['C-1', 'First']
			]);
			const times = comments.map((comment) => comment.at);
			expect(times).toEqual(times.toSorted().toReversed());
		});

		it(`takes exactly ${commentCharsMax} characters and refuses one more`, async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const longest = '𝄞'.repeat(commentCharsMax);
			expect((await api.addComment('TL-1', longest)).text).toBe(longest);
			// The limit counts the text after trimming.
			expect((await api.addComment('TL-1', ` ${longest} `)).text).toBe(longest);
			await expectRefused(api.addComment('TL-1', longest + 'x'), 'too_long');
		});

		it('refuses a blank comment, a missing ticket and a malformed ID, in the contract order', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			await expectRefused(api.addComment('TL-1', ' \n '), 'blank');
			await expectRefused(api.addComment('TL-5555', 'x'), 'not_found');
			await expectRefused(api.addComment('dev-1', ' '), 'invalid_id');
			await expectRefused(api.addComment('TL-5555', ' '), 'not_found');
			const long = ' '.repeat(3) + '𝄞'.repeat(commentCharsMax + 1);
			await expectRefused(api.addComment('TL-5555', long), 'not_found');
			await expectRefused(api.addComment('TL-1', long), 'too_long');
		});

		it('removes one, refusing a malformed or missing ID, and never reuses its number', async () => {
			const board = await target.start();
			await topLevelTickets(board.api, 1);
			await board.api.addComment('TL-1', 'First');
			await board.api.addComment('TL-1', 'Second');
			await board.api.removeComment('C-2');
			await expectRefused(board.api.removeComment('C-2'), 'not_found');
			await expectRefused(board.api.removeComment('c-2'), 'invalid_id');
			await expectRefused(board.api.removeComment('C-0'), 'invalid_id');
			expect((await board.api.addComment('TL-1', 'Next')).id).toBe('C-3');
			const again = await board.reload();
			expect(await commentIds(again, 'TL-1')).toEqual(['C-3', 'C-1']);
			expect((await again.addComment('TL-1', 'After the reload')).id).toBe('C-4');
		});

		it('removes a ticket with its comments, and no other', async () => {
			const { api } = await target.start();
			// TL-2 and TL-3 under TL-1, so TL-1's page and count cover both.
			await chain(api, 2);
			await api.createTicket('Beside', null, 'TL-1');
			await api.addComment('TL-2', 'On the first');
			await api.addComment('TL-3', 'On the second');
			await api.removeTicket('TL-2');
			expect(await commentIds(api, 'TL-1')).toEqual(['C-2']);
			expect((await api.getLevel('TL-1')).parentCommentCount).toBe(1);
			await expectRefused(api.listComments('TL-2', null), 'not_found');
		});
	});

	describe('level reads', () => {
		it('gives each column its count and first cards, with progress and comment counts', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 3);
			await api.moveTicket('TL-2', 'done', 0);
			await api.createTicket('Part one', null, 'TL-1');
			await api.createTicket('Part two', null, 'TL-1');
			await api.moveTicket('TL-5', 'in_progress', 0);
			await api.addComment('TL-1', 'On the ticket');
			await api.addComment('TL-4', 'On a part');
			const top = await api.getLevel(null);
			expect([top.trail, top.parent, top.parentCommentCount]).toEqual([[], null, null]);
			// Each column as its count and the IDs of its first cards.
			const shape = (level: Level) =>
				columns.map((column) => [
					column,
					level.columns[column].count,
					level.columns[column].cards.map((card) => card.id)
				]);
			expect(shape(top)).toEqual([
				['backlog', 2, ['TL-1', 'TL-3']],
				['todo', 0, []],
				['in_progress', 0, []],
				['done', 1, ['TL-2']]
			]);
			expect(top.columns.todo).toEqual({ count: 0, cards: [], next: null });
			const first = top.columns.backlog.cards[0];
			expect(first).toMatchObject({
				id: 'TL-1',
				name: 'Ticket 1',
				column: 'backlog',
				schedule: null,
				parent: null,
				progress: { backlog: 1, todo: 0, in_progress: 1, done: 0 },
				commentCount: 1
			});
			const under = await api.getLevel('TL-1');
			expect(under.parentCommentCount).toBe(2);
			expect(shape(under)).toEqual([
				['backlog', 1, ['TL-4']],
				['todo', 0, []],
				['in_progress', 1, ['TL-5']],
				['done', 0, []]
			]);
		});

		it('gives the trail from the top and the parent at depth 3', async () => {
			const { api } = await target.start();
			await chain(api, 3);
			const level = await api.getLevel('TL-3');
			expect(level.trail).toEqual([
				{ id: 'TL-1', name: 'Level 1' },
				{ id: 'TL-2', name: 'Level 2' },
				{ id: 'TL-3', name: 'Level 3' }
			]);
			expect(level.parent).toEqual({
				id: 'TL-3',
				name: 'Level 3',
				column: 'backlog',
				schedule: null,
				parent: 'TL-2',
				description: ''
			});
			expect(level.parentCommentCount).toBe(0);
		});

		it('counts every ticket below, at any depth, as tickets are created, moved and removed', async () => {
			const { api } = await target.start();
			// TL-1, with TL-2 under it, TL-3 under that and TL-4 at depth 4.
			await chain(api, 4);
			const none = { backlog: 0, todo: 0, in_progress: 0, done: 0 };
			const topProgress = async () => (await api.getLevel(null)).columns.backlog.cards[0]?.progress;
			const below = async (id: string) => (await api.getLevel(id)).parentProgress;
			expect(await topProgress()).toEqual({ ...none, backlog: 3 });
			await api.moveTicket('TL-4', 'done', 0);
			await api.moveTicket('TL-3', 'in_progress', 0);
			expect(await topProgress()).toEqual({ ...none, backlog: 1, in_progress: 1, done: 1 });
			expect(await below('TL-1')).toEqual({ ...none, backlog: 1, in_progress: 1, done: 1 });
			expect(await below('TL-2')).toEqual({ ...none, in_progress: 1, done: 1 });
			expect(await below('TL-3')).toEqual({ ...none, done: 1 });
			expect((await api.getLevel('TL-1')).columns.backlog.cards[0]?.progress).toEqual({
				...none,
				in_progress: 1,
				done: 1
			});
			// A second ticket under TL-3 moved to the top of Done counts too; then
			// TL-4 moved back to the top, a reorder within Done, changes nothing.
			const second = await api.createTicket('Level 4b', null, 'TL-3');
			await api.moveTicket(second.id, 'done', 0);
			expect(await columnIds(api, 'TL-3', 'done')).toEqual([second.id, 'TL-4']);
			const both = { ...none, backlog: 1, in_progress: 1, done: 2 };
			expect(await below('TL-1')).toEqual(both);
			await api.moveTicket('TL-4', 'done', 0);
			expect(await columnIds(api, 'TL-3', 'done')).toEqual(['TL-4', second.id]);
			expect(await below('TL-1')).toEqual(both);
			expect(await topProgress()).toEqual(both);
			await api.removeTicket('TL-4');
			expect(await topProgress()).toEqual({ ...none, backlog: 1, in_progress: 1, done: 1 });
			expect(await below('TL-3')).toEqual({ ...none, done: 1 });
		});

		it(`pages a column of 260 to its end, ${levelPageCards} then ${columnPageCards} at a time, ranks rising`, async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 260);
			const first = (await api.getLevel(null)).columns.backlog;
			expect(first.count).toBe(260);
			const cards = [...first.cards];
			const sizes = [first.cards.length];
			let after = first.next;
			while (after !== null && sizes.length < 5) {
				const page = await api.listColumn(null, 'backlog', after);
				sizes.push(page.cards.length);
				cards.push(...page.cards);
				after = page.next;
			}
			expect(sizes).toEqual([
				levelPageCards,
				columnPageCards,
				columnPageCards,
				260 - levelPageCards - 2 * columnPageCards
			]);
			expect(cards.map((card) => card.id)).toEqual(
				Array.from({ length: 260 }, (_unused, index) => `TL-${index + 1}`)
			);
			const ranks = cards.map((card) => card.rank);
			expect(ranks.every((rank, index) => index === 0 || ranks[index - 1]! < rank)).toBe(true);
		});

		it('refuses a malformed cursor first, then a malformed ID, then a ticket that is not there', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			await expectMalformed(target, api.listColumn('TL-0', 'backlog', ''));
			await expectRefused(api.getLevel('TL-0'), 'invalid_id');
			await expectRefused(api.getLevel('TL-5555'), 'not_found');
		});

		it('refuses a column page for a malformed ID, then for a ticket that is not there', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, levelPageCards + 1);
			// Each target's own cursor, as the two give different ones.
			const next = (await api.getLevel(null)).columns.backlog.next;
			expect(next).not.toBeNull();
			await expectRefused(api.listColumn('TL-0', 'backlog', next ?? ''), 'invalid_id');
			await expectRefused(api.listColumn('TL-5555', 'backlog', next ?? ''), 'not_found');
		});
	});

	describe('comment pages', () => {
		// Makes TL-1, its sub-ticket TL-2 and TL-2's sub-ticket TL-3, and TL-4
		// beside TL-1; then `count` comments taking turns on TL-1, TL-2 and TL-3,
		// and one on TL-4. Gives the comments under TL-1, as added.
		async function commented(api: Api, count: number): Promise<TicketComment[]> {
			await api.createTicket('Top', null, null);
			await api.createTicket('Middle', null, 'TL-1');
			await api.createTicket('Bottom', null, 'TL-2');
			await api.createTicket('Beside', null, null);
			const added: TicketComment[] = [];
			for (let index = 0; index < count; index += 1) {
				added.push(await api.addComment(`TL-${(index % 3) + 1}`, `Note ${index + 1}`));
			}
			await api.addComment('TL-4', 'Elsewhere');
			return added;
		}

		const names: Record<string, string> = { 'TL-1': 'Top', 'TL-2': 'Middle', 'TL-3': 'Bottom' };

		it(`pages 120 comments over a ticket and the tickets under it, newest first, ${commentPageComments} at a time`, async () => {
			const { api } = await target.start();
			const added = await commented(api, 120);
			const comments: PagedComment[] = [];
			const sizes: number[] = [];
			let before: string | null = null;
			do {
				const page = await api.listComments('TL-1', before);
				sizes.push(page.comments.length);
				comments.push(...page.comments);
				// The cursor, when there is one, is the page's last comment.
				if (page.next !== null) expect(page.next).toBe(page.comments.at(-1)?.id);
				before = page.next;
				// Bounded, so a cursor that never ends fails on the sizes, not as a hang.
			} while (before !== null && sizes.length < 4);
			expect(sizes).toEqual([
				commentPageComments,
				commentPageComments,
				120 - 2 * commentPageComments
			]);
			const expected = added
				.toReversed()
				.map((comment) => ({ ...comment, ticketName: names[comment.ticketId] }));
			expect(comments).toEqual(expected);
		});

		it("gives a sub-ticket's comments and those below it, not its parent's", async () => {
			const { api } = await target.start();
			await commented(api, 6);
			const page = await api.listComments('TL-2', null);
			expect(page.comments.map((comment) => [comment.id, comment.ticketId])).toEqual([
				['C-6', 'TL-3'],
				['C-5', 'TL-2'],
				['C-3', 'TL-3'],
				['C-2', 'TL-2']
			]);
			expect(page.next).toBeNull();
		});

		it(`gives a full page with no cursor after exactly ${commentPageComments}`, async () => {
			const { api } = await target.start();
			const added = await commented(api, commentPageComments);
			const page = await api.listComments('TL-1', null);
			expect(page.comments.map((comment) => comment.id)).toEqual(
				added.toReversed().map((comment) => comment.id)
			);
			expect(page.next).toBeNull();
		});

		it('gives an empty page for a ticket with no comments, and before the oldest', async () => {
			const { api } = await target.start();
			await commented(api, 1);
			const quiet = await api.createTicket('Quiet', null, null);
			expect(await api.listComments(quiet.id, null)).toEqual({ comments: [], next: null });
			expect(await api.listComments('TL-1', 'C-1')).toEqual({ comments: [], next: null });
		});

		it('refuses a malformed cursor first, then a malformed ID, then a ticket that is not there', async () => {
			const { api } = await target.start();
			await commented(api, 1);
			await expectMalformed(target, api.listComments('TL-0', 'C-0'));
			await expectMalformed(target, api.listComments('TL-1', 'TL-1'));
			await expectRefused(api.listComments('TL-0', null), 'invalid_id');
			await expectRefused(api.listComments('TL-5555', 'C-1'), 'not_found');
		});
	});

	// A typed page can't send these; the API must still refuse each one as a
	// fault before any rule, so each also breaks a rule (a bad or unknown ID, a
	// blank name, a bad schedule) that would otherwise be refused.
	describe('malformed requests', () => {
		it('are refused before any rule in the ticket calls', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			// @ts-expect-error A name that is not text.
			await expectMalformed(target, api.createTicket(42, backwards, 'TL-5555'));
			// @ts-expect-error A name that is missing.
			await expectMalformed(target, api.createTicket(undefined, backwards, 'TL-5555'));
			// @ts-expect-error A schedule with one date.
			await expectMalformed(target, api.createTicket('', { start: '2026-11-03' }, 'TL-5555'));
			// @ts-expect-error A schedule that is not an object (sent with no dates).
			await expectMalformed(target, api.createTicket('', 7, 'TL-5555'));
			// @ts-expect-error A parent that is not text.
			await expectMalformed(target, api.createTicket('', backwards, 42));
			// @ts-expect-error A parent that is missing.
			await expectMalformed(target, api.createTicket('', backwards, undefined));
			// @ts-expect-error A name that is not text.
			await expectMalformed(target, api.renameTicket('nope', 42));
			// @ts-expect-error An ID that is not text.
			await expectMalformed(target, api.renameTicket(42, ''));
			// @ts-expect-error A date that is not text.
			await expectMalformed(target, api.setSchedule('nope', { start: 1, due: '2026-11-04' }));
			// @ts-expect-error An ID that is not text.
			await expectMalformed(target, api.setSchedule(1, null));
			// @ts-expect-error A description that is not text.
			await expectMalformed(target, api.setDescription('nope', 7));
			// @ts-expect-error An ID that is not text.
			await expectMalformed(target, api.removeTicket(1));
			// The board is still there, and none of these changed it.
			expect(await countsOf(api, null)).toEqual([1, 0, 0, 0]);
			expect(await ticketOf(api, 'TL-1')).toEqual({
				id: 'TL-1',
				name: 'Ticket 1',
				column: 'backlog',
				schedule: null,
				parent: null,
				description: ''
			});
		});

		it('are refused before any rule in a move: an index that is not a safe whole number, or an unknown column', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			await expectMalformed(target, api.moveTicket('nope', 'done', 1.5));
			await expectMalformed(target, api.moveTicket('TL-1', 'done', 1e300));
			await expectMalformed(target, api.moveTicket('TL-1', 'done', Number.MAX_SAFE_INTEGER + 1));
			await expectMalformed(target, api.moveTicket('TL-1', 'done', Number.NaN));
			// @ts-expect-error A column that is not one of the four.
			await expectMalformed(target, api.moveTicket('TL-5555', 'blocked', 0));
			// @ts-expect-error An ID that is not text.
			await expectMalformed(target, api.moveTicket(1, 'done', 0));
			expect((await ticketOf(api, 'TL-1')).column).toBe('backlog');
		});

		it('are refused before any rule in the comment calls', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			// @ts-expect-error A comment text that is not a string.
			await expectMalformed(target, api.addComment('nope', 7));
			// @ts-expect-error An ID that is not text.
			await expectMalformed(target, api.addComment(1, ' '));
			// @ts-expect-error An ID that is not text.
			await expectMalformed(target, api.removeComment(1));
			expect(await commentIds(api, 'TL-1')).toEqual([]);
		});
	});
});
