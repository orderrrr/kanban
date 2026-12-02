import { afterEach, describe, expect, it, vi } from 'vitest';
import type { EventStream, HttpFetch } from './http-api';
import { noEvents } from './contract-targets';
import { createHttpApi, streamClosed, streamConnecting } from './http-api';
import type { Ticket, TicketComment } from './types';
import {
	ApiError,
	columnPageCards,
	commentPageComments,
	decisionPageDecisions,
	levelPageCards
} from './types';

// The build the page runs in these tests.
const builtVersion = '100';

interface SentRequest {
	path: string;
	options: RequestInit;
}

// Gives a `fetch` that records each request and gives the same answer every
// time, or rejects with `failure`.
function stubFetch(answer: () => Response, failure: Error | null = null) {
	const sent: SentRequest[] = [];
	const fetch: HttpFetch = async (path, options) => {
		sent.push({ path, options });
		if (failure !== null) throw failure;
		return answer();
	};
	return { api: createHttpApi(fetch, noEvents, builtVersion), sent };
}

// A stand-in for the browser's `EventSource`: the test sends its events.
class StubStream implements EventStream {
	path = '';
	closed = false;
	readyState = streamConnecting;
	listeners = new Map<string, (() => void)[]>();

	addEventListener(type: string, listener: () => void): void {
		this.listeners.set(type, [...(this.listeners.get(type) ?? []), listener]);
	}

	close(): void {
		this.closed = true;
		this.readyState = streamClosed;
	}

	send(type: string): void {
		for (const listener of this.listeners.get(type) ?? []) listener();
	}
}

// Does what the browser does when it gives a stream up for good.
function giveUp(stream: StubStream | undefined): void {
	if (stream === undefined) throw new Error('no stream');
	stream.readyState = streamClosed;
	stream.send('error');
}

function json(status: number, body: unknown): () => Response {
	return () =>
		new Response(JSON.stringify(body), {
			status,
			headers: { 'Content-Type': 'application/json' }
		});
}

function empty(status: number): () => Response {
	return () => new Response(null, { status });
}

const login: Ticket = {
	id: 'TL-1',
	name: 'Login',
	column: 'backlog',
	schedule: null,
	parent: null,
	description: '',
	colour: null
};

async function rejection(request: Promise<unknown>): Promise<unknown> {
	return request.then(
		() => null,
		(reason: unknown) => reason
	);
}

// Expects a fault, not a refusal, whose message contains `text`.
async function expectFault(request: Promise<unknown>, text: string): Promise<void> {
	const error = await rejection(request);
	expect(error).toBeInstanceOf(Error);
	expect(error).not.toBeInstanceOf(ApiError);
	if (error instanceof Error) expect(error.message).toContain(text);
}

// The top level of an empty board, as the server answers.
const emptyColumn = { count: 0, cards: [], next: null };
const top = {
	trail: [],
	parent: null,
	parentCommentCount: null,
	parentProgress: null,
	decisions: { open: 0, decided: 0 },
	columns: { backlog: emptyColumn, todo: emptyColumn, in_progress: emptyColumn, done: emptyColumn }
};

describe('reading an answer', () => {
	it('gives the body of a 2xx answer', async () => {
		const { api, sent } = stubFetch(json(200, top));
		expect(await api.getLevel(null)).toEqual(top);
		expect(sent).toEqual([{ path: '/api/levels/top', options: { method: 'GET' } }]);
	});

	it('turns a refusal with a known code into an ApiError', async () => {
		const cases = [
			{ status: 404, code: 'not_found' },
			{ status: 409, code: 'has_sub_tickets' },
			{ status: 422, code: 'blank' },
			{ status: 422, code: 'invalid_id' }
		];
		for (const { status, code } of cases) {
			const { api } = stubFetch(json(status, { code }));
			const error = await rejection(api.getLevel(null));
			expect(error).toBeInstanceOf(ApiError);
			if (error instanceof ApiError) expect(error.code).toBe(code);
		}
	});

	it('fails a refusal with an unknown code or no code as a fault, not an ApiError', async () => {
		const answers = [
			json(422, { code: 'later' }),
			json(422, { code: 7 }),
			json(404, {}),
			empty(404),
			() => new Response('not json', { status: 409 })
		];
		for (const answer of answers) {
			const { api } = stubFetch(answer);
			await expectFault(api.getLevel(null), 'GET /api/levels/top: 4');
		}
	});

	it('fails every other status as a fault naming the request and the status', async () => {
		for (const status of [400, 403, 413, 500, 503]) {
			const { api } = stubFetch(empty(status));
			await expectFault(api.getLevel(null), `GET /api/levels/top: ${status}`);
		}
	});

	it('fails a 2xx answer that is not JSON, or not the shape asked for, as a fault', async () => {
		const shape = 'GET /api/levels/top: the answer is not the shape';
		const cases = [
			{
				answer: () => new Response('{"trail":', { status: 200 }),
				text: 'GET /api/levels/top: 200'
			},
			{ answer: json(200, []), text: shape },
			{ answer: json(200, { ...top, trail: [{ id: 'TL-1' }] }), text: shape },
			{ answer: json(200, { ...top, columns: {} }), text: shape },
			{ answer: json(200, null), text: shape }
		];
		for (const { answer, text } of cases) {
			const { api } = stubFetch(answer);
			await expectFault(api.getLevel(null), text);
		}
	});

	it('passes on a rejected fetch, such as a lost connection', async () => {
		const lost = new TypeError('Failed to fetch');
		const { api } = stubFetch(empty(200), lost);
		expect(await rejection(api.getLevel(null))).toBe(lost);
	});
});

// Gives the options of a request with a JSON body.
function jsonOptions(method: string, body: unknown): RequestInit {
	return { method, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) };
}

describe('the ticket requests', () => {
	const form: Ticket = { ...login, id: 'TL-2', name: 'Form', parent: 'TL-1' };
	const week = { start: '2026-11-23', due: '2026-11-30' };

	it('creates a ticket with its name, schedule and parent', async () => {
		const { api, sent } = stubFetch(json(201, form));
		expect(await api.createTicket('Form', week, 'TL-1')).toEqual(form);
		const body = { name: 'Form', schedule: week, parent: 'TL-1' };
		expect(sent).toEqual([{ path: '/api/tickets', options: jsonOptions('POST', body) }]);
	});

	it('sends only the two dates of a schedule', async () => {
		const { api, sent } = stubFetch(json(201, form));
		const schedule = { ...week, note: 'extra' };
		await api.createTicket('Form', schedule, null);
		const body = { name: 'Form', schedule: week, parent: null };
		expect(sent[0]?.options).toEqual(jsonOptions('POST', body));
	});

	it('sets and clears a colour with one PUT each', async () => {
		const blue: Ticket = { ...form, colour: 'blue' };
		const { api, sent } = stubFetch(json(200, blue));
		expect(await api.setColour('TL-2', 'blue')).toEqual(blue);
		await api.setColour('TL-2', null);
		expect(sent).toEqual([
			{ path: '/api/tickets/TL-2/colour', options: jsonOptions('PUT', { colour: 'blue' }) },
			{ path: '/api/tickets/TL-2/colour', options: jsonOptions('PUT', { colour: null }) }
		]);
	});

	it('takes bad_colour, answered 422, as a refusal', async () => {
		const { api } = stubFetch(json(422, { code: 'bad_colour' }));
		expect(await rejection(api.setColour('TL-2', 'blue'))).toEqual(new ApiError('bad_colour'));
	});

	it('renames, reschedules, describes and moves a ticket with one PUT each', async () => {
		const { api, sent } = stubFetch(json(200, form));
		expect(await api.renameTicket('TL-2', 'Form')).toEqual(form);
		expect(await api.setSchedule('TL-2', null)).toEqual(form);
		expect(await api.setDescription('TL-2', 'Line\nnext')).toEqual(form);
		expect(await api.moveTicket('TL-2', 'done', 3)).toEqual(form);
		expect(sent).toEqual([
			{ path: '/api/tickets/TL-2/name', options: jsonOptions('PUT', { name: 'Form' }) },
			{ path: '/api/tickets/TL-2/schedule', options: jsonOptions('PUT', { schedule: null }) },
			{
				path: '/api/tickets/TL-2/description',
				options: jsonOptions('PUT', { description: 'Line\nnext' })
			},
			{
				path: '/api/tickets/TL-2/place',
				options: jsonOptions('PUT', { column: 'done', index: 3 })
			}
		]);
	});

	it('reschedules a ticket with only the two dates', async () => {
		const { api, sent } = stubFetch(json(200, form));
		const schedule = { ...week, note: 'extra' };
		await api.setSchedule('TL-2', schedule);
		expect(sent[0]?.options).toEqual(jsonOptions('PUT', { schedule: week }));
	});

	it('removes a ticket with a DELETE answered 204', async () => {
		const { api, sent } = stubFetch(empty(204));
		expect(await api.removeTicket('TL-2')).toBeUndefined();
		expect(sent).toEqual([{ path: '/api/tickets/TL-2', options: { method: 'DELETE' } }]);
	});

	it('puts an ID in the path as one part, however malformed', async () => {
		const { api, sent } = stubFetch(json(422, { code: 'invalid_id' }));
		await rejection(api.renameTicket('TL-1/x?y', 'Form'));
		expect(sent[0]?.path).toBe('/api/tickets/TL-1%2Fx%3Fy/name');
	});

	it('rejects, rather than throws, for an ID that cannot be encoded as it is', async () => {
		const { api, sent } = stubFetch(json(422, { code: 'invalid_id' }));
		const renamed = api.renameTicket('\uD800', 'Form');
		expect(await rejection(renamed)).toBeInstanceOf(ApiError);
		expect(sent[0]?.path).toBe('/api/tickets/%EF%BF%BD/name');
	});

	it('fails a change answered with something other than a ticket as a fault', async () => {
		const { api } = stubFetch(json(200, { id: 'TL-2' }));
		await expectFault(api.renameTicket('TL-2', 'Form'), 'PUT /api/tickets/TL-2/name: the answer');
	});
});

describe('the level request', () => {
	it('reads the top level', async () => {
		const { api, sent } = stubFetch(json(200, top));
		expect(await api.getLevel(null)).toEqual(top);
		expect(sent).toEqual([{ path: '/api/levels/top', options: { method: 'GET' } }]);
	});

	it('sends any other malformed ID for the server to refuse', async () => {
		const { api, sent } = stubFetch(json(422, { code: 'invalid_id' }));
		await rejection(api.getLevel('TL-0'));
		expect(sent[0]?.path).toBe('/api/levels/TL-0');
	});

	it("reads a ticket's level", async () => {
		const { api, sent } = stubFetch(json(404, { code: 'not_found' }));
		await rejection(api.getLevel('TL-7'));
		expect(sent).toEqual([{ path: '/api/levels/TL-7', options: { method: 'GET' } }]);
	});

	it('refuses the ID top, which the server reads as the top level, without sending it', async () => {
		const { api, sent } = stubFetch(json(200, top));
		const error = await rejection(api.getLevel('top'));
		expect(error).toBeInstanceOf(ApiError);
		if (error instanceof ApiError) expect(error.code).toBe('invalid_id');
		expect(sent).toEqual([]);
	});

	it('fails an answer that is not a level as a fault', async () => {
		const { api } = stubFetch(json(200, { ...top, parentCommentCount: 3 }));
		await expectFault(api.getLevel(null), 'GET /api/levels/top: the answer is not the shape');
	});

	it('fails a level of another ticket than the one asked for as a fault', async () => {
		const ticket = {
			id: 'TL-7',
			name: 'Asked for',
			column: 'todo',
			schedule: null,
			parent: null,
			description: '',
			colour: null
		};
		const level = {
			...top,
			trail: [{ id: 'TL-7', name: 'Asked for' }],
			parent: ticket,
			parentCommentCount: 0
		};
		const other = stubFetch(json(200, level));
		await expectFault(
			other.api.getLevel('TL-8'),
			'GET /api/levels/TL-8: the answer is not the shape'
		);
	});

	it('takes a column of exactly a first page, and fails one of more as a fault', async () => {
		const card = {
			id: 'TL-9',
			name: 'Card',
			column: 'backlog',
			schedule: null,
			parent: null,
			progress: { backlog: 0, todo: 0, in_progress: 0, done: 0 },
			commentCount: 0,
			openDecisions: 0,
			rank: 'V',
			colour: null
		};
		const full = Array.from({ length: levelPageCards }, () => card);
		const atLimit = {
			...top,
			columns: { ...top.columns, backlog: { count: full.length, cards: full, next: 'x' } }
		};
		expect(
			(await stubFetch(json(200, atLimit)).api.getLevel(null)).columns.backlog.cards
		).toHaveLength(levelPageCards);
		const cards = Array.from({ length: levelPageCards + 1 }, () => card);
		const long = {
			...top,
			columns: { ...top.columns, backlog: { count: cards.length, cards, next: 'x' } }
		};
		const tooMany = stubFetch(json(200, long));
		await expectFault(
			tooMany.api.getLevel(null),
			'GET /api/levels/top: the answer is not the shape'
		);
	});
});

// A card of TL-7's Done column, for the column requests.
const columnCard = {
	id: 'TL-8',
	name: 'Card',
	column: 'done',
	schedule: null,
	parent: 'TL-7',
	progress: { backlog: 0, todo: 0, in_progress: 0, done: 0 },
	commentCount: 0,
	openDecisions: 0,
	rank: 'V',
	colour: null
};

describe('the column request', () => {
	const last = { cards: [], next: null };

	it('reads the page after a cursor, encoded in the query', async () => {
		const { api, sent } = stubFetch(json(200, last));
		expect(await api.listColumn('TL-7', 'in_progress', '1.0.V a&b')).toEqual(last);
		const path = '/api/levels/TL-7/columns/in_progress?after=1.0.V%20a%26b';
		expect(sent).toEqual([{ path, options: { method: 'GET' } }]);
	});

	it('reads a column of the top level', async () => {
		const { api, sent } = stubFetch(json(200, last));
		await api.listColumn(null, 'done', '50');
		expect(sent[0]?.path).toBe('/api/levels/top/columns/done?after=50');
	});

	it('refuses the ID top, which the server reads as the top level, without sending it', async () => {
		const { api, sent } = stubFetch(json(200, last));
		const error = await rejection(api.listColumn('top', 'done', '50'));
		expect(error).toBeInstanceOf(ApiError);
		if (error instanceof ApiError) expect(error.code).toBe('invalid_id');
		expect(sent).toEqual([]);
	});

	it('fails a page with a card of another column or level as a fault', async () => {
		const card = columnCard;
		const { api } = stubFetch(json(200, { cards: [card], next: null }));
		expect((await api.listColumn('TL-7', 'done', '50')).cards).toEqual([card]);
		await expectFault(api.listColumn('TL-7', 'todo', '50'), 'the answer is not the shape');
		await expectFault(api.listColumn('TL-9', 'done', '50'), 'the answer is not the shape');
	});

	it('fails an answer that is not a page of cards as a fault', async () => {
		const { api } = stubFetch(json(200, { cards: [] }));
		await expectFault(api.listColumn(null, 'done', '50'), 'the answer is not the shape');
	});

	it(`takes a page of ${columnPageCards} cards, and fails one more as a fault`, async () => {
		const full = Array.from({ length: columnPageCards }, () => columnCard);
		const asked = stubFetch(json(200, { cards: full, next: 'x' }));
		expect((await asked.api.listColumn('TL-7', 'done', '50')).cards).toHaveLength(columnPageCards);
		const more = stubFetch(json(200, { cards: [...full, columnCard], next: 'x' }));
		await expectFault(more.api.listColumn('TL-7', 'done', '50'), 'the answer is not the shape');
	});
});

describe("the request for a column's first cards", () => {
	const last = { cards: [], next: null };
	const card = columnCard;

	it('asks for the count in the query', async () => {
		const { api, sent } = stubFetch(json(200, last));
		expect(await api.listColumnFirst('TL-7', 'in_progress', 1950)).toEqual(last);
		const path = '/api/levels/TL-7/columns/in_progress?first=1950';
		expect(sent).toEqual([{ path, options: { method: 'GET' } }]);
	});

	it('reads a column of the top level', async () => {
		const { api, sent } = stubFetch(json(200, last));
		await api.listColumnFirst(null, 'done', 1);
		expect(sent[0]?.path).toBe('/api/levels/top/columns/done?first=1');
	});

	it('refuses the ID top, which the server reads as the top level, without sending it', async () => {
		const { api, sent } = stubFetch(json(200, last));
		const error = await rejection(api.listColumnFirst('top', 'done', 5));
		expect(error).toBeInstanceOf(ApiError);
		if (error instanceof ApiError) expect(error.code).toBe('invalid_id');
		expect(sent).toEqual([]);
	});

	it('takes as many cards as asked, and fails one more as a fault', async () => {
		const asked = stubFetch(json(200, { cards: [card, card], next: 'x' }));
		expect((await asked.api.listColumnFirst('TL-7', 'done', 2)).cards).toHaveLength(2);
		const more = stubFetch(json(200, { cards: [card, card], next: 'x' }));
		await expectFault(
			more.api.listColumnFirst('TL-7', 'done', 1),
			'GET /api/levels/TL-7/columns/done?first=1: the answer is not the shape'
		);
	});

	it('fails a card of another column or level as a fault', async () => {
		const { api } = stubFetch(json(200, { cards: [card], next: null }));
		expect((await api.listColumnFirst('TL-7', 'done', 5)).cards).toEqual([card]);
		await expectFault(api.listColumnFirst('TL-7', 'todo', 5), 'the answer is not the shape');
		await expectFault(api.listColumnFirst('TL-9', 'done', 5), 'the answer is not the shape');
	});

	it('fails an answer that is not a page of cards as a fault', async () => {
		const { api } = stubFetch(json(200, { cards: [] }));
		await expectFault(api.listColumnFirst(null, 'done', 5), 'the answer is not the shape');
	});
});

describe('the comment page request', () => {
	const comment = {
		id: 'C-9',
		ticketId: 'TL-8',
		ticketName: 'Card',
		text: 'Fine',
		at: '2026-11-03T09:00:00.000Z'
	};

	it("reads a ticket's first page of comments", async () => {
		const { api, sent } = stubFetch(json(200, { comments: [comment], next: null }));
		expect(await api.listComments('TL-7', null)).toEqual({ comments: [comment], next: null });
		expect(sent).toEqual([{ path: '/api/tickets/TL-7/comments', options: { method: 'GET' } }]);
	});

	it('reads the page before a comment, its ID encoded in the query', async () => {
		const { api, sent } = stubFetch(json(200, { comments: [], next: null }));
		await api.listComments('TL-7', 'C-9 &');
		expect(sent[0]?.path).toBe('/api/tickets/TL-7/comments?before=C-9%20%26');
	});

	it('fails an answer that is not a page of comments as a fault', async () => {
		const { api } = stubFetch(
			json(200, { comments: [{ ...comment, ticketName: undefined }], next: null })
		);
		await expectFault(api.listComments('TL-7', null), 'the answer is not the shape');
	});

	it('takes a page of exactly a page of comments, and fails one of more as a fault', async () => {
		const full = Array.from({ length: commentPageComments }, (_unused, index) => ({
			...comment,
			id: `C-${100 - index}`
		}));
		const atLimit = stubFetch(json(200, { comments: full, next: full.at(-1)?.id }));
		expect((await atLimit.api.listComments('TL-7', null)).comments).toHaveLength(
			commentPageComments
		);
		const comments = Array.from({ length: commentPageComments + 1 }, (_unused, index) => ({
			...comment,
			id: `C-${100 - index}`
		}));
		const { api } = stubFetch(json(200, { comments, next: comments.at(-1)?.id }));
		await expectFault(api.listComments('TL-7', null), 'the answer is not the shape');
	});
});

describe('the comment requests', () => {
	const comment: TicketComment = {
		id: 'C-1',
		ticketId: 'TL-1',
		text: 'Looks good',
		at: '2026-11-24T09:00:00.000Z'
	};

	it('adds a comment to a ticket', async () => {
		const { api, sent } = stubFetch(json(201, comment));
		expect(await api.addComment('TL-1', 'Looks good')).toEqual(comment);
		const options = jsonOptions('POST', { text: 'Looks good' });
		expect(sent).toEqual([{ path: '/api/tickets/TL-1/comments', options }]);
	});

	it('removes a comment with a DELETE answered 204', async () => {
		const { api, sent } = stubFetch(empty(204));
		expect(await api.removeComment('C-1')).toBeUndefined();
		expect(sent).toEqual([{ path: '/api/comments/C-1', options: { method: 'DELETE' } }]);
	});

	it('puts a comment ID in the path as one part, however malformed', async () => {
		const { api, sent } = stubFetch(json(422, { code: 'invalid_id' }));
		await rejection(api.removeComment('C-1/x'));
		expect(sent[0]?.path).toBe('/api/comments/C-1%2Fx');
	});

	it('fails an answer that is not comments as a fault', async () => {
		const answers = [
			{ ...comment, id: 'TL-1' },
			{ ...comment, id: ['C-1'] },
			{ ...comment, ticketId: 'TL-0' },
			{ ...comment, ticketId: ['TL-1'] },
			null
		];
		for (const answer of answers) {
			const added = stubFetch(json(201, answer));
			await expectFault(
				added.api.addComment('TL-1', 'x'),
				'POST /api/tickets/TL-1/comments: the answer'
			);
		}
		const added = stubFetch(json(201, { ...comment, at: 'today' }));
		await expectFault(
			added.api.addComment('TL-1', 'x'),
			'POST /api/tickets/TL-1/comments: the answer'
		);
	});
});

describe('watching the board', () => {
	afterEach(() => {
		vi.useRealTimers();
	});

	// Watches with a server that serves the build `served`, and records each
	// call back and each request for the served version.
	function watched(served: () => Response = json(200, { version: builtVersion })) {
		const streams: StubStream[] = [];
		const asked: string[] = [];
		const options: RequestInit[] = [];
		const api = createHttpApi(
			async (path, sent) => {
				asked.push(path);
				options.push(sent);
				return served();
			},
			(path) => {
				const stream = new StubStream();
				stream.path = path;
				streams.push(stream);
				return stream;
			},
			builtVersion
		);
		const calls: unknown[][] = [];
		let newVersions = 0;
		const lives: boolean[] = [];
		const stop = api.watch(
			(...received: unknown[]) => calls.push(received),
			() => (newVersions += 1),
			(live) => lives.push(live)
		);
		return { streams, stop, calls, asked, options, lives, newVersions: () => newVersions };
	}

	it('asks for the served build each time the stream opens, never from a cache', async () => {
		const { streams, asked, options } = watched();
		streams[0]?.send('open');
		streams[0]?.send('open');
		await vi.waitFor(() => expect(asked).toEqual(['/_app/version.json', '/_app/version.json']));
		expect(options[0]?.cache).toBe('no-store');
	});

	it('says nothing once it has stopped watching, though the answer comes later', async () => {
		const { streams, stop, newVersions, asked } = watched(json(200, { version: '101' }));
		streams[0]?.send('open');
		stop();
		await vi.waitFor(() => expect(asked).toHaveLength(1));
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(newVersions()).toBe(0);
	});

	it('says when the served build is not the one the page runs', async () => {
		const { streams, newVersions } = watched(json(200, { version: '101' }));
		streams[0]?.send('open');
		await vi.waitFor(() => expect(newVersions()).toBe(1));
	});

	it('says nothing when the served build is the one the page runs', async () => {
		const { streams, asked, newVersions } = watched();
		streams[0]?.send('open');
		await vi.waitFor(() => expect(asked).toHaveLength(1));
		// Long enough for the answer to be read and compared.
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(newVersions()).toBe(0);
	});

	it('says nothing when the served build cannot be read, as the next opening asks again', async () => {
		for (const served of [empty(404), json(200, { other: 1 }), () => new Response('not json')]) {
			const { streams, asked, newVersions } = watched(served);
			streams[0]?.send('open');
			await vi.waitFor(() => expect(asked).toHaveLength(1));
			await new Promise((resolve) => setTimeout(resolve, 0));
			expect(newVersions()).toBe(0);
		}
	});

	it('opens the event stream at /api/events', () => {
		expect(watched().streams.map((stream) => stream.path)).toEqual(['/api/events']);
	});

	it('calls back, with nothing, on each changed event', () => {
		const { streams, calls } = watched();
		streams[0]?.send('changed');
		streams[0]?.send('changed');
		expect(calls).toEqual([[], []]);
	});

	it('calls back when the stream opens, the first time and on each reconnect', () => {
		const { streams, calls } = watched();
		streams[0]?.send('open');
		streams[0]?.send('open');
		expect(calls).toHaveLength(2);
	});

	it('ignores any other event', () => {
		const { streams, calls } = watched();
		streams[0]?.send('message');
		expect(calls).toHaveLength(0);
	});

	it('closes the stream when it stops watching', () => {
		const { streams, stop } = watched();
		stop();
		expect(streams[0]?.closed).toBe(true);
	});

	it('leaves a stream the browser is reconnecting to itself', () => {
		vi.useFakeTimers();
		const { streams } = watched();
		streams[0]?.send('error');
		vi.advanceTimersByTime(10_000);
		expect(streams).toHaveLength(1);
	});

	it('opens a new stream 3 s after the browser gives one up for good', () => {
		vi.useFakeTimers();
		const { streams, calls } = watched();
		giveUp(streams[0]);
		vi.advanceTimersByTime(2_999);
		expect(streams).toHaveLength(1);
		vi.advanceTimersByTime(1);
		expect(streams).toHaveLength(2);
		streams[1]?.send('changed');
		expect(calls).toHaveLength(1);
	});

	it('calls back every 10 s while the browser has given the stream up', () => {
		vi.useFakeTimers();
		const { streams, calls } = watched();
		giveUp(streams[0]);
		vi.advanceTimersByTime(9_999);
		expect(calls).toHaveLength(0);
		vi.advanceTimersByTime(1);
		expect(calls).toHaveLength(1);
		vi.advanceTimersByTime(10_000);
		expect(calls).toHaveLength(2);
	});

	it('keeps calling back every 10 s while each new stream is given up too', () => {
		vi.useFakeTimers();
		const { streams, calls } = watched();
		// The browser gives seven streams up in turn, and each is reopened 3 s
		// later: 21 s in all.
		for (let givenUp = 0; givenUp < 7; givenUp += 1) {
			giveUp(streams.at(-1));
			vi.advanceTimersByTime(3_000);
		}
		expect(calls).toHaveLength(2);
	});

	it('stops calling back on its own once a new stream opens', () => {
		vi.useFakeTimers();
		const { streams, calls } = watched();
		giveUp(streams[0]);
		vi.advanceTimersByTime(3_000);
		streams[1]!.send('open');
		vi.advanceTimersByTime(30_000);
		expect(calls).toHaveLength(1);
	});

	it('calls back every 10 s again when a stream that opened is given up later', () => {
		vi.useFakeTimers();
		const { streams, calls } = watched();
		giveUp(streams[0]);
		vi.advanceTimersByTime(3_000);
		streams[1]!.send('open');
		giveUp(streams[1]);
		vi.advanceTimersByTime(9_999);
		expect(calls).toHaveLength(1);
		vi.advanceTimersByTime(1);
		expect(calls).toHaveLength(2);
	});

	it('calls back no more once it has stopped watching', () => {
		vi.useFakeTimers();
		const { streams, stop, calls } = watched();
		giveUp(streams[0]);
		stop();
		vi.advanceTimersByTime(30_000);
		expect(calls).toHaveLength(0);
	});

	it('calls back only on events while the browser reconnects to a stream by itself', () => {
		vi.useFakeTimers();
		const { streams, calls } = watched();
		streams[0]?.send('error');
		streams[0]?.send('changed');
		vi.advanceTimersByTime(30_000);
		expect(calls).toHaveLength(1);
	});

	it('says the board is not live on each stream error, whether the browser reconnects or gives up', () => {
		const { streams, lives } = watched();
		streams[0]?.send('error');
		giveUp(streams[0]);
		expect(lives).toEqual([false, false]);
	});

	it('says the board is live each time a stream opens', () => {
		vi.useFakeTimers();
		const { streams, lives } = watched();
		streams[0]?.send('open');
		giveUp(streams[0]);
		vi.advanceTimersByTime(3_000);
		streams[1]?.send('open');
		expect(lives).toEqual([true, false, true]);
	});

	it('says the board is not live still while it polls, as a poll is not a stream', () => {
		vi.useFakeTimers();
		const { streams, calls, lives } = watched();
		giveUp(streams[0]);
		vi.advanceTimersByTime(30_000);
		expect(calls).toHaveLength(3);
		expect(lives).toEqual([false]);
	});

	it('neither calls back, nor asks for the served build, nor speaks of the stream once it has stopped watching', async () => {
		const { streams, stop, calls, asked, lives } = watched();
		stop();
		streams[0]?.send('open');
		streams[0]?.send('error');
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(calls).toEqual([]);
		expect(asked).toEqual([]);
		expect(lives).toEqual([]);
	});

	it('opens none once it has stopped, even when one was due', () => {
		vi.useFakeTimers();
		const { streams, stop } = watched();
		giveUp(streams[0]);
		stop();
		vi.advanceTimersByTime(10_000);
		expect(streams).toHaveLength(1);
	});
});

describe('the decision requests', () => {
	const options = [
		{ label: 'Keep it', cost: 'No setup', recommended: true },
		{ label: 'Move it', cost: 'An hour', recommended: false }
	];
	const open = {
		id: 'D-3',
		ticketId: 'TL-1',
		ticketName: 'Login',
		question: 'Where should it go?',
		options,
		askedBy: 'agent-a',
		askedAt: '2026-11-25T09:12:00.000Z',
		state: { open: true }
	};
	const decided = {
		...open,
		state: {
			open: false,
			answer: { option: 0 },
			decidedBy: { operator: true },
			decidedAt: '2026-11-25T09:30:00.000Z',
			note: ''
		}
	};

	it('asks a decision on a ticket, sending only the fields of each option', async () => {
		const { api, sent } = stubFetch(json(201, open));
		const extra = options.map((option) => ({ ...option, colour: 'green' }));
		expect(await api.askDecision('TL-1', 'Where should it go?', extra, 'agent-a')).toEqual(open);
		const body = { question: 'Where should it go?', options, askedBy: 'agent-a' };
		expect(sent).toEqual([
			{ path: '/api/tickets/TL-1/decisions', options: jsonOptions('POST', body) }
		]);
	});

	it("records an agent's own decision", async () => {
		const byAgent = {
			...decided,
			state: { ...decided.state, decidedBy: { agent: 'agent-a' }, note: 'Cheaper.' }
		};
		const { api, sent } = stubFetch(json(201, byAgent));
		const answer = { option: 0 };
		expect(
			await api.recordDecision(
				'TL-1',
				'Where should it go?',
				options,
				'agent-a',
				answer,
				'Cheaper.'
			)
		).toEqual(byAgent);
		const body = {
			question: 'Where should it go?',
			options,
			agent: 'agent-a',
			answer,
			note: 'Cheaper.'
		};
		expect(sent).toEqual([
			{ path: '/api/tickets/TL-1/decisions/recorded', options: jsonOptions('POST', body) }
		]);
	});

	it('asks a decision on the board, with no ticket', async () => {
		const onBoard = { ...open, ticketId: null, ticketName: null };
		const { api, sent } = stubFetch(json(201, onBoard));
		expect(await api.askDecision(null, 'Where should it go?', options, 'agent-a')).toEqual(onBoard);
		const body = { question: 'Where should it go?', options, askedBy: 'agent-a' };
		expect(sent).toEqual([{ path: '/api/decisions', options: jsonOptions('POST', body) }]);
	});

	it("records an agent's own decision on the board", async () => {
		const byAgent = {
			...decided,
			ticketId: null,
			ticketName: null,
			state: { ...decided.state, decidedBy: { agent: 'agent-a' } }
		};
		const { api, sent } = stubFetch(json(201, byAgent));
		const answer = { option: 0 };
		expect(
			await api.recordDecision(null, 'Where should it go?', options, 'agent-a', answer, '')
		).toEqual(byAgent);
		const body = { question: 'Where should it go?', options, agent: 'agent-a', answer, note: '' };
		expect(sent).toEqual([{ path: '/api/decisions/recorded', options: jsonOptions('POST', body) }]);
	});

	it('fails an answer to an ask that is not an open decision on that ticket as a fault', async () => {
		const elsewhere = stubFetch(json(201, { ...open, ticketId: 'TL-9' }));
		await expectFault(
			elsewhere.api.askDecision('TL-1', 'Where?', options, 'agent-a'),
			'the answer is not the shape'
		);
		const shut = stubFetch(json(201, decided));
		await expectFault(
			shut.api.askDecision('TL-1', 'Where?', options, 'agent-a'),
			'the answer is not the shape'
		);
	});

	it('fails an answer to a record that is not decided by that agent as a fault', async () => {
		const { api } = stubFetch(json(201, decided));
		await expectFault(
			api.recordDecision('TL-1', 'Where?', options, 'agent-a', { option: 0 }, ''),
			'the answer is not the shape'
		);
	});

	it("reads a tab of the board's decisions and of a ticket's, after a decision", async () => {
		const page = { decisions: [open], next: null, counts: { open: 1, decided: 0 } };
		const { api, sent } = stubFetch(json(200, page));
		expect(await api.listDecisions(null, 'open', null)).toEqual(page);
		await api.listDecisions('TL-1', 'open', 'D-2 &');
		expect(sent.map((request) => request.path)).toEqual([
			'/api/levels/top/decisions/open',
			'/api/levels/TL-1/decisions/open?after=D-2%20%26'
		]);
	});

	it('fails a page of the wrong tab, or of more than a page, as a fault', async () => {
		const wrongTab = { decisions: [decided], next: null, counts: { open: 0, decided: 1 } };
		await expectFault(
			stubFetch(json(200, wrongTab)).api.listDecisions(null, 'open', null),
			'the answer is not the shape'
		);
		const full = Array.from({ length: decisionPageDecisions }, (_unused, index) => ({
			...open,
			id: `D-${index + 1}`
		}));
		const atLimit = {
			decisions: full,
			next: full.at(-1)?.id,
			counts: { open: decisionPageDecisions + 10, decided: 0 }
		};
		expect(
			(await stubFetch(json(200, atLimit)).api.listDecisions(null, 'open', null)).decisions
		).toHaveLength(decisionPageDecisions);
		const past = `D-${decisionPageDecisions + 1}`;
		const more = [...full, { ...open, id: past }];
		const tooMany = {
			decisions: more,
			next: past,
			counts: { open: decisionPageDecisions + 10, decided: 0 }
		};
		await expectFault(
			stubFetch(json(200, tooMany)).api.listDecisions(null, 'open', null),
			'the answer is not the shape'
		);
	});

	it('decides as the operator with a PUT of the answer, and reopens with a DELETE', async () => {
		const { api, sent } = stubFetch(json(200, decided));
		expect(await api.decide('D-3', { option: 0 })).toEqual(decided);
		const reopened = stubFetch(json(200, open));
		expect(await reopened.api.reopen('D-3')).toEqual(open);
		expect(sent).toEqual([
			{ path: '/api/decisions/D-3/answer', options: jsonOptions('PUT', { answer: { option: 0 } }) }
		]);
		expect(reopened.sent).toEqual([
			{ path: '/api/decisions/D-3/answer', options: { method: 'DELETE' } }
		]);
	});

	it('fails a decide answered with an open decision, or a reopen with a decided one, as a fault', async () => {
		await expectFault(
			stubFetch(json(200, open)).api.decide('D-3', { option: 0 }),
			'the answer is not the shape'
		);
		await expectFault(
			stubFetch(json(200, decided)).api.reopen('D-3'),
			'the answer is not the shape'
		);
	});

	it.each([
		[
			'an ask answered by another asker',
			() =>
				stubFetch(json(201, { ...open, askedBy: 'agent-b' })).api.askDecision(
					'TL-1',
					'Where?',
					options,
					'agent-a'
				)
		],
		[
			'an ask answered with something not a decision',
			() => stubFetch(json(201, {})).api.askDecision('TL-1', 'Where?', options, 'agent-a')
		],
		[
			'a record answered on another ticket',
			() =>
				stubFetch(
					json(201, {
						...decided,
						ticketId: 'TL-9',
						state: { ...decided.state, decidedBy: { agent: 'agent-a' } }
					})
				).api.recordDecision('TL-1', 'Where?', options, 'agent-a', { option: 0 }, '')
		],
		[
			'an ask on the board answered on a ticket',
			() => stubFetch(json(201, open)).api.askDecision(null, 'Where?', options, 'agent-a')
		],
		[
			'an ask on a ticket answered on the board',
			() =>
				stubFetch(json(201, { ...open, ticketId: null, ticketName: null })).api.askDecision(
					'TL-1',
					'Where?',
					options,
					'agent-a'
				)
		],
		[
			'a record on the board answered on a ticket',
			() =>
				stubFetch(
					json(201, { ...decided, state: { ...decided.state, decidedBy: { agent: 'agent-a' } } })
				).api.recordDecision(null, 'Where?', options, 'agent-a', { option: 0 }, '')
		],
		[
			'a record on a ticket answered on the board',
			() =>
				stubFetch(
					json(201, {
						...decided,
						ticketId: null,
						ticketName: null,
						state: { ...decided.state, decidedBy: { agent: 'agent-a' } }
					})
				).api.recordDecision('TL-1', 'Where?', options, 'agent-a', { option: 0 }, '')
		],
		[
			'a record answered by another agent',
			() =>
				stubFetch(
					json(201, { ...decided, state: { ...decided.state, decidedBy: { agent: 'agent-b' } } })
				).api.recordDecision('TL-1', 'Where?', options, 'agent-a', { option: 0 }, '')
		],
		[
			'a decide answered with another decision',
			() => stubFetch(json(200, { ...decided, id: 'D-4' })).api.decide('D-3', { option: 0 })
		],
		[
			'a reopen answered with another decision',
			() => stubFetch(json(200, { ...open, id: 'D-4' })).api.reopen('D-3')
		],
		[
			'a page answered with something not a page',
			() => stubFetch(json(200, { decisions: [] })).api.listDecisions(null, 'open', null)
		]
	])('fails %s as a fault', async (_why, request) => {
		await expectFault(request(), 'the answer is not the shape');
	});

	it("takes an agent's decision sent back for the same answer", async () => {
		const byAgent = { ...decided, state: { ...decided.state, decidedBy: { agent: 'agent-a' } } };
		expect(await stubFetch(json(200, byAgent)).api.decide('D-3', { option: 0 })).toEqual(byAgent);
	});

	it('takes already_decided, answered 409, as a refusal', async () => {
		const { api } = stubFetch(json(409, { code: 'already_decided' }));
		expect(await rejection(api.decide('D-3', { option: 1 }))).toEqual(
			new ApiError('already_decided')
		);
	});
});

describe('the search request', () => {
	const page = {
		results: [
			{
				ticketId: 'TL-1',
				ticketName: 'Login',
				column: 'backlog',
				match: { in: 'name', marks: [[0, 5]] }
			}
		],
		capped: false
	};

	it('sends the query in the address and reads the results', async () => {
		const { api, sent } = stubFetch(json(200, page));
		expect(await api.searchTickets('log in & é')).toEqual(page);
		expect(sent.map((request) => [request.path, request.options.method])).toEqual([
			['/api/search?q=log%20in%20%26%20%C3%A9', 'GET']
		]);
	});

	it('reads a page that stopped at the cap', async () => {
		const capped = { ...page, capped: true };
		expect(await stubFetch(json(200, capped)).api.searchTickets('login')).toEqual(capped);
	});

	it('sends a lone surrogate as the replacement character', async () => {
		const { api, sent } = stubFetch(json(200, page));
		await api.searchTickets('log\uD83D');
		expect(sent.map((request) => request.path)).toEqual(['/api/search?q=log%EF%BF%BD']);
	});

	it('fails an answer that is not a search page as a fault', async () => {
		const twice = { ...page, results: [page.results[0], page.results[0]] };
		await expectFault(stubFetch(json(200, twice)).api.searchTickets('login'), 'not the shape');
		const unsaid = { results: page.results };
		await expectFault(stubFetch(json(200, unsaid)).api.searchTickets('login'), 'not the shape');
		await expectFault(stubFetch(json(200, {})).api.searchTickets('login'), 'not the shape');
	});

	it('takes too_long, answered 422, as a refusal', async () => {
		const { api } = stubFetch(json(422, { code: 'too_long' }));
		expect(await rejection(api.searchTickets('x'))).toEqual(new ApiError('too_long'));
	});
});
