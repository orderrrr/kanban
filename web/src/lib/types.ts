// The board's data and its rules. These types are the API contract: the Zig
// `api` module returns exactly these shapes, and checks the same limits.

// The columns in board order: a ticket's stage. A ticket sits in one.
export const columns = ['backlog', 'todo', 'in_progress', 'done'] as const;
export type Column = (typeof columns)[number];

// What each column (each stage) is called on screen.
export const columnTitles: Record<Column, string> = {
	backlog: 'Backlog',
	todo: 'To do',
	in_progress: 'In progress',
	done: 'Done'
};

// A calendar date as `YYYY-MM-DD`. Strings in this form sort in date order, so
// dates compare with `<` without parsing.
export type IsoDate = string;

// A ticket is either scheduled with both dates or not scheduled at all, so it
// can never hold a start without a due date.
export type Schedule = { start: IsoDate; due: IsoDate } | null;

// Tickets nest: a sub-ticket names the ticket it sits under as its `parent`; a
// top-level ticket has none. Sub-tickets are whole tickets, with their own
// stage, dates and sub-tickets. The board is flat: every ticket at every level
// is one entry, so a move or a rename touches one ticket.
export interface Ticket {
	id: string;
	name: string;
	column: Column;
	schedule: Schedule;
	parent: string | null;
	// Plain text, line breaks kept; empty when there is none.
	description: string;
}

// A comment on a ticket: plain text, line breaks kept, and when it was
// written, as UTC in the form `Date.toISOString` gives. Its ID is "C-" and a
// number from one count across the board, never reused.
export interface TicketComment {
	id: string;
	ticketId: string;
	text: string;
	at: string;
}

// Lengths are counted in characters (Unicode code points, so "é" is one), which
// the Zig server counts the same way.
export const ticketsMax = 1_000_000; // on the whole board, at every level, one level included
// How deep tickets nest: a top-level ticket is at depth 1, its sub-tickets at 2.
export const depthMax = 32;
export const generatedNumberMax = 99_999_999; // the largest number in a `TL-` ID
// Ticket names: the API trims ASCII space, tab, carriage return and line feed
// from both ends (never other Unicode spaces, so Zig trims exactly the same),
// refuses blank text, then counts the trimmed text, which is what it stores.
export const textCharsMax = 32;
// A description is trimmed the same way but may be empty. Text boxes stop at
// these limits too, but `maxlength` counts UTF-16 units, so a box is never
// looser than the API, only sometimes stricter (with emoji); keep both.
export const descriptionCharsMax = 4000;
// A comment is trimmed the same way and may not be blank.
export const commentCharsMax = 2000;
export const commentsMax = 10_000_000; // on the whole board
// How many cards a level gives of each column at first.
export const levelPageCards = 50;
// How many cards each further page of a column gives.
export const columnPageCards = 100;
// How many comments each page of comments gives.
export const commentPageComments = 50;
export const ticketCommentsMax = 10_000; // on one ticket itself, not counting its sub-tickets'

// A refusal carries one of these codes; the list lets a client check an
// answer's code.
export const apiErrorCodes = [
	'invalid_id',
	'blank',
	'too_long',
	'bad_schedule',
	'bad_position',
	'has_sub_tickets',
	'ticket_limit',
	'depth_limit',
	'comment_limit',
	'not_found'
] as const;
export type ApiErrorCode = (typeof apiErrorCodes)[number];

// What the server sends for a refused request: 404 for `not_found`, 409 for
// `has_sub_tickets`, 422 for every other code. `http-api.ts` turns it
// into an `ApiError`.
//
// A malformed request is a fault in the client, not the user's input: an
// unknown column, a missing field, a wrong type, or an index that isn't a safe
// whole number (`Number.isSafeInteger`; the Zig server range-checks to match,
// since an `i64` parse alone would accept more). The server answers 400 with
// no body, and the page treats it like a server fault. `api.ts` gives where
// this comes in the error order.
export interface ApiErrorBody {
	code: ApiErrorCode;
}

// A request the board refuses. The page shows it to the user and carries on.
// Users never type an ID, so `invalid_id` and `bad_position` mean the page
// itself is wrong; the page also logs those.
export class ApiError extends Error {
	readonly code: ApiErrorCode;

	constructor(code: ApiErrorCode) {
		super(code);
		this.name = 'ApiError';
		this.code = code;
	}
}

// A ticket ID is generated: "TL-" and a number, without a leading zero, from
// one count across the board.
const generatedIdPattern = /^TL-[1-9][0-9]{0,7}$/;

export function isTicketId(id: string): boolean {
	return generatedIdPattern.test(id);
}

const commentIdPattern = /^C-[1-9][0-9]{0,7}$/;

export function isCommentId(id: string): boolean {
	return commentIdPattern.test(id);
}

// The number in a comment's ID.
export function commentNumber(id: string): number {
	return Number(id.slice(2));
}

// The number in a ticket ID, or null when `id` is not one.
export function generatedNumber(id: string): number | null {
	return generatedIdPattern.test(id) ? Number(id.slice(3)) : null;
}

export function isSchedule(schedule: Schedule): boolean {
	if (schedule === null) return true;
	return isIsoDate(schedule.start) && isIsoDate(schedule.due) && schedule.start <= schedule.due;
}

// A ticket in Done is never overdue: the board doesn't record when it finished.
// `today` is the viewer's local calendar date as `YYYY-MM-DD`: never a
// timestamp (which sorts after the bare date) and never the UTC date (a day
// behind in UTC+2 between midnight and 02:00).
export function isOverdue(ticket: Pick<Ticket, 'column' | 'schedule'>, today: IsoDate): boolean {
	if (ticket.column === 'done') return false;
	if (ticket.schedule === null) return false;
	return ticket.schedule.due < today;
}

export function charCount(text: string): number {
	return [...text].length;
}

function isIsoDate(date: string): boolean {
	if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return false;
	// Round-tripping through Date rejects dates such as 2026-02-30; a month
	// such as 13 gives an invalid Date, which `toISOString` would throw on.
	const parsed = new Date(`${date}T00:00:00Z`);
	if (Number.isNaN(parsed.getTime())) return false;
	return parsed.toISOString().startsWith(date);
}

// The checks below say whether a value from outside the page (a saved board,
// a server's answer) is a ticket or a comment as the API would give it.

export function isTicket(value: unknown): value is Ticket {
	if (typeof value !== 'object' || value === null) return false;
	if (!('id' in value) || typeof value.id !== 'string' || !isTicketId(value.id)) return false;
	if (!('name' in value) || typeof value.name !== 'string' || !isCleanName(value.name))
		return false;
	if (!('column' in value) || !columns.some((column) => column === value.column)) return false;
	if (!('schedule' in value) || !isWellFormedSchedule(value.schedule)) return false;
	if (!('parent' in value)) return false;
	if (value.parent !== null && (typeof value.parent !== 'string' || !isTicketId(value.parent))) {
		return false;
	}
	if (!('description' in value) || typeof value.description !== 'string') return false;
	const description = value.description;
	return trimText(description) === description && charCount(description) <= descriptionCharsMax;
}

export function isComment(value: unknown): value is TicketComment {
	if (typeof value !== 'object' || value === null) return false;
	if (!('id' in value) || typeof value.id !== 'string' || !isCommentId(value.id)) return false;
	if (!('ticketId' in value) || typeof value.ticketId !== 'string' || !isTicketId(value.ticketId))
		return false;
	if (!('text' in value) || typeof value.text !== 'string') return false;
	const text = value.text;
	if (trimText(text) !== text || text === '' || charCount(text) > commentCharsMax) return false;
	if (!('at' in value) || typeof value.at !== 'string') return false;
	const at = new Date(value.at);
	return !Number.isNaN(at.getTime()) && at.toISOString() === value.at;
}

// How many tickets below a ticket, at any depth, are in each stage. The
// ticket itself is not counted.
export type Progress = Record<Column, number>;

// The level reads' shapes: the page reads one level at a time, a page of
// cards per column, so it never holds the whole board.

// A ticket as a card on a level: the ticket without its description, with
// its progress, how many comments it has itself, and its place in its column
// as an opaque key.
export type TicketCard = Omit<Ticket, 'description'> & {
	progress: Progress;
	commentCount: number;
	rank: string;
};

// One step of a level's trail: a ticket on the way down from the top.
export interface TrailStep {
	id: string;
	name: string;
}

// One level: the top level (no trail, no parent) or the sub-tickets of one
// ticket. The trail runs from the top down to the parent. A ticket's level
// also gives how many comments are on the parent and every ticket below it,
// and how many tickets below the parent, at any depth, are in each stage.
export type Level = LevelHead & { columns: Record<Column, LevelColumn> };

// A level's head: the top level has no trail, no parent, no comment count and
// no progress; a ticket's level has all four.
export type LevelHead =
	| { trail: []; parent: null; parentCommentCount: null; parentProgress: null }
	| {
			trail: TrailStep[];
			parent: Ticket;
			parentCommentCount: number;
			parentProgress: Progress;
	  };

// A page of one column's cards, and the cursor for the next page, or null at
// the column's end.
export interface ColumnPage {
	cards: TicketCard[];
	next: string | null;
}

// One column of a level: how many tickets it holds, and its first page.
export interface LevelColumn extends ColumnPage {
	count: number;
}

// A comment in a page of comments, with the name of the ticket it is on, as a
// page covers a ticket and every ticket under it.
export interface PagedComment extends TicketComment {
	ticketName: string;
}

// A page of comments, newest first. `next` is the last comment's ID, for the
// page after it, or null at the end.
export interface CommentPage {
	comments: PagedComment[];
	next: string | null;
}

export function isTicketCard(value: unknown): value is TicketCard {
	if (typeof value !== 'object' || value === null) return false;
	if ('description' in value) return false;
	if (!('progress' in value) || !isProgress(value.progress)) return false;
	if (!('commentCount' in value) || !isCount(value.commentCount)) return false;
	if (!('rank' in value) || typeof value.rank !== 'string' || value.rank === '') return false;
	return isTicket({ ...value, description: '' });
}

export function isLevel(value: unknown): value is Level {
	if (typeof value !== 'object' || value === null) return false;
	if (!('trail' in value) || !Array.isArray(value.trail)) return false;
	const trail: unknown[] = value.trail;
	if (!trail.every(isTrailStep)) return false;
	if (!('parent' in value) || !('parentCommentCount' in value) || !('parentProgress' in value)) {
		return false;
	}
	const parent = value.parent;
	const count = value.parentCommentCount;
	const progress = value.parentProgress;
	if (parent === null) {
		if (trail.length > 0 || count !== null || progress !== null) return false;
	} else {
		if (!isTicket(parent) || !isCount(count) || !isProgress(progress)) return false;
		if (trail.at(-1)?.id !== parent.id) return false;
	}
	if (!('columns' in value) || typeof value.columns !== 'object' || value.columns === null) {
		return false;
	}
	const levelColumns = value.columns;
	const parentId = parent === null ? null : parent.id;
	const checked: { column: Column; levelColumn: LevelColumn }[] = [];
	for (const column of columns) {
		const levelColumn: unknown = column in levelColumns ? Reflect.get(levelColumns, column) : null;
		if (!isLevelColumn(levelColumn, column, parentId)) return false;
		checked.push({ column, levelColumn });
	}
	if (progress === null) return true;
	// The tickets below the parent include its sub-tickets and the tickets below
	// each loaded card. Those sets do not overlap, so their sum is a lower bound.
	const cards = checked.flatMap(({ levelColumn }) => levelColumn.cards);
	return checked.every(({ column, levelColumn }) => {
		const below = cards.reduce((sum, card) => sum + card.progress[column], 0);
		return progress[column] >= levelColumn.count + below;
	});
}

export function isColumnPage(value: unknown): value is ColumnPage {
	if (typeof value !== 'object' || value === null) return false;
	if (!('cards' in value) || !Array.isArray(value.cards)) return false;
	const cards: unknown[] = value.cards;
	if (!cards.every(isTicketCard)) return false;
	return 'next' in value && isCursor(value.next);
}

export function isCommentPage(value: unknown): value is CommentPage {
	if (typeof value !== 'object' || value === null) return false;
	if (!('comments' in value) || !Array.isArray(value.comments)) return false;
	const comments: unknown[] = value.comments;
	if (!comments.every(isPagedComment)) return false;
	if (!('next' in value)) return false;
	// The cursor is the last comment's ID, so the next page starts after it.
	return value.next === null || value.next === comments.at(-1)?.id;
}

function isPagedComment(value: unknown): value is PagedComment {
	if (!isComment(value)) return false;
	if (!('ticketName' in value) || typeof value.ticketName !== 'string') return false;
	return isCleanName(value.ticketName);
}

function isTrailStep(value: unknown): value is TrailStep {
	if (typeof value !== 'object' || value === null) return false;
	if (!('id' in value) || typeof value.id !== 'string' || !isTicketId(value.id)) return false;
	return 'name' in value && typeof value.name === 'string' && isCleanName(value.name);
}

// A column of a level whose parent is `parentId`: a page of cards, each under
// that parent and in this column, and a count that covers at least those cards.
function isLevelColumn(
	value: unknown,
	column: Column,
	parentId: string | null
): value is LevelColumn {
	if (!isColumnPage(value)) return false;
	if (!('count' in value) || !isCount(value.count)) return false;
	if (value.cards.length > value.count) return false;
	return value.cards.every((card) => cardFits(card, column, parentId));
}

// Gives the progress of a ticket with no sub-tickets: none in any stage.
export function noProgress(): Progress {
	return { backlog: 0, todo: 0, in_progress: 0, done: 0 };
}

// It is true when `card` belongs in `column` of the level under `parentId`.
export function cardFits(card: TicketCard, column: Column, parentId: string | null): boolean {
	return card.column === column && card.parent === parentId;
}

function isProgress(value: unknown): value is Progress {
	if (typeof value !== 'object' || value === null) return false;
	return columns.every((column) => column in value && isCount(Reflect.get(value, column)));
}

function isCount(value: unknown): value is number {
	return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0;
}

// A column cursor: opaque text, or null at the column's end.
function isCursor(value: unknown): value is string | null {
	return value === null || (typeof value === 'string' && value !== '');
}

// Trims ASCII space, tab, carriage return and line feed, never other Unicode
// spaces, as the API trims text.
export function trimText(text: string): string {
	return text.replace(/^[ \t\r\n]+|[ \t\r\n]+$/g, '');
}

// A name as the API stores it: already trimmed, not blank, not too long.
function isCleanName(text: string): boolean {
	return trimText(text) === text && text !== '' && charCount(text) <= textCharsMax;
}

// A schedule given as an unknown value: null, or two dates `isSchedule` takes.
function isWellFormedSchedule(value: unknown): value is Schedule {
	if (value === null) return true;
	if (typeof value !== 'object') return false;
	if (!('start' in value) || typeof value.start !== 'string') return false;
	if (!('due' in value) || typeof value.due !== 'string') return false;
	return isSchedule({ start: value.start, due: value.due });
}
