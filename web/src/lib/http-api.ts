import type { Api } from './api';
import type { ApiErrorCode, Ticket } from './types';
import { ApiError, apiErrorCodes, isTicket } from './types';

// `createHttpApi` makes every request through this function: the browser's
// `fetch`, or in tests a stub that adds the server's address or gives set
// answers.
export type HttpFetch = (path: string, options: RequestInit) => Promise<Response>;

// A refused request has one of these statuses and carries `{ code }`.
const refusalStatuses = [404, 409, 422];

// Gives an `Api` that sends each call to the kanban server's HTTP API, one
// request for each method. A refusal with a known code rejects with an
// `ApiError`; any other failure (another status, an answer that is not the
// shape asked for, a lost connection) rejects with another error.
export function createHttpApi(fetch: HttpFetch): Api {
	// Sends one request and gives the answer's JSON body.
	async function send(method: string, path: string): Promise<unknown> {
		const request = `${method} ${path}`;
		const response = await fetch(path, { method });
		if (response.ok) {
			return await response.json().catch(() => {
				throw new Error(`${request}: ${response.status}: the answer is not JSON`);
			});
		}
		if (refusalStatuses.includes(response.status)) {
			const code = await refusalCode(response);
			if (code !== null) throw new ApiError(code);
		}
		throw new Error(`${request}: ${response.status}`);
	}

	return {
		async listTickets(): Promise<Ticket[]> {
			return ticketsFrom(await send('GET', '/api/board'), 'GET /api/board');
		},
		createTicket: notYet,
		renameTicket: notYet,
		setSchedule: notYet,
		setDescription: notYet,
		moveTicket: notYet,
		removeTicket: notYet,
		listComments: notYet,
		addComment: notYet,
		removeComment: notYet
	};
}

function notYet(): Promise<never> {
	return Promise.reject(new Error('not yet'));
}

// Gives the code in a refusal's body, or null when it has no known code.
async function refusalCode(response: Response): Promise<ApiErrorCode | null> {
	// A body that is not JSON has no code; the caller reports the status.
	const body: unknown = await response.json().catch(() => null);
	if (typeof body !== 'object' || body === null || !('code' in body)) return null;
	return apiErrorCodes.find((code) => code === body.code) ?? null;
}

// Gives the tickets in the answer to `request`, or fails when it is not a
// list of tickets.
function ticketsFrom(body: unknown, request: string): Ticket[] {
	if (!Array.isArray(body)) throw new Error(`${request}: the answer is not a list`);
	const list: unknown[] = body;
	if (!list.every(isTicket)) throw new Error(`${request}: the answer is not a list of tickets`);
	return list;
}
