import type { Api } from './api';
import { searchBoard } from './fake-search';
import { seedComments, seedTickets } from './seed';
import {
	childrenOf,
	columnPage,
	familyOf,
	isDecisionIn,
	levelOf,
	placeAt,
	trailTo
} from './tickets';
import type {
	Answer,
	CommentPage,
	Decision,
	DecisionOption,
	DecisionPage,
	DecisionState,
	IsoDate,
	StoredDecision,
	Schedule,
	Ticket,
	TicketComment
} from './types';
import {
	ApiError,
	charCount,
	columnFirstCardsMax,
	columnPageCards,
	columns,
	commentPageComments,
	commentCharsMax,
	commentNumber,
	commentsMax,
	decisionNumber,
	decisionPageDecisions,
	decisionTabs,
	decisionsMax,
	depthMax,
	descriptionCharsMax,
	generatedNumber,
	generatedNumberMax,
	answerCharsMax,
	answerRefusal,
	isComment,
	isCommentId,
	isStoredDecision,
	isDecisionId,
	noteCharsMax,
	optionCostCharsMax,
	optionLabelCharsMax,
	optionsMax,
	optionsMin,
	optionsSentMax,
	questionCharsMax,
	searchRowsMax,
	isSchedule,
	isTicket,
	isTicketColour,
	isTicketId,
	textCharsMax,
	ticketCommentsMax,
	ticketsMax,
	trimText
} from './types';

// Where the board is kept between visits. Only `getItem` and `setItem` are
// needed, so tests can pass a plain in-memory stand-in for `localStorage`.
export type BoardStorage = Pick<Storage, 'getItem' | 'setItem'>;

// The key the fake keeps its board under.
export const storageKey = 'kanban-board';

// This is what is saved: every ticket in board order, every comment and decision
// oldest first, and the numbers the next generated ticket, comment and
// decision IDs will get. The page never sees the numbers. A board saved before
// decisions has none.
interface Board {
	tickets: Ticket[];
	generatedNumberNext: number;
	comments: TicketComment[];
	commentNumberNext: number;
	decisions: StoredDecision[];
	decisionNumberNext: number;
}

// A request no typed page could send: a fault in the client, not the user's
// input, so it is not an `ApiError`.
export class MalformedRequest extends Error {
	constructor(what: string) {
		super(`malformed request: ${what}`);
		this.name = 'MalformedRequest';
	}
}

// A saved board that isn't a board this code could have written. It is kept,
// never replaced by the seed, so no work is lost.
export class UnreadableBoard extends Error {
	constructor(why: string) {
		super(`the saved board is unreadable: ${why}`);
		this.name = 'UnreadableBoard';
	}
}

// An `Api` that keeps the board in the browser, standing in for the server.
// It reads the saved board once, or seeds one for `today` on the first visit.
// `now` gives the time a comment is written, as the server's clock would. A
// search reads at most `searchRows` rows of the index, as the server's
// `--search-rows` sets: fewer than the cap only in tests, to reach it.
export function createFakeApi(
	storage: BoardStorage,
	today: IsoDate,
	now: () => Date,
	searchRows = searchRowsMax
): Api {
	// The server refuses any other `--search-rows`, so a test that passes one
	// would check a cap the server cannot have.
	if (!Number.isInteger(searchRows) || searchRows < 1 || searchRows > searchRowsMax) {
		throw new Error(`a search cap of ${searchRows} rows is out of range`);
	}
	let board = load(storage, today);

	// Every change makes a new board and saves it before keeping it, so a failed
	// save leaves the board as it was.
	function keep(next: Board): void {
		storage.setItem(storageKey, JSON.stringify(next));
		board = next;
	}

	// Gives a copy of `decision` as the API gives it, with its ticket's name,
	// or null on the board.
	function given(decision: StoredDecision): Decision {
		const copy = structuredClone(decision);
		// Each return sets `ticketId` again: TypeScript does not narrow a spread
		// by a check on one of its fields.
		if (copy.ticketId === null) return { ...copy, ticketId: null, ticketName: null };
		return { ...copy, ticketId: copy.ticketId, ticketName: findTicket(board, copy.ticketId).name };
	}

	// Checks the decision limit, then adds a decision on `ticketId` (null for
	// the board) in `state`, asked at `askedAt`, and gives it. The caller has
	// checked everything else, in the error order.
	function addDecision(
		ticketId: string | null,
		texts: DecisionTexts,
		askedAt: string,
		state: DecisionState
	): Decision {
		const number = board.decisionNumberNext;
		if (decisionLimitReached(board.decisions.length, number)) {
			throw new ApiError('decision_limit');
		}
		const decision: StoredDecision = {
			id: `D-${number}`,
			ticketId,
			question: texts.question,
			options: texts.options,
			askedBy: texts.name,
			askedAt,
			state
		};
		keep({
			...board,
			decisions: [...board.decisions, decision],
			decisionNumberNext: number + 1
		});
		return given(decision);
	}

	// Replaces one decision's state and gives the decision.
	function setState(decision: StoredDecision, state: DecisionState): Decision {
		const changed: StoredDecision = { ...decision, state };
		const decisions = board.decisions.map((each) => (each.id === decision.id ? changed : each));
		keep({ ...board, decisions });
		return given(changed);
	}

	// Replaces one ticket and gives back a copy of it.
	function update(id: string, change: (ticket: Ticket) => Ticket): Ticket {
		const updated = change(findTicket(board, id));
		const tickets = board.tickets.map((ticket) => (ticket.id === id ? updated : ticket));
		keep({ ...board, tickets });
		return structuredClone(updated);
	}

	return {
		async getLevel(parent) {
			if (parent === null) return levelOf(board.tickets, board.comments, board.decisions, null);
			requireString(parent, 'parent');
			return levelOf(board.tickets, board.comments, board.decisions, findTicket(board, parent));
		},

		async listColumn(parent, column, after) {
			if (parent !== null) requireString(parent, 'parent');
			requireColumn(column);
			requireString(after, 'after');
			if (!/^(0|[1-9][0-9]*)$/.test(after))
				throw new MalformedRequest('not in the form of a cursor the fake gives');
			if (parent !== null) findTicket(board, parent);
			return columnPage(
				board.tickets,
				board.comments,
				board.decisions,
				parent,
				column,
				Number(after),
				columnPageCards
			);
		},

		async listColumnFirst(parent, column, count) {
			if (parent !== null) requireString(parent, 'parent');
			requireColumn(column);
			const counted = Number.isSafeInteger(count) && count >= 1 && count <= columnFirstCardsMax;
			if (!counted) {
				throw new MalformedRequest(`count is not a whole number from 1 to ${columnFirstCardsMax}`);
			}
			if (parent !== null) findTicket(board, parent);
			return columnPage(board.tickets, board.comments, board.decisions, parent, column, 0, count);
		},

		async createTicket(name, schedule, parent) {
			requireString(name, 'name');
			const copy = copySchedule(schedule);
			if (parent !== null) requireString(parent, 'parent');
			if (parent !== null) findTicket(board, parent);
			const text = cleanText(name);
			if (!isSchedule(copy)) throw new ApiError('bad_schedule');
			const number = board.generatedNumberNext;
			if (ticketLimitReached(board.tickets.length) || number > generatedNumberMax) {
				throw new ApiError('ticket_limit');
			}
			if (parent !== null && trailTo(board.tickets, parent).length >= depthMax) {
				throw new ApiError('depth_limit');
			}
			const ticket: Ticket = {
				id: `TL-${number}`,
				name: text,
				column: 'backlog',
				schedule: copy,
				parent,
				description: '',
				colour: null
			};
			keep({
				...board,
				tickets: [...board.tickets, ticket],
				generatedNumberNext: number + 1
			});
			return structuredClone(ticket);
		},

		async renameTicket(id, name) {
			requireString(id, 'id');
			requireString(name, 'name');
			findTicket(board, id);
			const text = cleanText(name);
			return update(id, (ticket) => ({ ...ticket, name: text }));
		},

		async setDescription(id, description) {
			requireString(id, 'id');
			requireString(description, 'description');
			findTicket(board, id);
			const text = trimText(description);
			if (charCount(text) > descriptionCharsMax) throw new ApiError('too_long');
			return update(id, (ticket) => ({ ...ticket, description: text }));
		},

		async setColour(id, colour) {
			requireString(id, 'id');
			if (colour !== null) requireString(colour, 'colour');
			findTicket(board, id);
			if (colour !== null && !isTicketColour(colour)) throw new ApiError('bad_colour');
			return update(id, (ticket) => ({ ...ticket, colour }));
		},

		async setSchedule(id, schedule) {
			requireString(id, 'id');
			const copy = copySchedule(schedule);
			findTicket(board, id);
			if (!isSchedule(copy)) throw new ApiError('bad_schedule');
			return update(id, (ticket) => ({ ...ticket, schedule: copy }));
		},

		async moveTicket(id, column, index) {
			requireString(id, 'id');
			requireColumn(column);
			requireIndex(index);
			const ticket = findTicket(board, id);
			const others = childrenOf(board.tickets, ticket.parent).filter(
				(other) => other.column === column && other.id !== id
			);
			if (index < 0 || index > others.length) throw new ApiError('bad_position');
			const tickets = placeAt(board.tickets, ticket, column, index);
			keep({ ...board, tickets });
			return structuredClone(findTicket({ ...board, tickets }, id));
		},

		async removeTicket(id) {
			requireString(id, 'id');
			findTicket(board, id);
			if (childrenOf(board.tickets, id).length > 0) throw new ApiError('has_sub_tickets');
			keep({
				...board,
				tickets: board.tickets.filter((ticket) => ticket.id !== id),
				comments: board.comments.filter((comment) => comment.ticketId !== id),
				decisions: board.decisions.filter((decision) => decision.ticketId !== id)
			});
		},

		async listComments(ticketId, before) {
			requireString(ticketId, 'ticketId');
			if (before !== null) {
				requireString(before, 'before');
				if (!isCommentId(before)) throw new MalformedRequest('before is not a comment ID');
			}
			findTicket(board, ticketId);
			const family = familyOf(board.tickets, ticketId);
			const below = before === null ? Infinity : commentNumber(before);
			// Comment numbers only grow, so the highest is the newest.
			const matching = board.comments
				.filter((comment) => family.has(comment.ticketId) && commentNumber(comment.id) < below)
				.toSorted((first, second) => commentNumber(second.id) - commentNumber(first.id));
			const comments = matching.slice(0, commentPageComments).map((comment) => ({
				...structuredClone(comment),
				ticketName: findTicket(board, comment.ticketId).name
			}));
			const more = matching.length > commentPageComments;
			const page: CommentPage = { comments, next: more ? (comments.at(-1)?.id ?? null) : null };
			return page;
		},

		async addComment(ticketId, text) {
			requireString(ticketId, 'ticketId');
			requireString(text, 'text');
			findTicket(board, ticketId);
			const trimmed = trimText(text);
			if (trimmed === '') throw new ApiError('blank');
			if (charCount(trimmed) > commentCharsMax) throw new ApiError('too_long');
			const number = board.commentNumberNext;
			const own = board.comments.filter((comment) => comment.ticketId === ticketId).length;
			if (commentLimitReached(board.comments.length, own) || number > generatedNumberMax) {
				throw new ApiError('comment_limit');
			}
			const comment: TicketComment = {
				id: `C-${number}`,
				ticketId,
				text: trimmed,
				at: now().toISOString()
			};
			keep({ ...board, comments: [...board.comments, comment], commentNumberNext: number + 1 });
			return structuredClone(comment);
		},

		async removeComment(id) {
			requireString(id, 'id');
			if (!isCommentId(id)) throw new ApiError('invalid_id');
			if (!board.comments.some((comment) => comment.id === id)) throw new ApiError('not_found');
			keep({ ...board, comments: board.comments.filter((comment) => comment.id !== id) });
		},

		async askDecision(ticketId, question, options, askedBy) {
			requireDecisionRequest(ticketId, question, options, askedBy);
			if (ticketId !== null) findTicket(board, ticketId);
			const texts = cleanDecisionTexts(question, options, askedBy, '', []);
			checkOptions(texts.options);
			return addDecision(ticketId, texts, now().toISOString(), { open: true });
		},

		async recordDecision(ticketId, question, options, agent, answer, note) {
			requireDecisionRequest(ticketId, question, options, agent);
			requireAnswer(answer);
			requireString(note, 'note');
			if (ticketId !== null) findTicket(board, ticketId);
			const texts = cleanDecisionTexts(question, options, agent, note, answerRules(answer));
			checkOptions(texts.options);
			// The texts above have refused a blank or long "Other" answer, so only
			// the option can be refused here.
			const refusal = answerRefusal(answer, texts.options.length);
			if (refusal !== null) throw new ApiError(refusal);
			// The server stamps a recorded decision once: asked and decided at once.
			const at = now().toISOString();
			return addDecision(ticketId, texts, at, {
				open: false,
				answer: trimmedAnswer(answer),
				decidedBy: { agent: texts.name },
				decidedAt: at,
				note: texts.note
			});
		},

		async listDecisions(scope, tab, after) {
			if (scope !== null) requireString(scope, 'scope');
			if (!decisionTabs.some((known) => known === tab)) throw new MalformedRequest('unknown tab');
			if (after !== null) {
				requireString(after, 'after');
				if (!isDecisionId(after)) throw new MalformedRequest('after is not a decision ID');
			}
			const family = scope === null ? null : familyOf(board.tickets, findTicket(board, scope).id);
			const inScope = board.decisions.filter((decision) => isDecisionIn(decision, family));
			const open = inScope.filter((decision) => decision.state.open);
			// Decision numbers only grow, so open ones run oldest first by number
			// and decided ones newest first.
			const order = tab === 'open' ? 1 : -1;
			const rest = inScope
				.filter((decision) => decision.state.open === (tab === 'open'))
				// A cursor's decision may have changed tab or gone, so `after` is
				// compared by number, never looked up.
				.filter(
					(decision) =>
						after === null || order * (decisionNumber(decision.id) - decisionNumber(after)) > 0
				)
				.toSorted(
					(first, second) => order * (decisionNumber(first.id) - decisionNumber(second.id))
				);
			const decisions = rest.slice(0, decisionPageDecisions).map(given);
			const more = rest.length > decisionPageDecisions;
			const page: DecisionPage = {
				decisions,
				next: more ? (decisions.at(-1)?.id ?? null) : null,
				counts: { open: open.length, decided: inScope.length - open.length }
			};
			return page;
		},

		async decide(id, answer) {
			requireString(id, 'id');
			requireAnswer(answer);
			const decision = findDecision(board, id);
			// A blank or long "Other" text comes before an option the decision
			// does not have, as `answerRefusal` checks them.
			const refusal = answerRefusal(answer, decision.options.length);
			if (refusal !== null) throw new ApiError(refusal);
			const cleaned = trimmedAnswer(answer);
			if (!decision.state.open) {
				if (sameAnswer(decision.state.answer, cleaned)) return given(decision);
				throw new ApiError('already_decided');
			}
			return setState(decision, {
				open: false,
				answer: cleaned,
				decidedBy: { operator: true },
				decidedAt: now().toISOString(),
				note: ''
			});
		},

		async reopen(id) {
			requireString(id, 'id');
			const decision = findDecision(board, id);
			if (decision.state.open) return given(decision);
			return setState(decision, { open: true });
		},

		async searchTickets(query) {
			requireString(query, 'query');
			return searchBoard(board.tickets, board.comments, query, searchRows);
		},

		// The fake keeps the board in this page alone, so nothing changes it
		// elsewhere and there is never a change, nor a new build, to report. It
		// never says the board is not live, so a page on the fake is always live.
		watch() {
			return () => {};
		}
	};
}

function load(storage: BoardStorage, today: IsoDate): Board {
	const saved = storage.getItem(storageKey);
	if (saved === null) {
		const tickets = seedTickets(today);
		const comments = seedComments(today);
		const board: Board = {
			tickets,
			generatedNumberNext: generatedNumberHighest(tickets) + 1,
			comments,
			commentNumberNext: commentNumberHighest(comments) + 1,
			decisions: [],
			decisionNumberNext: 1
		};
		storage.setItem(storageKey, JSON.stringify(board));
		return board;
	}
	let parsed: unknown;
	try {
		parsed = JSON.parse(saved);
	} catch {
		throw new UnreadableBoard('not JSON');
	}
	parsed = withColours(parsed);
	if (!isBoard(parsed)) throw new UnreadableBoard('not a board this code writes');
	const decisions = savedDecisions(parsed);
	if (decisions === null) throw new UnreadableBoard('not a board this code writes');
	return { ...parsed, ...decisions };
}

// Gives each saved ticket that has no colour field a null colour, so a board
// this browser kept before colours still loads. `isBoard` judges anything
// else.
function withColours(value: unknown): unknown {
	if (typeof value !== 'object' || value === null) return value;
	if (!('tickets' in value) || !Array.isArray(value.tickets)) return value;
	const tickets: unknown[] = value.tickets;
	const filled = tickets.map((ticket) =>
		typeof ticket === 'object' && ticket !== null && !('colour' in ticket)
			? { ...ticket, colour: null }
			: ticket
	);
	return { ...value, tickets: filled };
}

// Gives the saved decisions and the next decision number, or none for a board
// saved before decisions, or null when they are not ones this code writes:
// each well formed, on a ticket that is there or on the board, with unique
// IDs, and a next number above every one used.
function savedDecisions(
	board: Omit<Board, 'decisions' | 'decisionNumberNext'>
): Pick<Board, 'decisions' | 'decisionNumberNext'> | null {
	const value: object = board;
	if (!('decisions' in value)) return { decisions: [], decisionNumberNext: 1 };
	if (!Array.isArray(value.decisions)) return null;
	if (!('decisionNumberNext' in value)) return null;
	const next = value.decisionNumberNext;
	if (typeof next !== 'number' || !Number.isSafeInteger(next)) return null;
	const decisions: unknown[] = value.decisions;
	if (decisions.length > decisionsMax) return null;
	if (!decisions.every(isStoredDecision)) return null;
	if (new Set(decisions.map((decision) => decision.id)).size !== decisions.length) return null;
	const highest = Math.max(0, ...decisions.map((decision) => decisionNumber(decision.id)));
	if (next <= highest) return null;
	const onKnownTicketOrBoard = (decision: StoredDecision) =>
		decision.ticketId === null || board.tickets.some((ticket) => ticket.id === decision.ticketId);
	if (!decisions.every(onKnownTicketOrBoard)) return null;
	return { decisions, decisionNumberNext: next };
}

// Checks every ticket and how they nest against the contract, so a damaged save
// is reported here rather than breaking the page later.
function isBoard(value: unknown): value is Omit<Board, 'decisions' | 'decisionNumberNext'> {
	if (typeof value !== 'object' || value === null) return false;
	if (!('tickets' in value) || !Array.isArray(value.tickets)) return false;
	if (!('generatedNumberNext' in value)) return false;
	const next = value.generatedNumberNext;
	if (typeof next !== 'number' || !Number.isSafeInteger(next)) return false;
	const tickets: unknown[] = value.tickets;
	const commentCount =
		'comments' in value && Array.isArray(value.comments) ? value.comments.length : 0;
	if (!boardCountsFit(tickets.length, commentCount)) return false;
	if (!tickets.every(isTicket)) return false;
	if (new Set(tickets.map((ticket) => ticket.id)).size !== tickets.length) return false;
	if (next <= generatedNumberHighest(tickets)) return false;
	if (!hasComments(value, tickets)) return false;
	return tickets.every((ticket) => {
		if (ticket.parent === null) return true;
		// `trailTo` stops at the depth limit, so a trail that doesn't reach the
		// top level means a missing parent, a loop, or nesting too deep.
		return trailTo(tickets, ticket.id)[0]?.parent === null;
	});
}

// Checks the saved comments: each well formed, on a ticket that is there, with
// unique IDs, and a next number above every one used.
function hasComments(value: object, tickets: Ticket[]): boolean {
	if (!('comments' in value) || !Array.isArray(value.comments)) return false;
	if (!('commentNumberNext' in value)) return false;
	const next = value.commentNumberNext;
	if (typeof next !== 'number' || !Number.isSafeInteger(next)) return false;
	const comments: unknown[] = value.comments;
	if (!comments.every(isComment)) return false;
	if (new Set(comments.map((comment) => comment.id)).size !== comments.length) return false;
	if (next <= commentNumberHighest(comments)) return false;
	return comments.every((comment) => tickets.some((ticket) => ticket.id === comment.ticketId));
}

function commentNumberHighest(comments: TicketComment[]): number {
	return Math.max(0, ...comments.map((comment) => commentNumber(comment.id)));
}

function generatedNumberHighest(tickets: Ticket[]): number {
	return Math.max(0, ...tickets.map((ticket) => generatedNumber(ticket.id) ?? 0));
}

// The ticket with `id`, refusing an ID that is malformed or not on the board.
function findTicket(board: Board, id: string): Ticket {
	if (!isTicketId(id)) throw new ApiError('invalid_id');
	const ticket = board.tickets.find((candidate) => candidate.id === id);
	if (ticket === undefined) throw new ApiError('not_found');
	return ticket;
}

// Gives the decision with `id`, and refuses an ID that is malformed or not on the board.
function findDecision(board: Board, id: string): StoredDecision {
	if (!isDecisionId(id)) throw new ApiError('invalid_id');
	const decision = board.decisions.find((candidate) => candidate.id === id);
	if (decision === undefined) throw new ApiError('not_found');
	return decision;
}

// These are a decision's texts, trimmed as the API trims them: the question, its
// options, the agent's name and a note (empty for an asked decision).
interface DecisionTexts {
	question: string;
	options: DecisionOption[];
	name: string;
	note: string;
}

// A rule holds one text to clean: its value, its limit and whether it may be empty.
interface TextRule {
	text: string;
	charsMax: number;
	emptyAllowed: boolean;
}

// Trims each text as the API does, then refuses the first blank one, then the
// first over-long one: blank comes before too_long across all the texts.
function cleanTexts(rules: TextRule[]): string[] {
	const cleaned = rules.map((rule) => ({ ...rule, text: trimText(rule.text) }));
	if (cleaned.some((rule) => !rule.emptyAllowed && rule.text === '')) throw new ApiError('blank');
	if (cleaned.some((rule) => charCount(rule.text) > rule.charsMax)) throw new ApiError('too_long');
	return cleaned.map((rule) => rule.text);
}

// Cleans a decision's texts and `more` (a recorded decision's "Other" answer)
// in one pass, so a blank text anywhere comes before a long one anywhere.
function cleanDecisionTexts(
	question: string,
	options: DecisionOption[],
	name: string,
	note: string,
	more: TextRule[]
): DecisionTexts {
	const optionRules = options.flatMap((option) => [
		{ text: option.label, charsMax: optionLabelCharsMax, emptyAllowed: false },
		{ text: option.cost, charsMax: optionCostCharsMax, emptyAllowed: false }
	]);
	const [questionClean = '', nameClean = '', noteClean = '', ...rest] = cleanTexts([
		{ text: question, charsMax: questionCharsMax, emptyAllowed: false },
		{ text: name, charsMax: textCharsMax, emptyAllowed: false },
		{ text: note, charsMax: noteCharsMax, emptyAllowed: true },
		...optionRules,
		...more
	]);
	// The cleaned texts come back in the order the rules went in: the three
	// above, then each option's label and cost, then `more`.
	const optionTexts = rest.slice(0, optionRules.length);
	const optionsClean = options.map((option, index) => ({
		label: optionTexts[index * 2] ?? '',
		cost: optionTexts[index * 2 + 1] ?? '',
		recommended: option.recommended
	}));
	return { question: questionClean, options: optionsClean, name: nameClean, note: noteClean };
}

// Gives the rule for an answer's "Other" text, or none for an option.
function answerRules(answer: Answer): TextRule[] {
	return 'other' in answer
		? [{ text: answer.other, charsMax: answerCharsMax, emptyAllowed: false }]
		: [];
}

// Refuses options that are not a choice: `optionsMin` to `optionsMax` of them, exactly one
// recommended, no two labels the same after the trim (byte for byte).
function checkOptions(options: DecisionOption[]): void {
	const counted = options.length >= optionsMin && options.length <= optionsMax;
	const recommended = options.filter((option) => option.recommended).length === 1;
	const labels = new Set(options.map((option) => option.label)).size === options.length;
	if (!counted || !recommended || !labels) throw new ApiError('bad_options');
}

// Gives a copy of `answer` with an "Other" text trimmed, as the API keeps it.
function trimmedAnswer(answer: Answer): Answer {
	return 'option' in answer ? { option: answer.option } : { other: trimText(answer.other) };
}

// Says whether two cleaned answers are the same: the same option, or the same
// "Other" text.
function sameAnswer(first: Answer, second: Answer): boolean {
	if ('option' in first) return 'option' in second && first.option === second.option;
	return 'other' in second && first.other === second.other;
}

// Trims the text as the API does, then refuses blank or over-long text.
function cleanText(text: string): string {
	const trimmed = trimText(text);
	if (trimmed === '') throw new ApiError('blank');
	if (charCount(trimmed) > textCharsMax) throw new ApiError('too_long');
	return trimmed;
}

function requireString(value: unknown, name: string): void {
	if (typeof value !== 'string') throw new MalformedRequest(`${name} is not a string`);
}

function requireColumn(column: unknown): void {
	if (!columns.some((known) => known === column)) throw new MalformedRequest('unknown column');
}

function requireIndex(index: unknown): void {
	if (!Number.isSafeInteger(index)) throw new MalformedRequest('index is not a safe whole number');
}

// Fails a decision request no typed page could send.
function requireDecisionRequest(
	ticketId: unknown,
	question: unknown,
	options: unknown,
	name: unknown
): void {
	// A decision on the board has no ticket.
	if (ticketId !== null) requireString(ticketId, 'ticketId');
	requireString(question, 'question');
	requireString(name, 'name');
	if (!Array.isArray(options)) throw new MalformedRequest('options is not a list');
	const list: unknown[] = options;
	if (list.length > optionsSentMax) throw new MalformedRequest('too many options sent');
	for (const option of list) {
		if (typeof option !== 'object' || option === null) {
			throw new MalformedRequest('an option is not an object');
		}
		if (!('label' in option) || typeof option.label !== 'string') {
			throw new MalformedRequest('an option label is not a string');
		}
		if (!('cost' in option) || typeof option.cost !== 'string') {
			throw new MalformedRequest('an option cost is not a string');
		}
		if (!('recommended' in option) || typeof option.recommended !== 'boolean') {
			throw new MalformedRequest('an option recommended is not true or false');
		}
	}
}

// Fails an answer no typed page could send: one option by a safe whole number,
// or one "Other" text.
function requireAnswer(answer: unknown): void {
	if (typeof answer !== 'object' || answer === null || Object.keys(answer).length !== 1) {
		throw new MalformedRequest('answer is not an answer');
	}
	if ('option' in answer) {
		if (!Number.isSafeInteger(answer.option)) {
			throw new MalformedRequest('answer option is not a safe whole number');
		}
		return;
	}
	if (!('other' in answer) || typeof answer.other !== 'string') {
		throw new MalformedRequest('answer is not an option or an "Other" text');
	}
}

// A fresh copy holding only the two dates, so nothing the caller does to its
// own object afterwards (or a Svelte proxy) reaches the board.
function copySchedule(schedule: unknown): Schedule {
	if (schedule === null) return null;
	if (typeof schedule !== 'object') throw new MalformedRequest('schedule is not an object');
	if (!('start' in schedule) || typeof schedule.start !== 'string') {
		throw new MalformedRequest('schedule start is not a string');
	}
	if (!('due' in schedule) || typeof schedule.due !== 'string') {
		throw new MalformedRequest('schedule due is not a string');
	}
	return { start: schedule.start, due: schedule.due };
}

// The board-wide limits are far too large to fill a board in a test, so each
// is checked through a function of counts, which tests try at its edges.

// Gives whether a board holding `ticketCount` tickets takes no more.
export function ticketLimitReached(ticketCount: number): boolean {
	return ticketCount >= ticketsMax;
}

// Gives whether a board holding `boardCount` comments, `ticketCount` of them
// on the ticket being commented on, takes no more there.
export function commentLimitReached(boardCount: number, ticketCount: number): boolean {
	return boardCount >= commentsMax || ticketCount >= ticketCommentsMax;
}

// Gives whether a board holding `decisionCount` decisions, whose next decision
// would get `number`, takes no more.
export function decisionLimitReached(decisionCount: number, number: number): boolean {
	return decisionCount >= decisionsMax || number > generatedNumberMax;
}

// Gives whether a saved board's counts are within the limits.
export function boardCountsFit(ticketCount: number, commentCount: number): boolean {
	return ticketCount <= ticketsMax && commentCount <= commentsMax;
}
