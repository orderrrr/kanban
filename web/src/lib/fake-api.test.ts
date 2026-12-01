import { describe, expect, it } from 'vitest';
import type { Api } from './api';
import type { BoardStorage } from './fake-api';
import {
	MalformedRequest,
	UnreadableBoard,
	boardCountsFit,
	commentLimitReached,
	createFakeApi,
	storageKey,
	ticketLimitReached
} from './fake-api';
import { seedComments, seedTickets } from './seed';
import { levelOf } from './tickets';
import type { ApiErrorCode, Column, Schedule, Ticket, TicketColour } from './types';
import {
	ApiError,
	commentCharsMax,
	commentsMax,
	depthMax,
	descriptionCharsMax,
	generatedNumberMax,
	columnFirstCardsMax,
	columnPageCards,
	commentPageComments,
	isColumnPage,
	isCommentPage,
	isLevel,
	levelPageCards,
	textCharsMax,
	ticketCommentsMax,
	ticketsMax
} from './types';

const today = '2026-11-03';
// The fake API's clock, fixed so comment times are known.
const clock = () => new Date('2026-11-03T09:00:00Z');
const backwards: Schedule = { start: '2026-11-05', due: '2026-11-04' };

// The seed's highest generated ID is TL-119, so the next one is TL-120.
const generatedNext = 'TL-120';

// A stand-in for `localStorage` that can also be told to fail on save.
class MemoryStorage implements BoardStorage {
	items = new Map<string, string>();
	failSaves = false;

	getItem(key: string): string | null {
		return this.items.get(key) ?? null;
	}

	setItem(key: string, value: string): void {
		if (this.failSaves) throw new Error('storage full');
		this.items.set(key, value);
	}
}

function freshApi(): { api: Api; storage: MemoryStorage } {
	const storage = new MemoryStorage();
	return { api: createFakeApi(storage, today, clock), storage };
}

// An `Api` over a saved board holding exactly `tickets`.
function savedApi(tickets: Ticket[], generatedNumberNext: number): Api {
	const storage = new MemoryStorage();
	const board = { tickets, generatedNumberNext, comments: [], commentNumberNext: 1 };
	storage.items.set(storageKey, JSON.stringify(board));
	return createFakeApi(storage, today, clock);
}

function ticket(id: string, parent: string | null, column: Column = 'todo'): Ticket {
	return {
		id,
		name: `Name of ${id}`,
		column,
		schedule: null,
		parent,
		description: '',
		colour: null
	};
}

// A chain `length` deep from TL-1 down to TL-(length).
function chain(length: number): Ticket[] {
	return Array.from({ length }, (_unused, level) =>
		ticket(`TL-${level + 1}`, level === 0 ? null : `TL-${level}`)
	);
}

async function expectRefused(request: Promise<unknown>, code: ApiErrorCode): Promise<void> {
	const error = await request.then(
		() => null,
		(reason: unknown) => reason
	);
	expect(error).toBeInstanceOf(ApiError);
	if (error instanceof ApiError) expect(error.code).toBe(code);
}

async function expectMalformed(request: Promise<unknown>): Promise<void> {
	const error = await request.then(
		() => null,
		(reason: unknown) => reason
	);
	expect(error).toBeInstanceOf(MalformedRequest);
}

// Returns the ticket `id` whole, as its own level gives it.
async function findTicket(api: Api, id: string): Promise<Ticket | null> {
	return (await api.getLevel(id)).parent;
}

// Returns the board the fake saved in `storage`, as it wrote it.
function savedBoard(storage: MemoryStorage): { tickets: unknown[]; comments: unknown[] } {
	return JSON.parse(storage.items.get(storageKey) ?? 'null');
}

describe('loading', () => {
	it('seeds and saves the board on the first visit', async () => {
		const { api, storage } = freshApi();
		const tickets = seedTickets(today);
		const comments = seedComments(today);
		expect(await api.getLevel(null)).toEqual(levelOf(tickets, comments, [], null));
		expect(savedBoard(storage)).toMatchObject({ tickets, comments });
	});

	it('reads the saved board on the next visit', async () => {
		const { api, storage } = freshApi();
		await api.renameTicket('TL-6', 'Renamed');
		const again = createFakeApi(storage, '2027-01-01', clock);
		expect((await findTicket(again, 'TL-6'))?.name).toBe('Renamed');
	});

	it('reads a saved board whose next number is one above its highest, nested depthMax deep', async () => {
		const api = savedApi(chain(depthMax), depthMax + 1);
		expect((await api.getLevel(`TL-${depthMax}`)).trail).toHaveLength(depthMax);
		expect((await api.createTicket('Next', null, null)).id).toBe(`TL-${depthMax + 1}`);
	});

	const good = ticket('TL-900', null);
	const saved = (tickets: unknown[], generatedNumberNext: unknown = 902) =>
		JSON.stringify({ tickets, generatedNumberNext, comments: [], commentNumberNext: 1 });
	// Gives a whole board with one field changed, so the load refuses it for
	// that field's rule.
	const changed = (field: string, value: unknown) =>
		JSON.stringify({ ...JSON.parse(saved([good])), [field]: value });
	// Gives a whole board with one field left out.
	const without = (field: string) => {
		const board: Record<string, unknown> = JSON.parse(saved([good]));
		delete board[field];
		return JSON.stringify(board);
	};

	it.each([
		['not JSON', 'not json'],
		['not an object', 'null'],
		['tickets that are not a list', changed('tickets', 3)],
		['no generatedNumberNext', without('generatedNumberNext')],
		['a generatedNumberNext that is not a whole number', changed('generatedNumberNext', 902.5)],
		['a ticket that is not an object', changed('tickets', [null])],
		['no comments', without('comments')],
		['a comment that is not an object', changed('comments', [null])],
		['no commentNumberNext', without('commentNumberNext')],
		['a commentNumberNext that is not a whole number', changed('commentNumberNext', 1.5)],
		['a commentNumberNext that is text', changed('commentNumberNext', '1')],
		['a generatedNumberNext equal to the highest TL number', saved([ticket('TL-5', null)], 5)],
		['a generatedNumberNext below the highest TL number', saved([ticket('TL-5', null)], 2)],
		['duplicate IDs', saved([good, good])],
		['a parent that is not on the board', saved([ticket('TL-1', 'TL-9')], 2)],
		['a parent loop', saved([ticket('TL-1', 'TL-2'), ticket('TL-2', 'TL-1')], 3)],
		['a ticket that is its own parent', saved([ticket('TL-1', 'TL-1')], 2)],
		['nesting deeper than depthMax', saved(chain(depthMax + 1), depthMax + 2)],
		['a ticket missing its fields', saved([{}])],
		[
			'a ticket with no parent field',
			saved([
				{ id: 'TL-900', name: 'x', column: 'todo', schedule: null, description: '', colour: null }
			])
		],
		['a malformed ticket ID', saved([{ ...good, id: 'TL-0' }])],
		['a ticket ID in a list', saved([{ ...good, id: ['TL-900'] }])],
		['a name that is not text', saved([{ ...good, name: 5 }])],
		['a typed DEV- ID', saved([{ ...good, id: 'DEV-7' }])],
		// The trail rule refuses this too, as no ticket is TL-0; the HTTP `Api`
		// tests prove the ID rule on its own.
		['a malformed parent ID', saved([{ ...good, parent: 'TL-0' }])],
		['a blank name', saved([{ ...good, name: '' }])],
		['an untrimmed name', saved([{ ...good, name: ' x' }])],
		['a name over textCharsMax', saved([{ ...good, name: 'é'.repeat(textCharsMax + 1) }])],
		['an unknown column', saved([{ ...good, column: 'blocked' }])],
		['a backwards schedule', saved([{ ...good, schedule: backwards }])],
		['a schedule missing its due date', saved([{ ...good, schedule: { start: '2026-11-03' } }])]
	])('refuses a saved board with %s, and keeps it', (_description, board) => {
		const storage = new MemoryStorage();
		storage.items.set(storageKey, board);
		expect(() => createFakeApi(storage, today, clock)).toThrow(UnreadableBoard);
		expect(storage.items.get(storageKey)).toBe(board);
	});

	it('fails to start when the first visit cannot save the seed board', () => {
		const storage = new MemoryStorage();
		storage.failSaves = true;
		expect(() => createFakeApi(storage, today, clock)).toThrow('storage full');
		expect(storage.items.has(storageKey)).toBe(false);
	});

	it('keeps the board unchanged when saving fails', async () => {
		const { api, storage } = freshApi();
		storage.failSaves = true;
		await expect(api.renameTicket('TL-1', 'Lost')).rejects.toThrow('storage full');
		await expect(api.createTicket('Lost', null, null)).rejects.toThrow('storage full');
		await expect(api.removeTicket('TL-17')).rejects.toThrow('storage full');
		expect(savedBoard(storage).tickets).toEqual(seedTickets(today));
		expect(await api.getLevel(null)).toEqual(
			levelOf(seedTickets(today), seedComments(today), [], null)
		);
		storage.failSaves = false;
		// The failed create took no number.
		expect((await api.createTicket('Kept', null, null)).id).toBe(generatedNext);
	});

	it('hands out copies, so changing one does not change the board', async () => {
		const { api } = freshApi();
		const level = await api.getLevel('TL-1');
		level.parent!.name = 'Changed outside';
		level.columns.done.cards[0]!.name = 'Changed outside';
		const changed = await api.renameTicket('TL-1', 'Inside');
		changed.name = 'Changed outside too';
		const again = await api.getLevel('TL-1');
		expect(again.parent?.name).toBe('Inside');
		expect(again.columns.done.cards[0]?.name).toBe('Write the design note');
	});
});

describe('createTicket', () => {
	it('continues the seed count, and never reuses a number, even after removal and a reload', async () => {
		const { api, storage } = freshApi();
		expect((await api.createTicket('First', null, null)).id).toBe('TL-120');
		await api.removeTicket('TL-120');
		expect((await api.createTicket('Second', null, null)).id).toBe('TL-121');
		await api.removeTicket('TL-121');
		const again = createFakeApi(storage, today, clock);
		expect((await again.createTicket('Third', null, null)).id).toBe('TL-122');
	});

	it('uses the saved next number, not the highest on the board', async () => {
		const api = savedApi([ticket('TL-7', null)], 50);
		expect((await api.createTicket('Next', null, null)).id).toBe('TL-50');
	});

	it('gives out the last number, then refuses the next ticket', async () => {
		const api = savedApi([], generatedNumberMax);
		expect((await api.createTicket('Last', null, null)).id).toBe(`TL-${generatedNumberMax}`);
		await expectRefused(api.createTicket('None left', null, null), 'ticket_limit');
	});

	it('refuses each rule in the order the Api gives', async () => {
		const { api } = freshApi();
		const long = 'é'.repeat(textCharsMax + 1);
		await expectRefused(api.createTicket('', backwards, 'TL-0'), 'invalid_id');
		await expectRefused(api.createTicket('', backwards, 'TL-5555'), 'not_found');
		await expectRefused(api.createTicket('', backwards, 'TL-24'), 'blank');
		await expectRefused(api.createTicket(long, backwards, 'TL-118'), 'too_long');
		await expectRefused(api.createTicket('x', backwards, 'TL-118'), 'bad_schedule');
		await expectRefused(api.createTicket('x', null, 'TL-118'), 'depth_limit');
	});
});

describe("loading a saved board's colours", () => {
	const saved = {
		id: 'TL-7',
		name: 'Saved',
		column: 'done',
		schedule: null,
		parent: null,
		description: ''
	};

	function load(ticket: object): Api {
		const storage = new MemoryStorage();
		const board = { tickets: [ticket], generatedNumberNext: 8, comments: [], commentNumberNext: 1 };
		storage.items.set(storageKey, JSON.stringify(board));
		return createFakeApi(storage, today, clock);
	}

	it('gives a ticket saved before colours none', async () => {
		const level = await load(saved).getLevel(null);
		expect(level.columns.done.cards.map((card) => card.colour)).toEqual([null]);
	});

	it('keeps a saved colour', async () => {
		const level = await load({ ...saved, colour: 'blue' }).getLevel(null);
		expect(level.columns.done.cards.map((card) => card.colour)).toEqual(['blue']);
	});

	it.each([
		['not a colour', 'pink'],
		['not text', 3]
	])('refuses a saved colour %s', (_why, colour) => {
		expect(() => load({ ...saved, colour })).toThrow(UnreadableBoard);
	});
});

describe("loading a saved board's descriptions", () => {
	it.each([
		['not text', 7],
		['with spaces at an end', ' padded'],
		['too long', 'x'.repeat(descriptionCharsMax + 1)]
	])('refuses a saved description %s', (_why, description) => {
		const storage = new MemoryStorage();
		const bad = {
			id: 'TL-7',
			name: 'Bad',
			column: 'done',
			schedule: null,
			parent: null,
			description
		};
		const board = { tickets: [bad], generatedNumberNext: 8, comments: [], commentNumberNext: 1 };
		storage.items.set(storageKey, JSON.stringify(board));
		expect(() => createFakeApi(storage, today, clock)).toThrow(UnreadableBoard);
	});
});

describe('comments', () => {
	it("keeps none of a removed ticket's comments", async () => {
		const { api, storage } = freshApi();
		// TL-6 holds C-4 in the seed.
		await api.removeTicket('TL-6');
		expect(savedBoard(storage).comments).not.toContainEqual(expect.objectContaining({ id: 'C-4' }));
	});

	it("adds one with the next ID, trimmed, stamped with the API's clock, kept after a reload", async () => {
		const { api, storage } = freshApi();
		const added = await api.addComment('TL-17', '  Looks good\nShip it \n');
		expect(added).toEqual({
			id: 'C-5',
			ticketId: 'TL-17',
			text: 'Looks good\nShip it',
			at: '2026-11-03T09:00:00.000Z'
		});
		const again = createFakeApi(storage, today, clock);
		const page = await again.listComments('TL-17', null);
		expect(page.comments[0]).toEqual({ ...added, ticketName: 'Disk space alert' });
	});

	it.each([
		['with a malformed ID', { id: 'c-1' }],
		['with an ID in a list', { id: ['C-1'] }],
		['with text that is a number', { text: 5 }],
		['on a ticket that is not there', { ticketId: 'TL-404' }],
		['with padded text', { text: ' padded' }],
		['with blank text', { text: '' }],
		['with a time that is not one', { at: 'yesterday' }]
	])('refuses a saved comment %s', (_why, change) => {
		const storage = new MemoryStorage();
		const owner = {
			id: 'TL-7',
			name: 'Owner',
			column: 'done',
			schedule: null,
			parent: null,
			description: '',
			colour: null
		};
		const comment = {
			id: 'C-1',
			ticketId: 'TL-7',
			text: 'Fine',
			at: '2026-11-03T09:00:00.000Z',
			...change
		};
		storage.items.set(
			storageKey,
			JSON.stringify({
				tickets: [owner],
				generatedNumberNext: 8,
				comments: [comment],
				commentNumberNext: 2
			})
		);
		expect(() => createFakeApi(storage, today, clock)).toThrow(UnreadableBoard);
	});

	// A saved board with TL-7, `count` comments on it, and its sub-ticket TL-8
	// with none.
	function boardWithComments(count: number, commentNumberNext = count + 1) {
		const storage = new MemoryStorage();
		const owner = {
			id: 'TL-7',
			name: 'Owner',
			column: 'done',
			schedule: null,
			parent: null,
			description: '',
			colour: null
		};
		// A sub-ticket of TL-7, with no comments of its own.
		const part = { ...owner, id: 'TL-8', name: 'Part', parent: 'TL-7' };
		const comments = Array.from({ length: count }, (_unused, index) => ({
			id: `C-${index + 1}`,
			ticketId: 'TL-7',
			text: 'Fine',
			at: '2026-11-03T09:00:00.000Z'
		}));
		storage.items.set(
			storageKey,
			JSON.stringify({
				tickets: [owner, part],
				generatedNumberNext: 9,
				comments,
				commentNumberNext
			})
		);
		return storage;
	}

	it('refuses a comment once the numbers have run out', async () => {
		const api = createFakeApi(boardWithComments(0, generatedNumberMax + 1), today, clock);
		await expectRefused(api.addComment('TL-7', 'Too late'), 'comment_limit');
	});

	it(`refuses a comment on a ticket that has ${ticketCommentsMax} of its own, after the other checks`, async () => {
		const api = createFakeApi(boardWithComments(ticketCommentsMax), today, clock);
		await expectRefused(api.addComment('TL-7', ' '), 'blank');
		await expectRefused(api.addComment('TL-7', 'One more'), 'comment_limit');
	});

	it("counts only a ticket's own comments toward its limit, not its parent's", async () => {
		const api = createFakeApi(boardWithComments(ticketCommentsMax), today, clock);
		expect((await api.addComment('TL-8', 'On the part')).ticketId).toBe('TL-8');
	});

	it.each([
		['too long', { text: 'x'.repeat(commentCharsMax + 1) }],
		['with a time not in the form toISOString writes', { at: '2026-11-03T09:00:00Z' }]
	])('refuses a saved comment %s', (_why, change) => {
		const storage = new MemoryStorage();
		const owner = {
			id: 'TL-7',
			name: 'Owner',
			column: 'done',
			schedule: null,
			parent: null,
			description: '',
			colour: null
		};
		const comment = {
			id: 'C-1',
			ticketId: 'TL-7',
			text: 'Fine',
			at: '2026-11-03T09:00:00.000Z',
			...change
		};
		storage.items.set(
			storageKey,
			JSON.stringify({
				tickets: [owner],
				generatedNumberNext: 8,
				comments: [comment],
				commentNumberNext: 2
			})
		);
		expect(() => createFakeApi(storage, today, clock)).toThrow(UnreadableBoard);
	});

	it('refuses saved comments with the same ID twice', () => {
		const twice = boardWithComments(2);
		const saved = JSON.parse(twice.items.get(storageKey) ?? '{}');
		saved.comments[1].id = 'C-1';
		twice.items.set(storageKey, JSON.stringify(saved));
		expect(() => createFakeApi(twice, today, clock)).toThrow(UnreadableBoard);
	});

	it('refuses a saved comment count that is not above every number used', () => {
		const storage = new MemoryStorage();
		const owner = {
			id: 'TL-7',
			name: 'Owner',
			column: 'done',
			schedule: null,
			parent: null,
			description: '',
			colour: null
		};
		const comment = { id: 'C-3', ticketId: 'TL-7', text: 'Fine', at: '2026-11-03T09:00:00.000Z' };
		storage.items.set(
			storageKey,
			JSON.stringify({
				tickets: [owner],
				generatedNumberNext: 8,
				comments: [comment],
				commentNumberNext: 3
			})
		);
		expect(() => createFakeApi(storage, today, clock)).toThrow(UnreadableBoard);
	});
});

// The board-wide limits are far too large to fill in a test, so the fake
// checks them through these functions of counts, tested at each edge.
describe('the limits, as counts', () => {
	it('takes tickets up to ticketsMax, and refuses one more', () => {
		expect(ticketLimitReached(ticketsMax - 1)).toBe(false);
		expect(ticketLimitReached(ticketsMax)).toBe(true);
	});

	it('takes comments up to commentsMax on the board and ticketCommentsMax on one ticket', () => {
		expect(commentLimitReached(commentsMax - 1, ticketCommentsMax - 1)).toBe(false);
		expect(commentLimitReached(commentsMax, 0)).toBe(true);
		expect(commentLimitReached(0, ticketCommentsMax)).toBe(true);
	});

	it('reads a saved board only within the limits', () => {
		expect(boardCountsFit(ticketsMax, commentsMax)).toBe(true);
		expect(boardCountsFit(ticketsMax + 1, 0)).toBe(false);
		expect(boardCountsFit(0, commentsMax + 1)).toBe(false);
	});
});

describe('getLevel', () => {
	// TL-1 at the top with TL-2 under it; under TL-2, `count` tickets in To do
	// (TL-10 on) and one in Done with a sub-ticket of its own.
	function nested(count: number): Api {
		const under = Array.from({ length: count }, (_unused, index) =>
			ticket(`TL-${index + 10}`, 'TL-2')
		);
		const tickets = [
			ticket('TL-1', null, 'in_progress'),
			ticket('TL-2', 'TL-1', 'todo'),
			...under,
			ticket('TL-3', 'TL-2', 'done'),
			ticket('TL-4', 'TL-3', 'backlog'),
			ticket('TL-5', 'TL-3', 'done')
		];
		return savedApi(tickets, count + 10);
	}

	it('gives the top level: no trail, no parent, no comment count', async () => {
		const level = await nested(0).getLevel(null);
		expect(isLevel(level)).toBe(true);
		expect(level.trail).toEqual([]);
		expect(level.parent).toBeNull();
		expect(level.parentCommentCount).toBeNull();
		expect(level.parentProgress).toBeNull();
		expect(level.columns.in_progress.cards.map((card) => card.id)).toEqual(['TL-1']);
		expect(level.columns.in_progress.count).toBe(1);
		expect(level.columns.todo).toEqual({ count: 0, cards: [], next: null });
	});

	it("gives a ticket's level: the trail down to it, the ticket, and its sub-tickets as cards", async () => {
		const level = await nested(2).getLevel('TL-2');
		expect(isLevel(level)).toBe(true);
		expect(level.trail).toEqual([
			{ id: 'TL-1', name: 'Name of TL-1' },
			{ id: 'TL-2', name: 'Name of TL-2' }
		]);
		expect(level.parent).toEqual(ticket('TL-2', 'TL-1', 'todo'));
		expect(level.columns.todo.cards.map((card) => card.id)).toEqual(['TL-10', 'TL-11']);
		const done = level.columns.done.cards[0]!;
		expect(done.id).toBe('TL-3');
		expect(done.progress).toEqual({ backlog: 1, todo: 0, in_progress: 0, done: 1 });
		expect('description' in done).toBe(false);
	});

	it('counts every ticket below a card, at any depth, each in its own stage', async () => {
		const top = await nested(2).getLevel(null);
		// TL-2 (to do) with TL-10 and TL-11 (to do), TL-3 (done), and TL-3's
		// TL-4 (backlog) and TL-5 (done).
		expect(top.columns.in_progress.cards[0]?.progress).toEqual({
			backlog: 1,
			todo: 3,
			in_progress: 0,
			done: 2
		});
	});

	it("gives a ticket's level the progress of every ticket below the ticket", async () => {
		const level = await nested(2).getLevel('TL-2');
		expect(level.parentProgress).toEqual({ backlog: 1, todo: 2, in_progress: 0, done: 2 });
	});

	it('gives each card a rank that sorts in column order', async () => {
		const cards = (await nested(3).getLevel('TL-2')).columns.todo.cards;
		const ranks = cards.map((card) => card.rank);
		expect(ranks.toSorted()).toEqual(ranks);
		expect(new Set(ranks).size).toBe(3);
	});

	it(`gives the first ${levelPageCards} cards of a column and a cursor when it holds more`, async () => {
		const column = (await nested(levelPageCards + 1).getLevel('TL-2')).columns.todo;
		expect(column.count).toBe(levelPageCards + 1);
		expect(column.cards).toHaveLength(levelPageCards);
		expect(column.cards.at(-1)?.id).toBe(`TL-${levelPageCards + 9}`);
		expect(column.next).not.toBeNull();
	});

	it(`gives no cursor for a column of exactly ${levelPageCards}`, async () => {
		const column = (await nested(levelPageCards).getLevel('TL-2')).columns.todo;
		expect(column.cards).toHaveLength(levelPageCards);
		expect(column.next).toBeNull();
	});

	it("counts a card's comments and the parent's with every ticket below each", async () => {
		const { api } = freshApi();
		const parent = await api.createTicket('Parent', null, null);
		const child = await api.createTicket('Child', null, parent.id);
		const grandchild = await api.createTicket('Grandchild', null, child.id);
		const other = await api.createTicket('Other', null, null);
		await api.addComment(other.id, 'Outside the family');
		await api.addComment(parent.id, 'On the parent');
		await api.addComment(child.id, 'On the child');
		await api.addComment(grandchild.id, 'On the grandchild');
		const level = await api.getLevel(parent.id);
		expect(level.parentCommentCount).toBe(3);
		// The child's own comment and its grandchild's.
		expect(level.columns.backlog.cards[0]?.commentCount).toBe(2);
		const top = await api.getLevel(null);
		const parentCard = top.columns.backlog.cards.find((card) => card.id === parent.id);
		expect(parentCard?.commentCount).toBe(3);
	});

	it('refuses a malformed ID, then a ticket that is not there', async () => {
		const api = nested(0);
		await expectRefused(api.getLevel('TL-0'), 'invalid_id');
		await expectRefused(api.getLevel('TL-5555'), 'not_found');
	});
});

// Gives an `Api` with `count` tickets in To do under TL-1, from TL-10 on.
function wide(count: number): Api {
	const under = Array.from({ length: count }, (_unused, index) =>
		ticket(`TL-${index + 10}`, 'TL-1')
	);
	return savedApi([ticket('TL-1', null, 'done'), ...under], count + 10);
}

describe('listColumn', () => {
	it(`pages a column of 260 to its end, ${columnPageCards} cards at a time`, async () => {
		const api = wide(260);
		const first = (await api.getLevel('TL-1')).columns.todo;
		const ids = first.cards.map((card) => card.id);
		const sizes: number[] = [];
		let next = first.next;
		while (next !== null) {
			const page = await api.listColumn('TL-1', 'todo', next);
			expect(isColumnPage(page)).toBe(true);
			sizes.push(page.cards.length);
			ids.push(...page.cards.map((card) => card.id));
			next = page.next;
		}
		expect(sizes).toEqual([
			columnPageCards,
			columnPageCards,
			260 - levelPageCards - 2 * columnPageCards
		]);
		expect(ids).toEqual(Array.from({ length: 260 }, (_unused, index) => `TL-${index + 10}`));
		const ranks = (await api.listColumn('TL-1', 'todo', first.next!)).cards.map(
			(card) => card.rank
		);
		expect(ranks[0]! > first.cards.at(-1)!.rank).toBe(true);
	});

	it('pages a column of the top level', async () => {
		const tickets = Array.from({ length: levelPageCards + 1 }, (_unused, index) =>
			ticket(`TL-${index + 1}`, null)
		);
		const api = savedApi(tickets, levelPageCards + 2);
		const page = await api.listColumn(null, 'todo', String(levelPageCards));
		expect(page.cards.map((card) => card.id)).toEqual([`TL-${levelPageCards + 1}`]);
		expect(page.next).toBeNull();
	});

	it('takes 0, the smallest cursor, as the start of the column', async () => {
		const page = await wide(columnPageCards + 1).listColumn('TL-1', 'todo', '0');
		expect(page.cards).toHaveLength(columnPageCards);
		expect(page.cards[0]?.id).toBe('TL-10');
		expect(page.next).toBe(String(columnPageCards));
	});

	it.each(['', '-1', '1.5', '05', 'x', '50 '])(
		'refuses the cursor %j, not in the form the fake gives, as malformed',
		async (cursor) => {
			await expectMalformed(wide(60).listColumn('TL-1', 'todo', cursor));
		}
	);

	it('refuses a malformed cursor before a malformed ID', async () => {
		await expectMalformed(wide(0).listColumn('TL-0', 'todo', 'x'));
	});

	it('refuses a malformed ID, then a ticket that is not there', async () => {
		await expectRefused(wide(0).listColumn('TL-0', 'todo', '0'), 'invalid_id');
		await expectRefused(wide(0).listColumn('TL-5555', 'todo', '0'), 'not_found');
	});
});

describe('listColumnFirst', () => {
	// The IDs of the first `count` tickets `wide` makes.
	function firstIds(count: number): string[] {
		return Array.from({ length: count }, (_unused, index) => `TL-${index + 10}`);
	}

	it.each([1, 30, levelPageCards, columnPageCards, 150, 259])(
		'gives the first %i cards of a column of 260, with the cursor past them',
		async (count) => {
			const api = wide(260);
			const page = await api.listColumnFirst('TL-1', 'todo', count);
			expect(isColumnPage(page)).toBe(true);
			expect(page.cards.map((card) => card.id)).toEqual(firstIds(count));
			const after = await api.listColumn('TL-1', 'todo', page.next!);
			expect(after.cards[0]?.id).toBe(`TL-${count + 10}`);
		}
	);

	it.each([260, 261, columnFirstCardsMax])(
		'gives all of a column of 260 for %i, with no cursor',
		async (count) => {
			const page = await wide(260).listColumnFirst('TL-1', 'todo', count);
			expect(page.cards.map((card) => card.id)).toEqual(firstIds(260));
			expect(page.next).toBeNull();
		}
	);

	it('gives the same cards as the level and its pages read one by one', async () => {
		const api = wide(260);
		const first = (await api.getLevel('TL-1')).columns.todo;
		const page = await api.listColumn('TL-1', 'todo', first.next!);
		const read = await api.listColumnFirst('TL-1', 'todo', levelPageCards + columnPageCards);
		expect(read).toEqual({ cards: [...first.cards, ...page.cards], next: page.next });
	});

	it('reads a column of the top level, and an empty column', async () => {
		const api = savedApi([ticket('TL-1', null), ticket('TL-2', null)], 3);
		const page = await api.listColumnFirst(null, 'todo', 5);
		expect(page.cards.map((card) => card.id)).toEqual(['TL-1', 'TL-2']);
		expect(await api.listColumnFirst(null, 'done', 5)).toEqual({ cards: [], next: null });
	});

	it.each([0, -1, 1.5, columnFirstCardsMax + 1, Number.NaN, Infinity])(
		'refuses the count %d as malformed',
		async (count) => {
			await expectMalformed(wide(60).listColumnFirst('TL-1', 'todo', count));
		}
	);

	it('refuses a malformed count before a malformed ID', async () => {
		await expectMalformed(wide(0).listColumnFirst('TL-0', 'todo', 0));
	});

	it('refuses a malformed ID, then a ticket that is not there', async () => {
		await expectRefused(wide(0).listColumnFirst('TL-0', 'todo', 1), 'invalid_id');
		await expectRefused(wide(0).listColumnFirst('TL-5555', 'todo', 1), 'not_found');
	});
});

describe('listComments', () => {
	// TL-1 with its sub-ticket TL-2, and TL-3 beside them; `count` comments
	// taking turns on TL-1 and TL-2, C-1 first, and one on TL-3.
	function commented(count: number): Api {
		const storage = new MemoryStorage();
		const tickets = [ticket('TL-1', null), ticket('TL-2', 'TL-1'), ticket('TL-3', null)];
		const comments = Array.from({ length: count }, (_unused, index) => ({
			id: `C-${index + 1}`,
			ticketId: index % 2 === 0 ? 'TL-1' : 'TL-2',
			text: `Note ${index + 1}`,
			at: '2026-11-03T09:00:00.000Z'
		}));
		comments.push({
			id: `C-${count + 1}`,
			ticketId: 'TL-3',
			text: 'Elsewhere',
			at: '2026-11-03T09:00:00.000Z'
		});
		const board = { tickets, generatedNumberNext: 4, comments, commentNumberNext: count + 2 };
		storage.items.set(storageKey, JSON.stringify(board));
		return createFakeApi(storage, today, clock);
	}

	it(`pages 120 comments over a ticket and its sub-ticket, newest first, ${commentPageComments} at a time`, async () => {
		const api = commented(120);
		const ids: string[] = [];
		const sizes: number[] = [];
		let before: string | null = null;
		do {
			const page = await api.listComments('TL-1', before);
			expect(isCommentPage(page)).toBe(true);
			sizes.push(page.comments.length);
			ids.push(...page.comments.map((comment) => comment.id));
			before = page.next;
		} while (before !== null);
		expect(sizes).toEqual([
			commentPageComments,
			commentPageComments,
			120 - 2 * commentPageComments
		]);
		expect(ids).toEqual(Array.from({ length: 120 }, (_unused, index) => `C-${120 - index}`));
	});

	it('names the ticket each comment is on', async () => {
		const page = await commented(2).listComments('TL-1', null);
		expect(
			page.comments.map((comment) => [comment.id, comment.ticketId, comment.ticketName])
		).toEqual([
			['C-2', 'TL-2', 'Name of TL-2'],
			['C-1', 'TL-1', 'Name of TL-1']
		]);
	});

	it("gives a sub-ticket's own comments, not its parent's", async () => {
		const page = await commented(4).listComments('TL-2', null);
		expect(page.comments.map((comment) => comment.id)).toEqual(['C-4', 'C-2']);
		expect(page.next).toBeNull();
	});

	it(`gives no cursor after exactly ${commentPageComments}`, async () => {
		const page = await commented(commentPageComments).listComments('TL-1', null);
		expect(page.comments).toHaveLength(commentPageComments);
		expect(page.next).toBeNull();
	});

	it('gives an empty page for a ticket with no comments', async () => {
		const { api } = freshApi();
		const quiet = await api.createTicket('Quiet', null, null);
		expect(await api.listComments(quiet.id, null)).toEqual({ comments: [], next: null });
	});

	it.each(['', 'C-0', 'C-01', 'TL-5', 'C-1 '])(
		'refuses the cursor %j, which is not a comment ID, as malformed',
		async (before) => {
			await expectMalformed(commented(2).listComments('TL-1', before));
		}
	);

	it('refuses a malformed cursor before a malformed ID', async () => {
		await expectMalformed(commented(0).listComments('TL-0', 'C-0'));
	});

	it('pages on from a comment that was removed', async () => {
		const api = commented(4);
		await api.removeComment('C-3');
		const page = await api.listComments('TL-1', 'C-3');
		expect(page.comments.map((comment) => comment.id)).toEqual(['C-2', 'C-1']);
	});

	it('refuses a malformed ID, then a ticket that is not there', async () => {
		await expectRefused(commented(0).listComments('TL-0', null), 'invalid_id');
		await expectRefused(commented(0).listComments('TL-5555', null), 'not_found');
	});
});

describe("the fake's watch", () => {
	it('calls nothing, even after a change, and stops quietly', async () => {
		const api = createFakeApi(new MemoryStorage(), today, clock);
		let calls = 0;
		const stop = api.watch(
			() => calls++,
			() => calls++,
			() => calls++
		);
		await api.createTicket('Watched', null, null);
		expect(calls).toBe(0);
		expect(() => stop()).not.toThrow();
	});
});

describe('setColour', () => {
	it('sets, changes and clears a colour, and the level shows it', async () => {
		const { api } = freshApi();
		const ticket = await api.createTicket('Painted', null, null);
		expect((await api.setColour(ticket.id, 'blue')).colour).toBe('blue');
		expect((await api.setColour(ticket.id, 'red')).colour).toBe('red');
		const level = await api.getLevel(null);
		const card = level.columns.backlog.cards.find((each) => each.id === ticket.id);
		expect(card?.colour).toBe('red');
		expect((await api.setColour(ticket.id, null)).colour).toBeNull();
	});

	it('keeps the colour after a reload', async () => {
		const { api, storage } = freshApi();
		const ticket = await api.createTicket('Painted', null, null);
		await api.setColour(ticket.id, 'green');
		const again = createFakeApi(storage, today, clock);
		const level = await again.getLevel(null);
		const card = level.columns.backlog.cards.find((each) => each.id === ticket.id);
		expect(card?.colour).toBe('green');
	});

	it('refuses in the error order: the ID, then the colour, and keeps the old colour', async () => {
		const { api } = freshApi();
		await api.setColour('TL-1', 'blue');
		const bad: unknown = 'pink';
		// @ts-expect-error A typed page cannot send this; the test sends it on purpose.
		const pink: TicketColour = bad;
		await expect(api.setColour('TL-0', pink)).rejects.toEqual(new ApiError('invalid_id'));
		await expect(api.setColour('TL-999', pink)).rejects.toEqual(new ApiError('not_found'));
		await expect(api.setColour('TL-1', pink)).rejects.toEqual(new ApiError('bad_colour'));
		const level = await api.getLevel(null);
		const card = Object.values(level.columns)
			.flatMap((column) => column.cards)
			.find((each) => each.id === 'TL-1');
		expect(card?.colour).toBe('blue');
	});

	it('refuses a colour that is not text or null as a malformed request', async () => {
		const { api } = freshApi();
		const bad: unknown = 3;
		// @ts-expect-error A typed page cannot send this; the test sends it on purpose.
		const three: TicketColour = bad;
		await expect(api.setColour('TL-1', three)).rejects.toBeInstanceOf(MalformedRequest);
	});
});
