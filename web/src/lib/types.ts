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
	// The ticket's own colour, which tints its card, or null for none.
	colour: TicketColour | null;
}

// A ticket's own colour, which tints its card, so it stands out on the board.
export const ticketColours = ['red', 'orange', 'yellow', 'green', 'blue', 'purple'] as const;
export type TicketColour = (typeof ticketColours)[number];

export function isTicketColour(value: unknown): value is TicketColour {
	return ticketColours.some((colour) => colour === value);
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
export const generatedNumberMax = 99_999_999; // the largest number in a `TL-`, `C-` or `D-` ID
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
// The most cards one read of a column's first cards gives (`listColumnFirst`),
// so the board page reads a deep column again in one request.
export const columnFirstCardsMax = 20 * columnPageCards;
// How many comments each page of comments gives.
export const commentPageComments = 50;
export const ticketCommentsMax = 10_000; // on one ticket itself, not counting its sub-tickets'
// A decision's texts are trimmed as a name is. A question, an option's label
// and its cost may not be blank; a note may be empty. An agent's name follows
// the ticket name rules, `textCharsMax` included.
export const questionCharsMax = 500;
export const optionLabelCharsMax = 100;
export const optionCostCharsMax = 200;
// These limits apply to an "Other" answer and to a note on a decided decision.
export const answerCharsMax = 2000;
export const noteCharsMax = 2000;
// A decision offers a choice: at least two options, at most six.
export const optionsMin = 2;
export const optionsMax = 6;
// A request may send at most this many options: well past `optionsMax`, so a
// few too many is the `bad_options` refusal, and more is a malformed request.
export const optionsSentMax = 32;
export const decisionsMax = 1_000_000; // on the whole board
// Each page of a pane's tab gives this many decisions. A decision is large on
// the server (its options in fixed buffers), so a page holds fewer than a page
// of comments.
export const decisionPageDecisions = 20;
// A search query is trimmed as a name is. The search index matches by three
// characters at a time, so a shorter query finds nothing (and is not an
// error); one over `searchQueryCharsMax` is `too_long`.
export const searchQueryCharsMin = 3;
export const searchQueryCharsMax = 100;
// A search gives at most this many results, the best first.
export const searchResultsMax = 50;
// A search reads at most this many rows of the index, over both its passes
// (exact, then fuzzy), the newest first. A common part of a word could
// otherwise make one search read most of a full board's rows; with the cap
// it reads fewer, and may miss older matches.
export const searchRowsMax = 100_000;
// A description or comment match shows this much of the text at most,
// starting this many characters before its first mark where it can.
export const snippetCharsMax = 160;
export const snippetLeadChars = 40;
// A word of the query this long or longer also matches with one character
// missing; one of the longer length also with one character wrong. Shorter
// words are not forgiven, as the index could not find them without reading
// every row.
export const missingCharWordCharsMin = 5;
export const wrongCharWordCharsMin = 6;

// A refusal carries one of these codes; the list lets a client check an
// answer's code.
// It is in the error order (see `api.ts`), as the server's own list is.
export const apiErrorCodes = [
	'invalid_id',
	'not_found',
	'blank',
	'too_long',
	'bad_schedule',
	'bad_position',
	'bad_options',
	'bad_answer',
	'bad_colour',
	'has_sub_tickets',
	'already_decided',
	'ticket_limit',
	'depth_limit',
	'comment_limit',
	'decision_limit'
] as const;
export type ApiErrorCode = (typeof apiErrorCodes)[number];

// What the server sends for a refused request: 404 for `not_found`, 409 for
// `has_sub_tickets` and `already_decided`, 422 for every other code. `http-api.ts` turns it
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

// A decision's ID is "D-" and a number from one count across the board.
const decisionIdPattern = /^D-[1-9][0-9]{0,7}$/;

export function isDecisionId(id: string): boolean {
	return decisionIdPattern.test(id);
}

// Gives the number in a decision's ID.
export function decisionNumber(id: string): number {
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
	if (!('column' in value) || !isColumn(value.column)) return false;
	if (!('schedule' in value) || !isWellFormedSchedule(value.schedule)) return false;
	if (!('parent' in value)) return false;
	if (value.parent !== null && (typeof value.parent !== 'string' || !isTicketId(value.parent))) {
		return false;
	}
	if (!('colour' in value) || (value.colour !== null && !isTicketColour(value.colour)))
		return false;
	if (!('description' in value) || typeof value.description !== 'string') return false;
	const description = value.description;
	return trimText(description) === description && charCount(description) <= descriptionCharsMax;
}

export function isComment(value: unknown): value is TicketComment {
	if (typeof value !== 'object' || value === null) return false;
	if (!('id' in value) || typeof value.id !== 'string' || !isCommentId(value.id)) return false;
	if (!('ticketId' in value) || typeof value.ticketId !== 'string' || !isTicketId(value.ticketId))
		return false;
	if (!('text' in value) || !isCleanText(value.text, commentCharsMax)) return false;
	return 'at' in value && isTime(value.at);
}

// A search result: a ticket, and its best match. Marks are the matched parts,
// as [start, end) offsets in characters, in order and not overlapping (one
// may end where the next starts).
export interface SearchResult {
	ticketId: string;
	ticketName: string;
	column: Column;
	match: SearchMatch;
}

export type Mark = [start: number, end: number];

// Where a result matched: its name or ID (marked in `ticketName` or
// `ticketId`), or a part of its description or of one of its comments.
export type SearchMatch =
	| { in: 'name'; marks: Mark[] }
	| { in: 'id'; marks: Mark[] }
	| { in: 'description'; text: string; marks: Mark[] }
	| { in: 'comment'; text: string; marks: Mark[]; commentId: string; at: string };

// A search's results, the best first, one for each ticket at most. `capped`
// says the search stopped early, at `searchRowsMax` rows of the index with
// more to read or at the server's time limit, so older matches may be missing.
export interface SearchPage {
	results: SearchResult[];
	capped: boolean;
}

// A decision is a question an agent asks on a ticket, or on the board itself,
// for the operator to decide. Its options are fixed when it is asked; exactly
// one is recommended. On the board, its ticket's ID and name are both null.
export type Decision = StoredDecision &
	({ ticketId: string; ticketName: string } | { ticketId: null; ticketName: null });

// An option is one choice a decision offers, with what it costs in one line.
export interface DecisionOption {
	label: string;
	cost: string;
	recommended: boolean;
}

// This is a decision as a store keeps it: its ticket's name is read when it is
// given. `ticketId` is null for a decision on the board.
export interface StoredDecision {
	id: string;
	ticketId: string | null;
	question: string;
	options: DecisionOption[];
	askedBy: string;
	// This is when the agent asked it, as UTC in the form `Date.toISOString` gives.
	askedAt: string;
	state: DecisionState;
}

// A decision is open, or decided with one answer: who decided, when, and a
// note, which may be empty.
export type DecisionState =
	| { open: true }
	| { open: false; answer: Answer; decidedBy: DecidedBy; decidedAt: string; note: string };

// An answer is one of the options, by its place from 0, or a written "Other"
// answer.
export type Answer = { option: number } | { other: string };

// The page decides as the operator; an agent records its own decisions by name.
export type DecidedBy = { operator: true } | { agent: string };

// A decision pane has two tabs: the open decisions and the decided ones.
export const decisionTabs = ['open', 'decided'] as const;
export type DecisionTab = (typeof decisionTabs)[number];

// These counts give how many decisions are open and how many are decided, on
// a ticket and every ticket below it, or on the whole board.
export interface DecisionCounts {
	open: number;
	decided: number;
}

// A page holds one tab's decisions: open ones oldest first, decided ones
// newest first. `next` is the last decision's ID, for the page after it, or null at
// the end. `counts` are the scope's totals, for the tabs.
export interface DecisionPage {
	decisions: Decision[];
	next: string | null;
	counts: DecisionCounts;
}

// Gives the code the API would refuse `answer` with, for a decision of
// `optionCount` options, or null when the API would take it. An "Other" answer is trimmed first.
export function answerRefusal(answer: Answer, optionCount: number): ApiErrorCode | null {
	if ('option' in answer) {
		return isCount(answer.option) && answer.option < optionCount ? null : 'bad_answer';
	}
	const text = trimText(answer.other);
	if (text === '') return 'blank';
	if (charCount(text) > answerCharsMax) return 'too_long';
	return null;
}

// How many tickets below a ticket, at any depth, are in each stage. The
// ticket itself is not counted.
export type Progress = Record<Column, number>;

// The level reads' shapes: the page reads one level at a time, a page of
// cards per column, so it never holds the whole board.

// A ticket as a card on a level: the ticket without its description, with
// its progress, how many comments are on it and on every ticket below it, and
// its place in its column as an opaque key.
export type TicketCard = Omit<Ticket, 'description'> & {
	progress: Progress;
	commentCount: number;
	// This is how many open decisions are on the ticket and every ticket below it.
	openDecisions: number;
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
// no progress; a ticket's level has all four. Every level gives the open and
// decided decisions on its scope: the parent and every ticket below it, or the
// whole board at the top.
export type LevelHead = (
	| { trail: []; parent: null; parentCommentCount: null; parentProgress: null }
	| {
			trail: TrailStep[];
			parent: Ticket;
			parentCommentCount: number;
			parentProgress: Progress;
	  }
) & { decisions: DecisionCounts };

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
	if (!('openDecisions' in value) || !isCount(value.openDecisions)) return false;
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
	if (!('decisions' in value) || !isDecisionCounts(value.decisions)) return false;
	const openDecisions = value.decisions.open;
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
	const cards = checked.flatMap(({ levelColumn }) => levelColumn.cards);
	// Each card's open decisions are in its level's scope too, and two cards'
	// tickets do not overlap, so together they are at most the level's.
	const cardsOpen = cards.reduce((sum, card) => sum + card.openDecisions, 0);
	if (cardsOpen > openDecisions) return false;
	// Under a parent, the cards' comments are in the parent's count too, with
	// the parent's own, and two cards' tickets do not overlap, so together they
	// are at most that count.
	if (typeof count === 'number') {
		const cardsComments = cards.reduce((sum, card) => sum + card.commentCount, 0);
		if (cardsComments > count) return false;
	}
	if (progress === null) return true;
	// The tickets below the parent include its sub-tickets and the tickets below
	// each loaded card. Those sets do not overlap, so their sum is a lower bound.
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

export function isDecision(value: unknown): value is Decision {
	if (!isStoredDecision(value)) return false;
	if (!('ticketName' in value)) return false;
	// A decision on the board has no ticket, so no ticket name.
	if (value.ticketId === null) return value.ticketName === null;
	return isCleanName(value.ticketName);
}

// Says whether `value` is a decision without its ticket's name, as a store
// keeps it: the name is read from the ticket when the decision is given.
export function isStoredDecision(value: unknown): value is StoredDecision {
	if (typeof value !== 'object' || value === null) return false;
	if (!('id' in value) || typeof value.id !== 'string' || !isDecisionId(value.id)) return false;
	if (!('ticketId' in value) || !isDecisionTicketId(value.ticketId)) return false;
	if (!('question' in value) || !isCleanText(value.question, questionCharsMax)) return false;
	if (!('options' in value) || !isOptions(value.options)) return false;
	if (!('askedBy' in value) || !isCleanName(value.askedBy)) return false;
	if (!('askedAt' in value) || !isTime(value.askedAt)) return false;
	return 'state' in value && isDecisionState(value.state, value.options.length);
}

// Says whether `value` is a decision's ticket ID: a ticket's ID, or null for
// a decision on the board.
function isDecisionTicketId(value: unknown): value is string | null {
	return value === null || (typeof value === 'string' && isTicketId(value));
}

export function isDecisionPage(value: unknown): value is DecisionPage {
	if (typeof value !== 'object' || value === null) return false;
	if (!('decisions' in value) || !Array.isArray(value.decisions)) return false;
	const decisions: unknown[] = value.decisions;
	if (!decisions.every(isDecision)) return false;
	if (!('counts' in value) || !isDecisionCounts(value.counts)) return false;
	// `next` is the last decision's ID, or null at the end.
	return 'next' in value && (value.next === null || value.next === decisions.at(-1)?.id);
}

function isDecisionCounts(value: unknown): value is DecisionCounts {
	if (typeof value !== 'object' || value === null) return false;
	if (!('open' in value) || !isCount(value.open)) return false;
	return 'decided' in value && isCount(value.decided);
}

// Says whether `value` is a decision's options: `optionsMin` to `optionsMax`, exactly one
// recommended, no two with one label.
function isOptions(value: unknown): value is DecisionOption[] {
	if (!Array.isArray(value)) return false;
	const options: unknown[] = value;
	if (options.length < optionsMin || options.length > optionsMax) return false;
	if (!options.every(isOption)) return false;
	if (options.filter((option) => option.recommended).length !== 1) return false;
	return new Set(options.map((option) => option.label)).size === options.length;
}

function isOption(value: unknown): value is DecisionOption {
	if (typeof value !== 'object' || value === null) return false;
	if (!('label' in value) || !isCleanText(value.label, optionLabelCharsMax)) return false;
	if (!('cost' in value) || !isCleanText(value.cost, optionCostCharsMax)) return false;
	return 'recommended' in value && typeof value.recommended === 'boolean';
}

function isDecisionState(value: unknown, optionCount: number): value is DecisionState {
	if (typeof value !== 'object' || value === null) return false;
	if (!('open' in value)) return false;
	if (value.open === true) return Object.keys(value).length === 1;
	if (value.open !== false) return false;
	if (!('answer' in value) || !isAnswer(value.answer, optionCount)) return false;
	if (!('decidedBy' in value) || !isDecidedBy(value.decidedBy)) return false;
	if (!('decidedAt' in value) || !isTime(value.decidedAt)) return false;
	// A note may be empty.
	return 'note' in value && (value.note === '' || isCleanText(value.note, noteCharsMax));
}

// Says whether `value` is an answer as the API stores it: an option the
// decision has, or a clean "Other" text.
function isAnswer(value: unknown, optionCount: number): value is Answer {
	if (typeof value !== 'object' || value === null) return false;
	if (Object.keys(value).length !== 1) return false;
	if ('option' in value) {
		return isCount(value.option) && answerRefusal({ option: value.option }, optionCount) === null;
	}
	return 'other' in value && isCleanText(value.other, answerCharsMax);
}

function isDecidedBy(value: unknown): value is DecidedBy {
	if (typeof value !== 'object' || value === null) return false;
	if (Object.keys(value).length !== 1) return false;
	if ('operator' in value) return value.operator === true;
	return 'agent' in value && isCleanName(value.agent);
}

export function isSearchPage(value: unknown): value is SearchPage {
	if (typeof value !== 'object' || value === null) return false;
	if (!('results' in value) || !Array.isArray(value.results)) return false;
	const results: unknown[] = value.results;
	if (results.length > searchResultsMax || !results.every(isSearchResult)) return false;
	if (new Set(results.map((result) => result.ticketId)).size !== results.length) return false;
	return 'capped' in value && typeof value.capped === 'boolean';
}

function isSearchResult(value: unknown): value is SearchResult {
	if (typeof value !== 'object' || value === null) return false;
	if (!('ticketId' in value) || typeof value.ticketId !== 'string' || !isTicketId(value.ticketId))
		return false;
	if (!('ticketName' in value) || !isCleanName(value.ticketName)) return false;
	if (!('column' in value) || !isColumn(value.column)) return false;
	return 'match' in value && isSearchMatch(value.match, value.ticketId, value.ticketName);
}

// Says whether `value` is a match on the ticket `ticketId` named `ticketName`:
// a name or ID match marks that text, a description or comment match its own.
function isSearchMatch(value: unknown, ticketId: string, ticketName: string): value is SearchMatch {
	if (typeof value !== 'object' || value === null) return false;
	if (!('in' in value) || !('marks' in value)) return false;
	if (value.in === 'name') return isMarks(value.marks, ticketName);
	if (value.in === 'id') return isMarks(value.marks, ticketId);
	if (value.in !== 'description' && value.in !== 'comment') return false;
	if (!('text' in value) || typeof value.text !== 'string') return false;
	if (value.text === '' || charCount(value.text) > snippetCharsMax) return false;
	if (!isMarks(value.marks, value.text)) return false;
	if (value.in === 'description') return true;
	if (!('commentId' in value) || typeof value.commentId !== 'string') return false;
	return isCommentId(value.commentId) && 'at' in value && isTime(value.at);
}

// Says whether `value` is one or more marks within `text`, in order and not
// overlapping.
function isMarks(value: unknown, text: string): value is Mark[] {
	if (!Array.isArray(value) || value.length === 0) return false;
	const marks: unknown[] = value;
	const length = charCount(text);
	let previousEnd = 0;
	for (const mark of marks) {
		if (!Array.isArray(mark) || mark.length !== 2) return false;
		const [start, end]: unknown[] = mark;
		if (!isCount(start) || !isCount(end)) return false;
		if (start < previousEnd || end <= start || end > length) return false;
		previousEnd = end;
	}
	return true;
}

function isColumn(value: unknown): value is Column {
	return columns.some((column) => column === value);
}

// Says whether `value` is a time as UTC in the form `Date.toISOString` gives.
function isTime(value: unknown): value is string {
	if (typeof value !== 'string') return false;
	const at = new Date(value);
	return !Number.isNaN(at.getTime()) && at.toISOString() === value;
}

// Says whether `value` is text as the API stores it: already trimmed, not
// blank, not past `max`.
function isCleanText(value: unknown, max: number): value is string {
	if (typeof value !== 'string') return false;
	return trimText(value) === value && value !== '' && charCount(value) <= max;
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

// Says whether `text` is a name as the API stores it: already trimmed, not
// blank, not too long.
function isCleanName(value: unknown): value is string {
	return isCleanText(value, textCharsMax);
}

// A schedule given as an unknown value: null, or two dates `isSchedule` takes.
function isWellFormedSchedule(value: unknown): value is Schedule {
	if (value === null) return true;
	if (typeof value !== 'object') return false;
	if (!('start' in value) || typeof value.start !== 'string') return false;
	if (!('due' in value) || typeof value.due !== 'string') return false;
	return isSchedule({ start: value.start, due: value.due });
}
