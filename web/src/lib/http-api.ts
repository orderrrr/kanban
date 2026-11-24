import type { Api } from './api';
import type { ApiErrorCode, Schedule, Ticket } from './types';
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
	// Sends one request, with `body` as JSON when given, and gives the
	// answer's JSON body, or null for a 204.
	async function send(method: string, path: string, body?: object): Promise<unknown> {
		const request = `${method} ${path}`;
		const options: RequestInit =
			body === undefined
				? { method }
				: { method, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) };
		const response = await fetch(path, options);
		if (response.status === 204) return null;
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

	// Sends a change and gives the ticket the server answers with.
	async function change(method: string, path: string, body: object): Promise<Ticket> {
		return ticketFrom(await send(method, path, body), `${method} ${path}`);
	}

	return {
		async listTickets(): Promise<Ticket[]> {
			return ticketsFrom(await send('GET', '/api/board'), 'GET /api/board');
		},
		async createTicket(name, schedule, parent) {
			return change('POST', '/api/tickets', { name, schedule: datesOnly(schedule), parent });
		},
		async renameTicket(id, name) {
			return change('PUT', `${ticketPath(id)}/name`, { name });
		},
		async setSchedule(id, schedule) {
			return change('PUT', `${ticketPath(id)}/schedule`, { schedule: datesOnly(schedule) });
		},
		async setDescription(id, description) {
			return change('PUT', `${ticketPath(id)}/description`, { description });
		},
		async moveTicket(id, column, index) {
			return change('PUT', `${ticketPath(id)}/place`, { column, index });
		},
		async removeTicket(id) {
			await send('DELETE', ticketPath(id));
		},
		listComments: notYet,
		addComment: notYet,
		removeComment: notYet
	};
}

function notYet(): Promise<never> {
	return Promise.reject(new Error('not yet'));
}

// Gives the ticket's path. The ID is one part of it, however malformed, so the
// server reads it as an ID and refuses a bad one as `invalid_id`. A lone half
// of a surrogate pair, which `encodeURIComponent` cannot encode, goes as U+FFFD.
function ticketPath(id: string): string {
	return `/api/tickets/${encodeURIComponent(id.toWellFormed())}`;
}

// Gives a copy that holds only the two dates: the server refuses any other
// field, and a caller may pass a Svelte proxy or an object with more in it.
function datesOnly(schedule: Schedule): Schedule {
	if (schedule === null) return null;
	return { start: schedule.start, due: schedule.due };
}

// Gives the code in a refusal's body, or null when it has no known code.
async function refusalCode(response: Response): Promise<ApiErrorCode | null> {
	// A body that is not JSON has no code; the caller reports the status.
	const body: unknown = await response.json().catch(() => null);
	if (typeof body !== 'object' || body === null || !('code' in body)) return null;
	return apiErrorCodes.find((code) => code === body.code) ?? null;
}

// Gives the ticket in the answer to `request`, or fails when it is not one.
function ticketFrom(body: unknown, request: string): Ticket {
	if (!isTicket(body)) throw new Error(`${request}: the answer is not a ticket`);
	return body;
}

// Gives the tickets in the answer to `request`, or fails when it is not a
// list of tickets.
function ticketsFrom(body: unknown, request: string): Ticket[] {
	if (!Array.isArray(body)) throw new Error(`${request}: the answer is not a list`);
	const list: unknown[] = body;
	if (!list.every(isTicket)) throw new Error(`${request}: the answer is not a list of tickets`);
	return list;
}
