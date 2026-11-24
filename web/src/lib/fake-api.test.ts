import { describe, expect, it } from 'vitest';
import type { Api } from './api';
import type { BoardStorage } from './fake-api';
import { UnreadableBoard, createFakeApi, storageKey } from './fake-api';
import { seedComments, seedTickets } from './seed';
import { childrenOf } from './tickets';
import type { ApiErrorCode, Column, Schedule, Ticket } from './types';
import {
	ApiError,
	commentCharsMax,
	commentsMax,
	depthMax,
	descriptionCharsMax,
	generatedNumberMax,
	subTicketsMax,
	textCharsMax,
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
	return { id, name: `Name of ${id}`, column, schedule: null, parent, description: '' };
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

async function findTicket(api: Api, id: string): Promise<Ticket | undefined> {
	return (await api.listTickets()).find((candidate) => candidate.id === id);
}

describe('loading', () => {
	it('seeds and saves the board on the first visit', async () => {
		const { api, storage } = freshApi();
		expect(await api.listTickets()).toEqual(seedTickets(today));
		const comments = await api.listComments();
		expect(comments).toEqual(seedComments(today));
		const times = comments.map((comment) => comment.at);
		expect(times).toEqual(times.toSorted());
		expect(storage.items.has(storageKey)).toBe(true);
	});

	it('reads the saved board on the next visit', async () => {
		const { api, storage } = freshApi();
		await api.renameTicket('TL-6', 'Renamed');
		const again = createFakeApi(storage, '2027-01-01', clock);
		expect((await findTicket(again, 'TL-6'))?.name).toBe('Renamed');
	});

	it('reads a saved board whose next number is one above its highest, nested depthMax deep', async () => {
		const api = savedApi(chain(depthMax), depthMax + 1);
		expect(await api.listTickets()).toHaveLength(depthMax);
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
		[
			'more sub-tickets than subTicketsMax under a sub-ticket',
			saved([
				good,
				ticket('TL-901', 'TL-900'),
				...Array.from({ length: subTicketsMax + 1 }, (_unused, index) =>
					ticket(`TL-${index + 1}`, 'TL-901')
				)
			])
		],
		[
			'more sub-tickets than subTicketsMax under a top-level ticket',
			saved([
				good,
				...Array.from({ length: subTicketsMax + 1 }, (_unused, index) =>
					ticket(`TL-${index + 1}`, 'TL-900')
				)
			])
		],
		[
			'more tickets than ticketsMax',
			saved(
				Array.from({ length: ticketsMax + 1 }, (_unused, index) => ticket(`TL-${index + 1}`, null)),
				ticketsMax + 2
			)
		],
		['a ticket missing its fields', saved([{}])],
		[
			'a ticket with no parent field',
			saved([{ id: 'TL-900', name: 'x', column: 'todo', schedule: null, description: '' }])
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
		expect(await api.listTickets()).toEqual(seedTickets(today));
		storage.failSaves = false;
		// The failed create took no number.
		expect((await api.createTicket('Kept', null, null)).id).toBe(generatedNext);
	});

	it('hands out copies, so changing one does not change the board', async () => {
		const { api } = freshApi();
		const tickets = await api.listTickets();
		tickets[0]!.name = 'Changed outside';
		const changed = await api.renameTicket('TL-1', 'Inside');
		changed.name = 'Changed outside too';
		expect((await api.listTickets())[0]!.name).toBe('Inside');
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

	// The contract suite covers this order but for the sub-ticket limit, which
	// only the fake has; this case keeps where that limit falls.
	it('refuses each rule in the order the Api gives', async () => {
		const { api } = freshApi();
		const long = 'é'.repeat(textCharsMax + 1);
		await expectRefused(api.createTicket('', backwards, 'TL-0'), 'invalid_id');
		await expectRefused(api.createTicket('', backwards, 'TL-5555'), 'not_found');
		await expectRefused(api.createTicket('', backwards, 'TL-24'), 'blank');
		await expectRefused(api.createTicket(long, backwards, 'TL-118'), 'too_long');
		await expectRefused(api.createTicket('x', backwards, 'TL-118'), 'bad_schedule');
		await expectRefused(api.createTicket('x', null, 'TL-24'), 'sub_ticket_limit');
		await expectRefused(api.createTicket('x', null, 'TL-118'), 'depth_limit');
	});

	it('refuses the ticket after ticketsMax, at any level', async () => {
		const { api } = freshApi();
		const seeded = (await api.listTickets()).length;
		for (let count = seeded; count < ticketsMax; count += 1) {
			await api.createTicket('Filler', null, null);
		}
		expect(await api.listTickets()).toHaveLength(ticketsMax);
		await expectRefused(api.createTicket('One too many', null, null), 'ticket_limit');
		await expectRefused(api.createTicket('One too many', null, 'TL-17'), 'ticket_limit');
		// ticket_limit comes before sub_ticket_limit and depth_limit.
		await expectRefused(api.createTicket('Full', null, 'TL-24'), 'ticket_limit');
		await expectRefused(api.createTicket('Deep', null, 'TL-118'), 'ticket_limit');
		await api.removeTicket('TL-17');
		expect((await api.createTicket('Fits again', null, null)).parent).toBeNull();
	});

	it('refuses a sub-ticket past subTicketsMax under one ticket, but not under its sub-tickets', async () => {
		const { api } = freshApi();
		expect(childrenOf(await api.listTickets(), 'TL-24')).toHaveLength(subTicketsMax);
		await expectRefused(api.createTicket('One too many', null, 'TL-24'), 'sub_ticket_limit');
		expect((await api.createTicket('Under a part', null, 'TL-26')).parent).toBe('TL-26');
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
		expect((await again.listComments()).at(-1)).toEqual(added);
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
			description: ''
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

	// A saved board with one ticket and `count` comments on it.
	function boardWithComments(count: number, commentNumberNext = count + 1) {
		const storage = new MemoryStorage();
		const owner = {
			id: 'TL-7',
			name: 'Owner',
			column: 'done',
			schedule: null,
			parent: null,
			description: ''
		};
		const comments = Array.from({ length: count }, (_unused, index) => ({
			id: `C-${index + 1}`,
			ticketId: 'TL-7',
			text: 'Fine',
			at: '2026-11-03T09:00:00.000Z'
		}));
		storage.items.set(
			storageKey,
			JSON.stringify({ tickets: [owner], generatedNumberNext: 8, comments, commentNumberNext })
		);
		return storage;
	}

	it(`takes the ${commentsMax}th comment and refuses one more, after the other checks`, async () => {
		const api = createFakeApi(boardWithComments(commentsMax - 1), today, clock);
		expect((await api.addComment('TL-7', 'Last')).id).toBe(`C-${commentsMax}`);
		await expectRefused(api.addComment('TL-7', ' '), 'blank');
		await expectRefused(api.addComment('TL-7', 'One more'), 'comment_limit');
	});

	it('refuses a comment once the numbers have run out', async () => {
		const api = createFakeApi(boardWithComments(0, generatedNumberMax + 1), today, clock);
		await expectRefused(api.addComment('TL-7', 'Too late'), 'comment_limit');
	});

	it(`refuses a saved board with more than ${commentsMax} comments`, () => {
		expect(() => createFakeApi(boardWithComments(commentsMax + 1), today, clock)).toThrow(
			UnreadableBoard
		);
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
			description: ''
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
			description: ''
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

describe("the fake's watch", () => {
	it('calls nothing, even after a change, and stops quietly', async () => {
		const api = createFakeApi(new MemoryStorage(), today, clock);
		let calls = 0;
		const stop = api.watch(() => calls++);
		await api.createTicket('Watched', null, null);
		expect(calls).toBe(0);
		expect(() => stop()).not.toThrow();
	});
});
