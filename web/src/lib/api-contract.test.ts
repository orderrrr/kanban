import { describe, expect, it } from 'vitest';
import type { Api } from './api';
import type { ContractTarget } from './contract-targets';
import { fakeTarget, serverTarget } from './contract-targets';
import type {
	ApiErrorCode,
	Column,
	DecisionOption,
	DecisionTab,
	Level,
	PagedComment,
	Schedule,
	Ticket,
	TicketComment
} from './types';
import {
	ApiError,
	answerCharsMax,
	columnFirstCardsMax,
	columnPageCards,
	columns,
	commentCharsMax,
	commentPageComments,
	decisionPageDecisions,
	depthMax,
	descriptionCharsMax,
	levelPageCards,
	noteCharsMax,
	optionLabelCharsMax,
	optionsMax,
	optionsMin,
	optionsSentMax,
	questionCharsMax,
	missingCharWordCharsMin,
	searchQueryCharsMax,
	searchQueryCharsMin,
	searchResultsMax,
	snippetCharsMax,
	snippetLeadChars,
	textCharsMax,
	wrongCharWordCharsMin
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

// Gives the IDs `topLevelTickets` makes for `count`, in board order.
function topLevelIds(count: number): string[] {
	return Array.from({ length: count }, (_unused, index) => `TL-${index + 1}`);
}

// Makes a chain `length` deep, TL-1 at the top down to TL-(length), on an
// empty board.
async function chain(api: Api, length: number): Promise<void> {
	let parent: string | null = null;
	for (let level = 1; level <= length; level += 1) {
		parent = (await api.createTicket(`Level ${level}`, null, parent)).id;
	}
}

// Two options, the first recommended: what most decision tests ask with.
const keep: DecisionOption = { label: 'Keep it', cost: 'No setup', recommended: true };
const move: DecisionOption = { label: 'Move it', cost: 'An hour to set up', recommended: false };
const options = [keep, move];

// Returns the IDs of a tab's decisions on `scope` and below, read a page at
// a time to the end, with how many pages it took.
async function decisionIds(
	api: Api,
	scope: string | null,
	tab: DecisionTab
): Promise<{ ids: string[]; pages: number }> {
	const ids: string[] = [];
	let pages = 0;
	let after: string | null = null;
	do {
		const page = await api.listDecisions(scope, tab, after);
		pages += 1;
		expect(page.decisions.length).toBeLessThanOrEqual(decisionPageDecisions);
		ids.push(...page.decisions.map((decision) => decision.id));
		after = page.next;
	} while (after !== null);
	return { ids, pages };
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
				description: '',
				colour: null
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
				description: '',
				colour: null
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
				// Its own comment and the one on TL-4 below it.
				commentCount: 2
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

		it('counts a comment at depth 3 on each card above it, until it is removed', async () => {
			const { api } = await target.start();
			// TL-1, with TL-2 under it and TL-3 under that.
			await chain(api, 3);
			const comment = await api.addComment('TL-3', 'On the deepest');
			// Each level has one card: TL-1 at the top, and TL-2 under TL-1.
			const cardCount = async (parent: string | null) =>
				(await api.getLevel(parent)).columns.backlog.cards[0]?.commentCount;
			expect([await cardCount(null), await cardCount('TL-1')]).toEqual([1, 1]);
			await api.removeComment(comment.id);
			expect([await cardCount(null), await cardCount('TL-1')]).toEqual([0, 0]);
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
				description: '',
				colour: null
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
			expect(cards.map((card) => card.id)).toEqual(topLevelIds(260));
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

	describe("a column's first cards", () => {
		it('gives the same cards and cursor as the level and its pages, and all at or past the end', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 260);
			const first = (await api.getLevel(null)).columns.backlog;
			const page = await api.listColumn(null, 'backlog', first.next!);
			const joined = await api.listColumnFirst(null, 'backlog', levelPageCards + columnPageCards);
			expect(joined).toEqual({ cards: [...first.cards, ...page.cards], next: page.next });

			const one = await api.listColumnFirst(null, 'backlog', 1);
			expect(one.cards).toEqual(first.cards.slice(0, 1));
			const afterOne = await api.listColumn(null, 'backlog', one.next!);
			expect(afterOne.cards[0]?.id).toBe('TL-2');

			const cut = await api.listColumnFirst(null, 'backlog', 200);
			expect(cut.cards.map((card) => card.id)).toEqual(topLevelIds(200));
			const afterCut = await api.listColumn(null, 'backlog', cut.next!);
			expect(afterCut.cards.map((card) => card.id)).toEqual(topLevelIds(260).slice(200));

			for (const count of [260, 261, columnFirstCardsMax]) {
				const all = await api.listColumnFirst(null, 'backlog', count);
				expect(all.cards.map((card) => card.id)).toEqual(topLevelIds(260));
				expect(all.next).toBeNull();
			}
		});

		it('gives an empty column as no cards and no cursor, under a ticket too, and a short one whole', async () => {
			const { api } = await target.start();
			await chain(api, 2);
			expect(await api.listColumnFirst(null, 'done', 5)).toEqual({ cards: [], next: null });
			expect(await api.listColumnFirst('TL-1', 'done', 5)).toEqual({ cards: [], next: null });
			const under = await api.listColumnFirst('TL-1', 'backlog', 5);
			expect(under.cards.map((card) => card.id)).toEqual(['TL-2']);
			expect(under.next).toBeNull();
		});

		it.each([0, -1, 1.5, columnFirstCardsMax + 1, Number.NaN, Infinity])(
			'refuses the count %d as malformed, before a malformed ID',
			async (count) => {
				const { api } = await target.start();
				await expectMalformed(target, api.listColumnFirst(null, 'backlog', count));
				await expectMalformed(target, api.listColumnFirst('TL-0', 'backlog', count));
			}
		);

		it('refuses a malformed ID, then a ticket that is not there', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			await expectRefused(api.listColumnFirst('TL-0', 'backlog', 1), 'invalid_id');
			await expectRefused(api.listColumnFirst('TL-5555', 'backlog', 1), 'not_found');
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

	describe('decisions', () => {
		it('reads a decision asked at depth 3 at each level above it and at the top', async () => {
			const { api } = await target.start();
			await chain(api, 3);
			await api.createTicket('Elsewhere', null, null);
			const asked = await api.askDecision('TL-3', '  Where should it go?  ', options, 'agent-a');
			expect(asked).toMatchObject({
				id: 'D-1',
				ticketId: 'TL-3',
				ticketName: 'Level 3',
				question: 'Where should it go?',
				options,
				askedBy: 'agent-a',
				state: { open: true }
			});
			for (const scope of ['TL-3', 'TL-2', 'TL-1', null]) {
				const page = await api.listDecisions(scope, 'open', null);
				expect(page.decisions).toEqual([asked]);
				expect(page.counts).toEqual({ open: 1, decided: 0 });
				expect(page.next).toBeNull();
			}
			const elsewhere = await api.listDecisions('TL-4', 'open', null);
			expect(elsewhere.decisions).toEqual([]);
			expect(elsewhere.counts).toEqual({ open: 0, decided: 0 });
		});

		it('counts the open and decided decisions on each level and each card', async () => {
			const { api } = await target.start();
			await chain(api, 3);
			await api.createTicket('Elsewhere', null, null);
			const first = await api.askDecision('TL-3', 'First?', options, 'agent-a');
			await api.askDecision('TL-2', 'Second?', options, 'agent-a');
			await api.askDecision('TL-3', 'Third?', options, 'agent-a');
			await api.decide(first.id, { option: 1 });
			const top = await api.getLevel(null);
			expect(top.decisions).toEqual({ open: 2, decided: 1 });
			const cards = top.columns.backlog.cards.map((card) => [card.id, card.openDecisions]);
			expect(cards).toEqual([
				['TL-1', 2],
				['TL-4', 0]
			]);
			const underOne = await api.getLevel('TL-1');
			expect(underOne.decisions).toEqual({ open: 2, decided: 1 });
			expect(underOne.columns.backlog.cards.map((card) => card.openDecisions)).toEqual([2]);
			const underTwo = await api.getLevel('TL-2');
			expect(underTwo.decisions).toEqual({ open: 2, decided: 1 });
			expect(underTwo.columns.backlog.cards.map((card) => card.openDecisions)).toEqual([1]);
			expect((await api.getLevel('TL-3')).decisions).toEqual({ open: 1, decided: 1 });
		});

		it('decides by an option and by an Other answer, as the operator', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const byOption = await api.askDecision('TL-1', 'Which?', options, 'agent-a');
			const byOther = await api.askDecision('TL-1', 'How?', options, 'agent-a');
			// The later question is decided first: Decided runs by number, newest
			// first, not by when each was decided.
			const othered = await api.decide(byOther.id, { other: '  Both, in turn  ' });
			expect(othered.state).toMatchObject({ open: false, answer: { other: 'Both, in turn' } });
			const optioned = await api.decide(byOption.id, { option: 1 });
			expect(optioned.state).toMatchObject({
				open: false,
				answer: { option: 1 },
				decidedBy: { operator: true },
				note: ''
			});
			const decided = await api.listDecisions(null, 'decided', null);
			expect(decided.decisions).toEqual([othered, optioned]);
			expect(decided.counts).toEqual({ open: 0, decided: 2 });
		});

		it('changes nothing for the same answer again, and refuses another', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const asked = await api.askDecision('TL-1', 'Which?', options, 'agent-a');
			const decided = await api.decide(asked.id, { option: 0 });
			expect(await api.decide(asked.id, { option: 0 })).toEqual(decided);
			await expectRefused(api.decide(asked.id, { option: 1 }), 'already_decided');
			await expectRefused(api.decide(asked.id, { other: 'Keep it' }), 'already_decided');
			const other = await api.askDecision('TL-1', 'How?', options, 'agent-a');
			const otherDecided = await api.decide(other.id, { other: 'Both' });
			expect(await api.decide(other.id, { other: ' Both ' })).toEqual(otherDecided);
		});

		it('reopens a decided decision, and leaves an open one as it is', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const asked = await api.askDecision('TL-1', 'Which?', options, 'agent-a');
			expect(await api.reopen(asked.id)).toEqual(asked);
			await api.decide(asked.id, { other: 'Both' });
			expect(await api.reopen(asked.id)).toEqual(asked);
			const recorded = await api.recordDecision(
				'TL-1',
				'Mine?',
				options,
				'agent-b',
				{ option: 0 },
				''
			);
			const reopened = await api.reopen(recorded.id);
			expect(reopened.state).toEqual({ open: true });
			expect((await api.getLevel(null)).decisions).toEqual({ open: 2, decided: 0 });
			expect(await api.decide(asked.id, { option: 1 })).toMatchObject({
				state: { answer: { option: 1 } }
			});
		});

		it("records an agent's own decision, decided by that agent with its note", async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const recorded = await api.recordDecision(
				'TL-1',
				'Which store?',
				options,
				' agent-b ',
				{ other: ' Both ' },
				' The disk is fast enough. '
			);
			expect(recorded).toMatchObject({
				askedBy: 'agent-b',
				state: {
					open: false,
					answer: { other: 'Both' },
					decidedBy: { agent: 'agent-b' },
					note: 'The disk is fast enough.'
				}
			});
			if (!recorded.state.open) expect(recorded.state.decidedAt).toBe(recorded.askedAt);
			expect((await api.listDecisions('TL-1', 'decided', null)).decisions).toEqual([recorded]);
			expect((await api.getLevel(null)).decisions).toEqual({ open: 0, decided: 1 });
		});

		it('pages three full pages on each tab to the end, each decision once and in order', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const perTab = 3 * decisionPageDecisions;
			for (let number = 1; number <= 2 * perTab; number += 1) {
				await api.askDecision('TL-1', `Question ${number}?`, options, 'agent-a');
			}
			for (let number = 2; number <= 2 * perTab; number += 2) {
				await api.decide(`D-${number}`, { option: 0 });
			}
			const odd = Array.from({ length: perTab }, (_, index) => `D-${2 * index + 1}`);
			const even = Array.from({ length: perTab }, (_, index) => `D-${2 * perTab - 2 * index}`);
			expect(await decisionIds(api, null, 'open')).toEqual({ ids: odd, pages: 3 });
			expect(await decisionIds(api, 'TL-1', 'decided')).toEqual({ ids: even, pages: 3 });
		});

		it('refuses a decision to ask in the order of the rules', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const tooFew = options.slice(0, optionsMin - 1);
			await expectRefused(api.askDecision('TL-x', '', tooFew, ''), 'invalid_id');
			await expectRefused(api.askDecision('TL-9', '', tooFew, ''), 'not_found');
			await expectRefused(api.askDecision('TL-1', '  ', tooFew, 'agent-a'), 'blank');
			await expectRefused(api.askDecision('TL-1', 'Which?', tooFew, ' '), 'blank');
			const longQuestion = 'é'.repeat(questionCharsMax + 1);
			await expectRefused(api.askDecision('TL-1', longQuestion, tooFew, 'agent-a'), 'too_long');
			const longLabel = [{ ...keep, label: 'é'.repeat(optionLabelCharsMax + 1) }, move];
			await expectRefused(api.askDecision('TL-1', 'Which?', longLabel, 'agent-a'), 'too_long');
			const longName = 'é'.repeat(textCharsMax + 1);
			await expectRefused(api.askDecision('TL-1', 'Which?', tooFew, longName), 'too_long');
			await expectRefused(api.askDecision('TL-1', 'Which?', tooFew, 'agent-a'), 'bad_options');
			const none = options.map((option) => ({ ...option, recommended: false }));
			await expectRefused(api.askDecision('TL-1', 'Which?', none, 'agent-a'), 'bad_options');
			const same = [keep, { ...move, label: ' Keep it ' }];
			await expectRefused(api.askDecision('TL-1', 'Which?', same, 'agent-a'), 'bad_options');
			const tooMany = Array.from({ length: optionsMax + 1 }, (_, index) => ({
				label: `Option ${index}`,
				cost: 'None',
				recommended: index === 0
			}));
			await expectRefused(api.askDecision('TL-1', 'Which?', tooMany, 'agent-a'), 'bad_options');
			const most = tooMany.slice(0, optionsMax);
			expect((await api.askDecision('TL-1', 'Which?', most, 'agent-a')).options).toEqual(most);
		});

		it('refuses a decision to record in the order of the rules', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const tooFew = options.slice(0, optionsMin - 1);
			const longQuestion = 'é'.repeat(questionCharsMax + 1);
			const longNote = 'é'.repeat(noteCharsMax + 1);
			// Each request also breaks every rule after the one it is refused for.
			const pastLast = { option: optionsMax };
			await expectRefused(
				api.recordDecision('TL-x', ' ', tooFew, ' ', pastLast, longNote),
				'invalid_id'
			);
			await expectRefused(
				api.recordDecision('TL-9', ' ', tooFew, ' ', pastLast, longNote),
				'not_found'
			);
			await expectRefused(
				api.recordDecision('TL-1', longQuestion, tooFew, ' ', pastLast, ''),
				'blank'
			);
			await expectRefused(
				api.recordDecision('TL-1', 'Which?', tooFew, 'agent-b', { other: ' ' }, longNote),
				'blank'
			);
			await expectRefused(
				api.recordDecision('TL-1', 'Which?', tooFew, 'agent-b', pastLast, longNote),
				'too_long'
			);
			await expectRefused(
				api.recordDecision('TL-1', 'Which?', tooFew, 'agent-b', pastLast, ''),
				'bad_options'
			);
			await expectRefused(
				api.recordDecision('TL-1', 'Which?', options, 'agent-b', { option: options.length }, ''),
				'bad_answer'
			);
			expect((await api.getLevel(null)).decisions).toEqual({ open: 0, decided: 0 });
		});

		it('refuses a decide, a reopen or a list in the order of the rules', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const asked = await api.askDecision('TL-1', 'Which?', options, 'agent-a');
			const pastLast = { option: options.length };
			const longAnswer = { other: 'é'.repeat(answerCharsMax + 1) };
			await expectRefused(api.decide('D-x', { other: ' ' }), 'invalid_id');
			await expectRefused(api.decide('D-99', { other: ' ' }), 'not_found');
			await expectRefused(api.reopen('D-x'), 'invalid_id');
			await expectRefused(api.reopen('D-99'), 'not_found');
			await expectRefused(api.decide(asked.id, { other: ' ' }), 'blank');
			await expectRefused(api.decide(asked.id, longAnswer), 'too_long');
			await expectRefused(api.decide(asked.id, pastLast), 'bad_answer');
			await api.decide(asked.id, { option: 0 });
			// A decided decision refuses a bad answer for the answer's own rule,
			// before it refuses another answer.
			await expectRefused(api.decide(asked.id, { other: ' ' }), 'blank');
			await expectRefused(api.decide(asked.id, longAnswer), 'too_long');
			await expectRefused(api.decide(asked.id, pastLast), 'bad_answer');
			await expectRefused(api.listDecisions('TL-x', 'open', null), 'invalid_id');
			await expectRefused(api.listDecisions('TL-9', 'open', null), 'not_found');
			await expectMalformed(target, api.listDecisions(null, 'open', 'TL-1'));
			expect((await api.getLevel(null)).decisions).toEqual({ open: 0, decided: 1 });
		});
	});

	// Until the server can ask on the board, these run against the fake only.
	describe.skipIf(target === serverTarget)('decisions on the board', () => {
		it("lists and counts a decision on the board at the top level only, beside a ticket's", async () => {
			const { api } = await target.start();
			await chain(api, 2);
			const onTicket = await api.askDecision('TL-2', 'Which ticket?', options, 'agent-a');
			const asked = await api.askDecision(null, '  Which board?  ', options, 'agent-a');
			expect(asked).toMatchObject({
				ticketId: null,
				ticketName: null,
				question: 'Which board?',
				askedBy: 'agent-a',
				state: { open: true }
			});
			const top = await api.listDecisions(null, 'open', null);
			expect(top.decisions).toEqual([onTicket, asked]);
			expect(top.counts).toEqual({ open: 2, decided: 0 });
			for (const scope of ['TL-1', 'TL-2']) {
				const page = await api.listDecisions(scope, 'open', null);
				expect(page.decisions).toEqual([onTicket]);
				expect(page.counts).toEqual({ open: 1, decided: 0 });
			}
			const level = await api.getLevel(null);
			expect(level.decisions).toEqual({ open: 2, decided: 0 });
			expect(level.columns.backlog.cards.map((card) => card.openDecisions)).toEqual([1]);
			expect((await api.getLevel('TL-1')).decisions).toEqual({ open: 1, decided: 0 });
		});

		it('keeps a decision on the board after a reload, still with no ticket', async () => {
			const board = await target.start();
			const asked = await board.api.askDecision(null, 'Which board?', options, 'agent-a');
			const again = await board.reload();
			expect((await again.listDecisions(null, 'open', null)).decisions).toEqual([asked]);
		});

		it('refuses a decision on the board by the same text and option rules', async () => {
			const { api } = await target.start();
			await expectRefused(api.askDecision(null, '  ', options, 'agent-a'), 'blank');
			await expectRefused(api.askDecision(null, 'Which?', [keep], 'agent-a'), 'bad_options');
			await expectRefused(
				api.recordDecision(null, 'Which?', options, 'agent-a', { option: 2 }, ''),
				'bad_answer'
			);
			expect((await api.getLevel(null)).decisions).toEqual({ open: 0, decided: 0 });
		});

		it('decides and reopens a decision on the board, still with no ticket', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const asked = await api.askDecision(null, 'Which board?', options, 'agent-a');
			const decided = await api.decide(asked.id, { option: 1 });
			expect(decided).toMatchObject({
				ticketId: null,
				ticketName: null,
				state: { open: false, answer: { option: 1 }, decidedBy: { operator: true } }
			});
			expect((await api.listDecisions(null, 'decided', null)).decisions).toEqual([decided]);
			expect((await api.getLevel(null)).decisions).toEqual({ open: 0, decided: 1 });
			expect(await api.reopen(asked.id)).toEqual(asked);
			expect((await api.getLevel(null)).decisions).toEqual({ open: 1, decided: 0 });
		});

		it('records a decision on the board, listed as decided at the top level only', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const recorded = await api.recordDecision(
				null,
				'Which board?',
				options,
				'agent-b',
				{ option: 0 },
				'The live one.'
			);
			expect(recorded).toMatchObject({
				ticketId: null,
				ticketName: null,
				state: {
					open: false,
					answer: { option: 0 },
					decidedBy: { agent: 'agent-b' },
					note: 'The live one.'
				}
			});
			expect((await api.listDecisions(null, 'decided', null)).decisions).toEqual([recorded]);
			expect((await api.listDecisions('TL-1', 'decided', null)).decisions).toEqual([]);
			expect((await api.getLevel(null)).decisions).toEqual({ open: 0, decided: 1 });
		});
	});

	describe('malformed decision requests', () => {
		it('are refused before any rule', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const asked = await api.askDecision('TL-1', 'Which?', options, 'agent-a');
			const tooManySent = Array.from({ length: optionsSentMax + 1 }, (_, index) => ({
				label: `Option ${index}`,
				cost: 'None',
				recommended: index === 0
			}));
			await expectMalformed(target, api.askDecision('TL-9', ' ', tooManySent, ' '));
			await expectMalformed(
				target,
				api.recordDecision('TL-9', ' ', tooManySent, ' ', { option: 0 }, '')
			);
			await expectMalformed(target, api.decide('D-99', { option: 1.5 }));
			// @ts-expect-error An option that is not a number.
			await expectMalformed(target, api.decide('D-99', { option: '0' }));
			// A negative option is a whole number, so it is the answer rule's to refuse.
			await expectRefused(api.decide(asked.id, { option: -1 }), 'bad_answer');
			expect((await api.listDecisions(null, 'open', null)).decisions).toEqual([asked]);
		});

		it(`takes ${optionsSentMax} options sent as a rule, not a malformed request`, async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			const mostSent = Array.from({ length: optionsSentMax }, (_, index) => ({
				label: `Option ${index}`,
				cost: 'None',
				recommended: index === 0
			}));
			await expectRefused(api.askDecision('TL-1', 'Which?', mostSent, 'agent-a'), 'bad_options');
		});
	});

	describe('setColour', () => {
		it('sets, changes and clears a colour, kept after a reload and on the card', async () => {
			const board = await target.start();
			await topLevelTickets(board.api, 1);
			expect((await board.api.setColour('TL-1', 'blue')).colour).toBe('blue');
			expect((await board.api.setColour('TL-1', 'purple')).colour).toBe('purple');
			const again = await board.reload();
			expect((await ticketOf(again, 'TL-1')).colour).toBe('purple');
			const level = await again.getLevel(null);
			expect(level.columns.backlog.cards[0]?.colour).toBe('purple');
			expect((await again.setColour('TL-1', null)).colour).toBeNull();
		});

		it('refuses a malformed ID, then an unknown one, then an unknown colour, and keeps the colour', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 1);
			await api.setColour('TL-1', 'green');
			// @ts-expect-error A colour the board does not offer.
			await expectRefused(api.setColour('TL-0', 'pink'), 'invalid_id');
			// @ts-expect-error A colour the board does not offer.
			await expectRefused(api.setColour('TL-5555', 'pink'), 'not_found');
			// @ts-expect-error A colour the board does not offer.
			await expectRefused(api.setColour('TL-1', 'pink'), 'bad_colour');
			// @ts-expect-error A colour name in the wrong case.
			await expectRefused(api.setColour('TL-1', 'Red'), 'bad_colour');
			expect((await ticketOf(api, 'TL-1')).colour).toBe('green');
		});
	});

	describe('searchTickets', () => {
		it('finds a part word in a name, in any case, marked', async () => {
			const { api } = await target.start();
			await api.createTicket('Nightly Backup script', null, null);
			expect((await api.searchTickets('BACK')).results).toEqual([
				{
					ticketId: 'TL-1',
					ticketName: 'Nightly Backup script',
					column: 'backlog',
					match: { in: 'name', marks: [[8, 12]] }
				}
			]);
		});

		it('marks in characters after an accent and an emoji, in a name, a description and a comment', async () => {
			const { api } = await target.start();
			await api.createTicket('é 🙂 zebra', null, null);
			const described = await api.createTicket('Notes', null, null);
			await api.setDescription(described.id, 'É🙂 walrus');
			const commented = await api.createTicket('Talk', null, null);
			const comment = await api.addComment(commented.id, 'İ🙂 narwhal');
			expect((await api.searchTickets('zebra')).results[0]?.match).toEqual({
				in: 'name',
				marks: [[4, 9]]
			});
			expect((await api.searchTickets('walrus')).results[0]?.match).toEqual({
				in: 'description',
				text: 'É🙂 walrus',
				marks: [[3, 9]]
			});
			expect((await api.searchTickets('narwhal')).results[0]?.match).toEqual({
				in: 'comment',
				text: 'İ🙂 narwhal',
				marks: [[3, 10]],
				commentId: comment.id,
				at: comment.at
			});
			// "É" and "İ" lower to "é" and "i", each in one character.
			expect((await api.searchTickets('é🙂 wal')).results.map((result) => result.ticketId)).toEqual(
				[described.id]
			);
			expect((await api.searchTickets('i🙂 nar')).results.map((result) => result.ticketId)).toEqual(
				[commented.id]
			);
		});

		it('finds a ticket by its ID, after a name that holds the ID', async () => {
			const { api } = await target.start();
			await topLevelTickets(api, 12);
			expect((await api.searchTickets('TL-12')).results).toEqual([
				{
					ticketId: 'TL-12',
					ticketName: 'Ticket 12',
					column: 'backlog',
					match: { in: 'id', marks: [[0, 5]] }
				}
			]);
			const named = await api.createTicket('See TL-12', null, null);
			const order = (await api.searchTickets('TL-12')).results.map((result) => result.ticketId);
			expect(order).toEqual([named.id, 'TL-12']);
		});

		it('needs every word in one field, joins overlapping marks and keeps touching ones apart', async () => {
			const { api } = await target.start();
			const ticket = await api.createTicket('Nightly backup script', null, null);
			await api.setDescription(ticket.id, 'Runs at night');
			expect((await api.searchTickets('script nightly')).results[0]?.match).toEqual({
				in: 'name',
				marks: [
					[0, 7],
					[15, 21]
				]
			});
			expect((await api.searchTickets('runs script')).results).toEqual([]);
			expect((await api.searchTickets('back kup')).results[0]?.match).toEqual({
				in: 'name',
				marks: [[8, 14]]
			});
			expect((await api.searchTickets('back up')).results[0]?.match).toEqual({
				in: 'name',
				marks: [
					[8, 12],
					[12, 14]
				]
			});
		});

		it(`forgives one wrong character from ${wrongCharWordCharsMin} characters and one missing from ${missingCharWordCharsMin}`, async () => {
			const { api } = await target.start();
			await api.createTicket('Paper and backup', null, null);
			expect((await api.searchTickets('bakkup')).results[0]?.match).toEqual({
				in: 'name',
				marks: [[10, 16]]
			});
			expect((await api.searchTickets('backp')).results[0]?.match).toEqual({
				in: 'name',
				marks: [[10, 16]]
			});
			expect((await api.searchTickets('papar')).results).toEqual([]);
			expect((await api.searchTickets('papr')).results).toEqual([]);
			expect((await api.searchTickets('bakkop')).results).toEqual([]);
		});

		it('takes an exact match anywhere, else the earliest fuzzy one, a wrong character before a missing one', async () => {
			const { api } = await target.start();
			await api.createTicket('bakkup and backup', null, null);
			await api.createTicket('bakkup and backap', null, null);
			await api.createTicket('abcdeXf', null, null);
			expect((await api.searchTickets('backup')).results.map((result) => result.match)).toEqual([
				{ in: 'name', marks: [[11, 17]] },
				{ in: 'name', marks: [[0, 6]] }
			]);
			// "abcdeX" has one wrong character, and "abcdeXf" one more.
			expect((await api.searchTickets('abcdef')).results[0]?.match).toEqual({
				in: 'name',
				marks: [[0, 6]]
			});
		});

		it("gives the ticket's newest matching comment, and a sub-ticket's comment to the sub-ticket", async () => {
			const { api } = await target.start();
			const parent = await api.createTicket('Report', null, null);
			await api.addComment(parent.id, 'The backup failed');
			const newer = await api.addComment(parent.id, 'The backup ran');
			await api.addComment(parent.id, 'Nothing to say');
			const child = await api.createTicket('Child', null, parent.id);
			await api.addComment(child.id, 'A walrus backup');
			expect((await api.searchTickets('backup')).results).toEqual([
				{
					ticketId: child.id,
					ticketName: 'Child',
					column: 'backlog',
					match: expect.objectContaining({ in: 'comment', text: 'A walrus backup' })
				},
				{
					ticketId: parent.id,
					ticketName: 'Report',
					column: 'backlog',
					match: {
						in: 'comment',
						text: 'The backup ran',
						marks: [[4, 10]],
						commentId: newer.id,
						at: newer.at
					}
				}
			]);
			const walrus = await api.searchTickets('walrus');
			expect(walrus.results.map((result) => result.ticketId)).toEqual([child.id]);
		});

		it('gives each ticket once, by its best field, an exact match in a later field over a fuzzy one in its name', async () => {
			const { api } = await target.start();
			const all = await api.createTicket('Backup', null, null);
			await api.setDescription(all.id, 'The backup');
			await api.addComment(all.id, 'Backup again');
			const exact = await api.createTicket('Backop', null, null);
			await api.setDescription(exact.id, 'backup');
			expect((await api.searchTickets('backup')).results).toEqual([
				expect.objectContaining({ ticketId: all.id, match: { in: 'name', marks: [[0, 6]] } }),
				expect.objectContaining({
					ticketId: exact.id,
					match: { in: 'description', text: 'backup', marks: [[0, 6]] }
				})
			]);
		});

		it('puts exact matches first, then name, description, comment, then the newest ticket', async () => {
			const { api } = await target.start();
			const fuzzy = await api.createTicket('Backop', null, null);
			const oldComment = await api.createTicket('Old', null, null);
			await api.addComment(oldComment.id, 'backup');
			const described = await api.createTicket('Notes', null, null);
			await api.setDescription(described.id, 'backup');
			const newComment = await api.createTicket('New', null, null);
			await api.addComment(newComment.id, 'backup');
			const named = await api.createTicket('Backup', null, null);
			const order = (await api.searchTickets('backup')).results.map((result) => result.ticketId);
			expect(order).toEqual([named.id, described.id, newComment.id, oldComment.id, fuzzy.id]);
		});

		it(`gives the whole text up to ${snippetCharsMax} characters, and ${snippetCharsMax} from ${snippetLeadChars} before the first mark of a longer one`, async () => {
			const { api } = await target.start();
			const atLimit = `backup${'y'.repeat(snippetCharsMax - 'backup'.length)}`;
			const whole = await api.createTicket('Whole', null, null);
			await api.setDescription(whole.id, atLimit);
			const middle = await api.createTicket('Middle', null, null);
			await api.setDescription(
				middle.id,
				`${'x'.repeat(snippetLeadChars * 2)}backup${'y'.repeat(snippetCharsMax)}`
			);
			const results = await api.searchTickets('backup');
			const matchOf = (id: string) =>
				results.results.find((result) => result.ticketId === id)?.match;
			expect(matchOf(whole.id)).toEqual({ in: 'description', text: atLimit, marks: [[0, 6]] });
			expect(matchOf(middle.id)).toEqual({
				in: 'description',
				text: `${'x'.repeat(snippetLeadChars)}backup${'y'.repeat(snippetCharsMax - snippetLeadChars - 'backup'.length)}`,
				marks: [[snippetLeadChars, snippetLeadChars + 'backup'.length]]
			});
		});

		it('starts the snippet at the start, or ends it at the end, when the mark is near one', async () => {
			const { api } = await target.start();
			const early = await api.createTicket('Early', null, null);
			await api.setDescription(early.id, `ab backup${'y'.repeat(snippetCharsMax * 2)}`);
			const late = await api.createTicket('Late', null, null);
			await api.setDescription(late.id, `${'x'.repeat(snippetCharsMax * 2)}backup zz`);
			const results = (await api.searchTickets('backup')).results;
			const matchOf = (id: string) => results.find((result) => result.ticketId === id)?.match;
			expect(matchOf(early.id)).toEqual({
				in: 'description',
				text: `ab backup${'y'.repeat(snippetCharsMax - 9)}`,
				marks: [[3, 9]]
			});
			expect(matchOf(late.id)).toEqual({
				in: 'description',
				text: `${'x'.repeat(snippetCharsMax - 9)}backup zz`,
				marks: [[snippetCharsMax - 9, snippetCharsMax - 3]]
			});
		});

		it('cuts a mark that runs past the snippet, and drops one after it', async () => {
			const { api } = await target.start();
			const ticket = await api.createTicket('Report', null, null);
			const gap = 'y'.repeat(snippetCharsMax - snippetLeadChars - 6 - 4);
			await api.setDescription(
				ticket.id,
				`${'x'.repeat(snippetLeadChars)}alpha ${gap}betagamma ${'z'.repeat(50)}delta`
			);
			expect((await api.searchTickets('alpha betagamma delta')).results[0]?.match).toEqual({
				in: 'description',
				text: expect.any(String),
				marks: [
					[snippetLeadChars, snippetLeadChars + 5],
					[snippetCharsMax - 4, snippetCharsMax]
				]
			});
		});

		it('counts a snippet in characters, with accents and emoji around the mark', async () => {
			const { api } = await target.start();
			const ticket = await api.createTicket('Report', null, null);
			// 100 characters before the mark, and 100 after: 206 in all.
			await api.setDescription(ticket.id, `${'é🙂'.repeat(50)}backup${'🙂'.repeat(100)}`);
			// The snippet ends at the text's end, so it starts 206 - 160 = 46 in.
			expect((await api.searchTickets('backup')).results[0]?.match).toEqual({
				in: 'description',
				text: `${'é🙂'.repeat(27)}backup${'🙂'.repeat(100)}`,
				marks: [[54, 60]]
			});
		});

		it(`finds nothing under ${searchQueryCharsMin} characters or with no word of ${searchQueryCharsMin}, after the trim`, async () => {
			const { api } = await target.start();
			await api.createTicket('ab a b c abc', null, null);
			expect((await api.searchTickets('ab')).results).toEqual([]);
			expect((await api.searchTickets('  ab  ')).results).toEqual([]);
			expect((await api.searchTickets('a b c')).results).toEqual([]);
			expect((await api.searchTickets('b\tabc')).results).toHaveLength(1);
		});

		it(`takes ${searchQueryCharsMax} characters, counted in characters and after the trim, and refuses one more`, async () => {
			const { api } = await target.start();
			const most = 'x'.repeat(searchQueryCharsMax);
			expect((await api.searchTickets(most)).results).toEqual([]);
			expect((await api.searchTickets(` ${most} `)).results).toEqual([]);
			expect((await api.searchTickets('🙂'.repeat(searchQueryCharsMax))).results).toEqual([]);
			await expectRefused(api.searchTickets(`${most}x`), 'too_long');
			await expectRefused(api.searchTickets('🙂'.repeat(searchQueryCharsMax + 1)), 'too_long');
		});

		it('does not count a word with a NUL as one the index can find, but still matches it', async () => {
			const { api } = await target.start();
			const ticket = await api.createTicket('ab\0cde form', null, null);
			expect((await api.searchTickets('ab\0cde')).results).toEqual([]);
			expect(
				(await api.searchTickets('ab\0cde form')).results.map((result) => result.ticketId)
			).toEqual([ticket.id]);
		});

		it('says it did not stop at the cap when it read every row', async () => {
			const { api } = await target.start();
			await api.createTicket('Backup', null, null);
			expect((await api.searchTickets('backup')).capped).toBe(false);
			expect((await api.searchTickets('ab')).capped).toBe(false);
		});

		// Each pass reads both names, 4 rows in all: a cap of 4 reads them all,
		// and a cap of 3 stops the fuzzy pass, with the same results.
		it('counts the rows it reads over both passes, and says when it stopped at the cap', async () => {
			const whole = (await target.start(4)).api;
			const capped = (await target.start(3)).api;
			for (const api of [whole, capped]) {
				await api.createTicket('Backup', null, null);
				await api.createTicket('Backup', null, null);
			}
			const page = await whole.searchTickets('backup');
			expect(page.capped).toBe(false);
			expect(page.results.map((result) => result.ticketId)).toEqual(['TL-2', 'TL-1']);
			expect(await capped.searchTickets('backup')).toEqual({ ...page, capped: true });
		});

		it('gives the newest matches it read when it stops at the cap', async () => {
			const { api } = await target.start(2);
			for (let count = 0; count < 3; count++) await api.createTicket('Backup', null, null);
			const page = await api.searchTickets('backup');
			expect(page.capped).toBe(true);
			expect(page.results.map((result) => result.ticketId)).toEqual(['TL-3', 'TL-2']);
		});

		it('counts the rows a short word beside a common one does not match', async () => {
			// Each pass reads both comments, which "q" then fails: 4 rows.
			const whole = (await target.start(4)).api;
			const capped = (await target.start(3)).api;
			for (const api of [whole, capped]) {
				for (const name of ['Report', 'Notes']) {
					const ticket = await api.createTicket(name, null, null);
					await api.addComment(ticket.id, 'A comment');
				}
			}
			expect(await whole.searchTickets('comment q')).toEqual({ results: [], capped: false });
			expect(await capped.searchTickets('comment q')).toEqual({ results: [], capped: true });
		});

		// The fuzzy pass's halves ("bac", "kup") propose rows that do not match,
		// or whose ticket is already found, across names, a description and
		// comments, and each counts: 9 rows.
		it('counts the rows the fuzzy halves propose, in every field', async () => {
			for (const [cap, capped] of [
				[9, false],
				[8, true]
			] as const) {
				const { api } = await target.start(cap);
				const first = await api.createTicket('Bachelor', null, null);
				await api.createTicket('Backup', null, null);
				const third = await api.createTicket('Checkup', null, null);
				await api.setDescription(third.id, 'a backpack');
				await api.addComment(first.id, 'a bakup note');
				const comment = await api.addComment(first.id, 'backup here');
				await api.addComment(third.id, 'backu');
				const page = await api.searchTickets('backup');
				expect(page.capped).toBe(capped);
				expect(
					page.results.map((result) => [
						result.ticketId,
						result.match.in === 'comment' ? result.match.commentId : result.match.in
					])
				).toEqual([
					['TL-2', 'name'],
					['TL-1', comment.id]
				]);
			}
		});

		it('reads quotes and operators as text', async () => {
			const { api } = await target.start();
			await api.createTicket('Say "back*" OR', null, null);
			await api.createTicket('Backup NOT here', null, null);
			expect(
				(await api.searchTickets('"back*" OR')).results.map((result) => result.ticketId)
			).toEqual(['TL-1']);
			expect(
				(await api.searchTickets('NOT here')).results.map((result) => result.ticketId)
			).toEqual(['TL-2']);
		});

		it('leaves out a removed ticket and its comments, after a reload too', async () => {
			const board = await target.start();
			const gone = await board.api.createTicket('Walrus gone', null, null);
			await board.api.addComment(gone.id, 'A narwhal note');
			await board.api.removeTicket(gone.id);
			expect((await board.api.searchTickets('walrus')).results).toEqual([]);
			expect((await board.api.searchTickets('narwhal')).results).toEqual([]);
			const again = await board.reload();
			expect((await again.searchTickets('walrus')).results).toEqual([]);
		});

		it(`gives the ${searchResultsMax} newest of equal matches`, async () => {
			const { api } = await target.start();
			for (let number = 1; number <= searchResultsMax + 1; number += 1) {
				await api.createTicket('Backup', null, null);
			}
			const results = (await api.searchTickets('backup')).results;
			expect(results).toHaveLength(searchResultsMax);
			expect(results[0]?.ticketId).toBe(`TL-${searchResultsMax + 1}`);
			expect(results.at(-1)?.ticketId).toBe('TL-2');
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
			// @ts-expect-error A colour that is not text or null.
			await expectMalformed(target, api.setColour('nope', 7));
			// @ts-expect-error An ID that is not text.
			await expectMalformed(target, api.setColour(1, 'red'));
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
				description: '',
				colour: null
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
