import { describe, expect, it } from 'vitest';
import type { HttpFetch } from './http-api';
import { createHttpApi } from './http-api';
import type { Ticket, TicketComment } from './types';
import { ApiError } from './types';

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
	return { api: createHttpApi(fetch), sent };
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
	description: ''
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

describe('reading an answer', () => {
	it('gives the body of a 2xx answer', async () => {
		const { api, sent } = stubFetch(json(200, [login]));
		expect(await api.listTickets()).toEqual([login]);
		expect(sent).toEqual([{ path: '/api/board', options: { method: 'GET' } }]);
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
			const error = await rejection(api.listTickets());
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
			await expectFault(api.listTickets(), 'GET /api/board: 4');
		}
	});

	it('fails every other status as a fault naming the request and the status', async () => {
		for (const status of [400, 403, 413, 500, 503]) {
			const { api } = stubFetch(empty(status));
			await expectFault(api.listTickets(), `GET /api/board: ${status}`);
		}
	});

	it('fails a 2xx answer that is not JSON, or not the shape asked for, as a fault', async () => {
		const { parent: _parent, ...withoutParent } = login;
		const cases = [
			{ answer: () => new Response('[{"id":', { status: 200 }), text: 'GET /api/board: 200' },
			{ answer: json(200, { tickets: [] }), text: 'GET /api/board: the answer is not a list' },
			{ answer: json(200, [{ ...login, id: 'DEV-1' }]), text: 'GET /api/board: the answer' },
			{ answer: json(200, [{ ...login, parent: 'TL-0' }]), text: 'GET /api/board: the answer' },
			{ answer: json(200, [withoutParent]), text: 'GET /api/board: the answer' },
			{ answer: json(200, [{ ...login, parent: ['TL-1'] }]), text: 'GET /api/board: the answer' },
			{ answer: json(200, [null]), text: 'GET /api/board: the answer' }
		];
		for (const { answer, text } of cases) {
			const { api } = stubFetch(answer);
			await expectFault(api.listTickets(), text);
		}
	});

	it('passes on a rejected fetch, such as a lost connection', async () => {
		const lost = new TypeError('Failed to fetch');
		const { api } = stubFetch(empty(200), lost);
		expect(await rejection(api.listTickets())).toBe(lost);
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

describe('the comment requests', () => {
	const comment: TicketComment = {
		id: 'C-1',
		ticketId: 'TL-1',
		text: 'Looks good',
		at: '2026-11-24T09:00:00.000Z'
	};

	it('lists every comment', async () => {
		const { api, sent } = stubFetch(json(200, [comment]));
		expect(await api.listComments()).toEqual([comment]);
		expect(sent).toEqual([{ path: '/api/comments', options: { method: 'GET' } }]);
	});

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
			[{ ...comment, id: 'TL-1' }],
			[{ ...comment, id: ['C-1'] }],
			[{ ...comment, ticketId: 'TL-0' }],
			[{ ...comment, ticketId: ['TL-1'] }],
			[null]
		];
		for (const answer of answers) {
			const listed = stubFetch(json(200, answer));
			await expectFault(listed.api.listComments(), 'GET /api/comments: the answer');
		}
		const added = stubFetch(json(201, { ...comment, at: 'today' }));
		await expectFault(
			added.api.addComment('TL-1', 'x'),
			'POST /api/tickets/TL-1/comments: the answer'
		);
	});
});
