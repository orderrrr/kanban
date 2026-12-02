import type { Api } from './api';
import type {
	Answer,
	ApiErrorBody,
	ApiErrorCode,
	Column,
	ColumnPage,
	Decision,
	DecisionOption,
	Schedule,
	Ticket,
	TicketCard
} from './types';
import {
	ApiError,
	apiErrorCodes,
	cardFits,
	columns,
	commentPageComments,
	columnPageCards,
	decisionPageDecisions,
	isColumnPage,
	isCommentPage,
	isComment,
	isDecision,
	isDecisionPage,
	isLevel,
	isSearchPage,
	isTicket,
	levelPageCards,
	trimText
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

// How often `watch` calls back from the first give-up until a stream opens or
// watching stops.
const pollIntervalMilliseconds = 10_000;

// `createHttpApi` opens the event stream at `path` through this function.
export type OpenEvents = (path: string) => EventStream;

// A refused request has one of these statuses and carries `{ code }`.
const refusalStatuses = [404, 409, 422];

// Gives an `Api` that sends each call to the kanban server's HTTP API, one
// request for each method. A refusal with a known code rejects with an
// `ApiError`; any other failure (another status, an answer that is not the
// shape asked for, a lost connection) rejects with another error.
// `pageVersion` is the build of the page that runs, which the server's served
// build is compared with.
export function createHttpApi(fetch: HttpFetch, openEvents: OpenEvents, pageVersion: string): Api {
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

	// Gives the build the server serves now, as SvelteKit writes it, or null
	// when it cannot be read: the stream's next opening asks again, so
	// nothing is lost.
	async function servedVersion(): Promise<string | null> {
		try {
			// Never from a cache, which could hide a new build.
			const answer = await fetch('/_app/version.json', { method: 'GET', cache: 'no-store' });
			if (!answer.ok) return null;
			const body: unknown = await answer.json();
			if (typeof body !== 'object' || body === null || !('version' in body)) return null;
			return typeof body.version === 'string' ? body.version : null;
		} catch {
			// A lost connection: the stream's next opening asks again.
			return null;
		}
	}

	// Sends a decision's change and gives the decision the server answers
	// with, which `fits` must take: the server answers with the decision it
	// changed, in the state the change leaves it.
	async function decisionChange(
		method: string,
		path: string,
		body: object | undefined,
		fits: (decision: Decision) => boolean
	): Promise<Decision> {
		const request = `${method} ${path}`;
		const decision = answerOf(await send(method, path, body), isDecision, request);
		if (!fits(decision)) throw notTheShape(request);
		return decision;
	}

	// Sends a change and gives the ticket the server answers with.
	async function change(method: string, path: string, body: object): Promise<Ticket> {
		return answerOf(await send(method, path, body), isTicket, `${method} ${path}`);
	}

	// Reads the column page at `path`. It must hold at most `cardsMax` cards,
	// each of `column` under `parent`, as `getLevel` checks a level's columns.
	async function columnPageAt(
		path: string,
		parent: string | null,
		column: Column,
		cardsMax: number
	): Promise<ColumnPage> {
		const page = answerOf(await send('GET', path), isColumnPage, `GET ${path}`);
		const fits = (card: TicketCard) => cardFits(card, column, parent);
		if (page.cards.length > cardsMax || !page.cards.every(fits)) {
			throw notTheShape(`GET ${path}`);
		}
		return page;
	}

	return {
		async getLevel(parent) {
			const path = levelPath(parent);
			const level = answerOf(await send('GET', path), isLevel, `GET ${path}`);
			// The level must be the one asked for, each column a first page.
			const parentGiven = level.parent === null ? null : level.parent.id;
			const firstPages = columns.every(
				(column) => level.columns[column].cards.length <= levelPageCards
			);
			if (parentGiven !== parent || !firstPages) {
				throw notTheShape(`GET ${path}`);
			}
			return level;
		},
		async listColumn(parent, column, after) {
			const path = `${levelPath(parent)}/columns/${column}?after=${encodeURIComponent(after)}`;
			return columnPageAt(path, parent, column, columnPageCards);
		},
		async listColumnFirst(parent, column, count) {
			const path = `${levelPath(parent)}/columns/${column}?first=${count}`;
			return columnPageAt(path, parent, column, count);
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
		async setColour(id, colour) {
			return change('PUT', `${ticketPath(id)}/colour`, { colour });
		},
		async moveTicket(id, column, index) {
			return change('PUT', `${ticketPath(id)}/place`, { column, index });
		},
		async removeTicket(id) {
			await send('DELETE', ticketPath(id));
		},
		async listComments(ticketId, before) {
			const query = before === null ? '' : `?before=${encodeURIComponent(before)}`;
			const path = `${ticketPath(ticketId)}/comments${query}`;
			const page = answerOf(await send('GET', path), isCommentPage, `GET ${path}`);
			if (page.comments.length > commentPageComments) {
				throw notTheShape(`GET ${path}`);
			}
			return page;
		},
		async addComment(ticketId, text) {
			const path = `${ticketPath(ticketId)}/comments`;
			return answerOf(await send('POST', path, { text }), isComment, `POST ${path}`);
		},
		async removeComment(id) {
			await send('DELETE', `/api/comments/${pathPart(id)}`);
		},

		async askDecision(ticketId, question, options, askedBy) {
			const path = decisionsOn(ticketId);
			const body = { question, options: optionFields(options), askedBy };
			return decisionChange('POST', path, body, (decision) => {
				const asker = decision.askedBy === trimText(askedBy);
				return decision.ticketId === ticketId && asker && decision.state.open;
			});
		},
		async recordDecision(ticketId, question, options, agent, answer, note) {
			const path = `${decisionsOn(ticketId)}/recorded`;
			const body = {
				question,
				options: optionFields(options),
				agent,
				answer: answerFields(answer),
				note
			};
			return decisionChange('POST', path, body, (decision) => {
				if (decision.ticketId !== ticketId || decision.state.open) return false;
				const decidedBy = decision.state.decidedBy;
				return 'agent' in decidedBy && decidedBy.agent === trimText(agent);
			});
		},
		async listDecisions(scope, tab, after) {
			const query = after === null ? '' : `?after=${encodeURIComponent(after)}`;
			const path = `${levelPath(scope)}/decisions/${tab}${query}`;
			const page = answerOf(await send('GET', path), isDecisionPage, `GET ${path}`);
			// The page must be of the tab asked for, and one page at most.
			const inTab = page.decisions.every((decision) => decision.state.open === (tab === 'open'));
			if (page.decisions.length > decisionPageDecisions || !inTab) {
				throw notTheShape(`GET ${path}`);
			}
			return page;
		},
		async decide(id, answer) {
			const path = `${decisionPath(id)}/answer`;
			// The server sends back a decision decided already with the same
			// answer as it is, an agent's included, so who decided is not checked.
			return decisionChange('PUT', path, { answer: answerFields(answer) }, (decision) => {
				return decision.id === id && !decision.state.open;
			});
		},
		async reopen(id) {
			const path = `${decisionPath(id)}/answer`;
			return decisionChange('DELETE', path, undefined, (decision) => {
				return decision.id === id && decision.state.open;
			});
		},
		async searchTickets(query) {
			// A lone surrogate (half of a pasted emoji) cannot be sent in an
			// address, so it goes as the replacement character.
			const path = `/api/search?q=${encodeURIComponent(query.toWellFormed())}`;
			return answerOf(await send('GET', path), isSearchPage, `GET ${path}`);
		},

		// The server sends `changed` after each change it commits. The stream
		// also reports each time it opens, the first time included: a change
		// may come between the page's first read and the stream joining, or
		// while the stream was away, so an open counts as a change too. The
		// browser reconnects by itself after a lost connection, but gives a
		// stream up for good after an answer that is not one; then a new one
		// opens after a pause, until watching stops. Each time a stream opens,
		// the server may have been started on a new build, so the served build
		// is read too.
		//
		// A new stream may not open for a long time (all the server's stream
		// slots are taken, or a proxy answers 502 while the server restarts),
		// and the page would show no change until one does. So from the first
		// give-up until a stream opens or watching stops, `watch` also calls
		// back every `pollIntervalMilliseconds`.
		//
		// It tells `onLive` whether a stream is open: false on each error, as
		// the browser then reconnects or gives up, and true when one opens. A
		// poll is not a stream, so it does not change this.
		watch(onChange, onNewVersion, onLive) {
			let stopped = false;
			let reopening: ReturnType<typeof setTimeout> | undefined;
			let polling: ReturnType<typeof setInterval> | undefined;
			const open = (): EventStream => {
				const stream = openEvents('/api/events');
				stream.addEventListener('changed', () => onChange());
				stream.addEventListener('open', () => {
					if (stopped) return;
					onLive(true);
					clearInterval(polling);
					polling = undefined;
					onChange();
					void servedVersion().then((served) => {
						if (!stopped && served !== null && served !== pageVersion) onNewVersion();
					});
				});
				stream.addEventListener('error', () => {
					if (stopped) return;
					onLive(false);
					if (stream.readyState !== streamClosed) return;
					polling ??= setInterval(() => onChange(), pollIntervalMilliseconds);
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
				clearInterval(polling);
				current.close();
			};
		}
	};
}

// Gives the ticket's path.
function ticketPath(id: string): string {
	return `/api/tickets/${pathPart(id)}`;
}

// Gives where new decisions on the ticket `ticketId` are posted, or on the
// board when it is null.
function decisionsOn(ticketId: string | null): string {
	return ticketId === null ? '/api/decisions' : `${ticketPath(ticketId)}/decisions`;
}

function decisionPath(id: string): string {
	return `/api/decisions/${pathPart(id)}`;
}

// Gives copies that hold only an option's fields: the server refuses any other
// field, and a caller may pass a Svelte proxy or an object with more in it.
function optionFields(options: DecisionOption[]): DecisionOption[] {
	return options.map(({ label, cost, recommended }) => ({ label, cost, recommended }));
}

// Gives a copy that holds only the answer's one field, for the same reason.
function answerFields(answer: Answer): Answer {
	return 'option' in answer ? { option: answer.option } : { other: answer.other };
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

// Gives the fault for an answer to `request` that is not the shape asked for.
function notTheShape(request: string): Error {
	return new Error(`${request}: the answer is not the shape asked for`);
}

// Gives the answer to `request` when `is` takes it, or fails.
function answerOf<Value>(
	body: unknown,
	is: (value: unknown) => value is Value,
	request: string
): Value {
	if (!is(body)) throw notTheShape(request);
	return body;
}
