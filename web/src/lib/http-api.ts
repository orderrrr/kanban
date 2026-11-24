import type { Api } from './api';
import type { ApiErrorBody, ApiErrorCode, Schedule, Ticket, TicketCard } from './types';
import {
	ApiError,
	apiErrorCodes,
	columnPageCards,
	isColumnPage,
	isCommentPage,
	isComment,
	isLevel,
	isTicket
} from './types';

// `createHttpApi` makes every request through this function: the browser's
// `fetch`, or in tests a stub that adds the server's address or gives set
// answers.
export type HttpFetch = (path: string, options: RequestInit) => Promise<Response>;

// What `watch` needs of an event stream: the browser's `EventSource` has it,
// and tests pass a stand-in, as Node has no `EventSource`.
export interface EventStream {
	readonly readyState: number;
	addEventListener(type: string, listener: () => void): void;
	close(): void;
}

// These are the states of a stream, as `EventSource` numbers its
// `readyState`. The browser gives a stream up for good after an answer other
// than the stream (such as a proxy's 502 while the server restarts, or the
// server's 503 while it stops).
export const streamConnecting = 0;
export const streamOpen = 1;
export const streamClosed = 2;

// How long `watch` waits before it opens a new stream in place of one the
// browser gave up.
const reopenDelayMilliseconds = 3000;

// `createHttpApi` opens the event stream at `path` through this function.
export type OpenEvents = (path: string) => EventStream;

// A refused request has one of these statuses and carries `{ code }`.
const refusalStatuses = [404, 409, 422];

// Gives an `Api` that sends each call to the kanban server's HTTP API, one
// request for each method. A refusal with a known code rejects with an
// `ApiError`; any other failure (another status, an answer that is not the
// shape asked for, a lost connection) rejects with another error.
export function createHttpApi(fetch: HttpFetch, openEvents: OpenEvents): Api {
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
		return answerOf(await send(method, path, body), isTicket, `${method} ${path}`);
	}

	return {
		async listTickets(): Promise<Ticket[]> {
			return listOf(await send('GET', '/api/board'), isTicket, 'GET /api/board');
		},
		async getLevel(parent) {
			const path = levelPath(parent);
			return answerOf(await send('GET', path), isLevel, `GET ${path}`);
		},
		async listColumn(parent, column, after) {
			const path = `${levelPath(parent)}/columns/${column}?after=${encodeURIComponent(after)}`;
			const page = answerOf(await send('GET', path), isColumnPage, `GET ${path}`);
			// The page must be of the column asked for, as a level's columns are.
			const fits = (card: TicketCard) => card.column === column && card.parent === parent;
			if (page.cards.length > columnPageCards || !page.cards.every(fits)) {
				throw new Error(`GET ${path}: the answer is not the shape asked for`);
			}
			return page;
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
		async listAllComments() {
			return listOf(await send('GET', '/api/comments'), isComment, 'GET /api/comments');
		},
		async listComments(ticketId, before) {
			const query = before === null ? '' : `?before=${encodeURIComponent(before)}`;
			const path = `${ticketPath(ticketId)}/comments${query}`;
			return answerOf(await send('GET', path), isCommentPage, `GET ${path}`);
		},
		async addComment(ticketId, text) {
			const path = `${ticketPath(ticketId)}/comments`;
			return answerOf(await send('POST', path, { text }), isComment, `POST ${path}`);
		},
		async removeComment(id) {
			await send('DELETE', `/api/comments/${pathPart(id)}`);
		},

		// The server sends `changed` after each change it commits. The stream
		// also reports each time it opens, the first time included: a change
		// may come between the page's first read and the stream joining, or
		// while the stream was away, so an open counts as a change too. The
		// browser reconnects by itself after a lost connection, but gives a
		// stream up for good after an answer that is not one; then a new one
		// opens after a pause, until watching stops.
		watch(onChange) {
			let stopped = false;
			let reopening: ReturnType<typeof setTimeout> | undefined;
			const open = (): EventStream => {
				const stream = openEvents('/api/events');
				stream.addEventListener('changed', () => onChange());
				stream.addEventListener('open', () => onChange());
				stream.addEventListener('error', () => {
					if (stopped || stream.readyState !== streamClosed) return;
					reopening = setTimeout(() => {
						current = open();
					}, reopenDelayMilliseconds);
				});
				return stream;
			};
			let current = open();
			return () => {
				stopped = true;
				clearTimeout(reopening);
				current.close();
			};
		}
	};
}

// Gives the ticket's path.
function ticketPath(id: string): string {
	return `/api/tickets/${pathPart(id)}`;
}

// Gives the path of the level under `parent`. The server reads the part `top`
// as the top level, so that one ID, which is not a ticket ID, is refused here,
// as the fake refuses it. Any other ID goes to the server, which refuses a bad
// one in the contract order: a malformed cursor first, then `invalid_id`.
function levelPath(parent: string | null): string {
	if (parent === null) return '/api/levels/top';
	// `pathPart` first, so an ID that is not text is a fault, not `invalid_id`.
	const part = pathPart(parent);
	if (part === 'top') throw new ApiError('invalid_id');
	return `/api/levels/${part}`;
}

// This is the fault for an ID that is not text, which never reaches the server.
export const idNotText = 'the ID is not text';

// Gives the text `id` encoded as one part of a path, however malformed, so
// the server reads it as an ID and refuses a bad one as `invalid_id`. A lone
// half of a surrogate pair, which `encodeURIComponent` cannot encode, goes as
// U+FFFD.
function pathPart(id: string): string {
	// A path has no types, so the server would read an ID that is not text as
	// one and refuse it as `invalid_id`; it is a fault in the page instead.
	if (typeof id !== 'string') throw new TypeError(idNotText);
	return encodeURIComponent(id.toWellFormed());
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
	return isApiErrorBody(body) ? body.code : null;
}

// Tells whether `value` is a refusal's body with a known code.
function isApiErrorBody(value: unknown): value is ApiErrorBody {
	if (typeof value !== 'object' || value === null || !('code' in value)) return false;
	return apiErrorCodes.some((code) => code === value.code);
}

// Gives the answer to `request` when `is` takes it, or fails.
function answerOf<Value>(
	body: unknown,
	is: (value: unknown) => value is Value,
	request: string
): Value {
	if (!is(body)) throw new Error(`${request}: the answer is not the shape asked for`);
	return body;
}

// Gives the answer to `request` when it is a list that `is` takes each item
// of, or fails.
function listOf<Value>(
	body: unknown,
	is: (value: unknown) => value is Value,
	request: string
): Value[] {
	if (!Array.isArray(body)) throw new Error(`${request}: the answer is not a list`);
	const list: unknown[] = body;
	if (!list.every(is)) throw new Error(`${request}: the answer is not the shape asked for`);
	return list;
}
