import { describe, expect, it } from 'vitest';
import type { HttpFetch } from './http-api';
import { createHttpApi } from './http-api';
import type { Ticket } from './types';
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
		const cases = [
			{ answer: () => new Response('[{"id":', { status: 200 }), text: 'GET /api/board: 200' },
			{ answer: json(200, { tickets: [] }), text: 'GET /api/board: the answer is not a list' },
			{ answer: json(200, [{ ...login, id: 'DEV-1' }]), text: 'GET /api/board: the answer' }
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
