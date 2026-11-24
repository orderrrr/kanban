import type { Api } from './api';
import { seedComments, seedTickets } from './seed';
import { childrenOf, familyOf, placeAt, trailTo } from './tickets';
import type {
	Column,
	ColumnPage,
	CommentPage,
	IsoDate,
	Level,
	LevelColumn,
	Schedule,
	Ticket,
	TicketCard,
	TicketComment
} from './types';
import {
	ApiError,
	charCount,
	columnPageCards,
	columns,
	commentPageComments,
	commentCharsMax,
	commentNumber,
	commentsMax,
	depthMax,
	descriptionCharsMax,
	generatedNumber,
	generatedNumberMax,
	isComment,
	isCommentId,
	isSchedule,
	isTicket,
	isTicketId,
	levelPageCards,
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

// What is saved: every ticket in board order, every comment oldest first, and
// the numbers the next generated ticket and comment IDs will get. The page
// never sees the numbers.
interface Board {
	tickets: Ticket[];
	generatedNumberNext: number;
	comments: TicketComment[];
	commentNumberNext: number;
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
// `now` gives the time a comment is written, as the server's clock would.
export function createFakeApi(storage: BoardStorage, today: IsoDate, now: () => Date): Api {
	let board = load(storage, today);

	// Every change makes a new board and saves it before keeping it, so a failed
	// save leaves the board as it was.
	function keep(next: Board): void {
		storage.setItem(storageKey, JSON.stringify(next));
		board = next;
	}

	// Replaces one ticket and gives back a copy of it.
	function update(id: string, change: (ticket: Ticket) => Ticket): Ticket {
		const updated = change(findTicket(board, id));
		const tickets = board.tickets.map((ticket) => (ticket.id === id ? updated : ticket));
		keep({ ...board, tickets });
		return structuredClone(updated);
	}

	return {
		async listTickets() {
			return structuredClone(board.tickets);
		},

		async getLevel(parent) {
			const levelColumns = (under: string | null): Record<Column, LevelColumn> => ({
				backlog: levelColumn(board, under, 'backlog'),
				todo: levelColumn(board, under, 'todo'),
				in_progress: levelColumn(board, under, 'in_progress'),
				done: levelColumn(board, under, 'done')
			});
			if (parent === null) {
				return { trail: [], parent: null, parentCommentCount: null, columns: levelColumns(null) };
			}
			requireString(parent, 'parent');
			const ticket = findTicket(board, parent);
			const family = familyOf(board.tickets, parent);
			const level: Level = {
				trail: trailTo(board.tickets, parent).map(({ id, name }) => ({ id, name })),
				parent: structuredClone(ticket),
				parentCommentCount: board.comments.filter((comment) => family.has(comment.ticketId)).length,
				columns: levelColumns(parent)
			};
			return level;
		},

		async listColumn(parent, column, after) {
			if (parent !== null) requireString(parent, 'parent');
			requireColumn(column);
			requireString(after, 'after');
			if (!/^(0|[1-9][0-9]*)$/.test(after))
				throw new MalformedRequest('not in the form of a cursor the fake gives');
			if (parent !== null) findTicket(board, parent);
			return columnPage(board, parent, column, Number(after), columnPageCards);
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
				description: ''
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
				comments: board.comments.filter((comment) => comment.ticketId !== id)
			});
		},

		async listAllComments() {
			return structuredClone(board.comments);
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

		// The fake keeps the board in this page alone, so nothing changes it
		// elsewhere and there is never a change to report.
		watch() {
			return () => {};
		}
	};
}

// One column of the level under `parent`: its count and its first page.
function levelColumn(board: Board, parent: string | null, column: Column): LevelColumn {
	const count = childrenOf(board.tickets, parent).filter(
		(ticket) => ticket.column === column
	).length;
	return { count, ...columnPage(board, parent, column, 0, levelPageCards) };
}

// Gives up to `size` cards of one column of the level under `parent`, from
// the `start`th on. The fake's cursor is the count of cards before the next page.
function columnPage(
	board: Board,
	parent: string | null,
	column: Column,
	start: number,
	size: number
): ColumnPage {
	const inColumn = childrenOf(board.tickets, parent).filter((ticket) => ticket.column === column);
	const cards = inColumn
		.slice(start, start + size)
		.map((ticket, index) => cardOf(board, ticket, start + index));
	const end = start + cards.length;
	return { cards, next: end < inColumn.length ? String(end) : null };
}

// The card of `ticket`, at `index` in its column. The fake's rank is that
// index as fixed-width digits, so ranks sort as the column does.
function cardOf(board: Board, ticket: Ticket, index: number): TicketCard {
	const under = childrenOf(board.tickets, ticket.id);
	const progress = { backlog: 0, todo: 0, in_progress: 0, done: 0 };
	for (const child of under) progress[child.column] += 1;
	return {
		id: ticket.id,
		name: ticket.name,
		column: ticket.column,
		schedule: structuredClone(ticket.schedule),
		parent: ticket.parent,
		progress,
		commentCount: board.comments.filter((comment) => comment.ticketId === ticket.id).length,
		rank: String(index).padStart(8, '0')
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
			commentNumberNext: commentNumberHighest(comments) + 1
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
	if (!isBoard(parsed)) throw new UnreadableBoard('not a board this code writes');
	return parsed;
}

// Checks every ticket and how they nest against the contract, so a damaged save
// is reported here rather than breaking the page later.
function isBoard(value: unknown): value is Board {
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

// Gives whether a saved board's counts are within the limits.
export function boardCountsFit(ticketCount: number, commentCount: number): boolean {
	return ticketCount <= ticketsMax && commentCount <= commentsMax;
}
