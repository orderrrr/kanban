import type {
	Answer,
	Decision,
	DecisionOption,
	DecisionPage,
	DecisionTab,
	Column,
	ColumnPage,
	CommentPage,
	Level,
	Schedule,
	SearchPage,
	Ticket,
	TicketColour,
	TicketComment
} from './types';

// The only way the page reads or changes board data. Every change returns the
// whole updated ticket (removal returns nothing), so a component replaces its
// copy in one step and never patches part of it. A refused request rejects
// with an `ApiError`. Anything else, such as a lost connection or a server
// fault, rejects with another error and is not the user's input.
//
// A malformed request (see `ApiErrorBody`) fails before any rule below, with
// another error, not an `ApiError`, because the request is read before the
// rules run. Otherwise, when a request breaks several rules, the first in this
// order wins, here and in the Zig server alike: `invalid_id`, `not_found`,
// `blank`, `too_long`, `bad_schedule`, `bad_position`, `bad_options`,
// `bad_answer`, `bad_colour`, `has_sub_tickets`, `already_decided`,
// `ticket_limit`, `depth_limit`, `comment_limit`, `decision_limit`
// (`apiErrorCodes` lists them so). IDs are checked first (well formed, and
// existing where the call needs it); then the text, the schedule, the position, a decision's options and its
// answer, and a colour; then the state of what is changed; then the limits.
export interface Api {
	// Returns one level: the top level (`parent` null) or the sub-tickets of
	// `parent`. Each column gives its count and its first `levelPageCards`
	// cards in board order, with a cursor for the rest, or null when there are
	// no more.
	getLevel(parent: string | null): Promise<Level>;
	// Returns the next `columnPageCards` cards of one column of a level, after
	// the cursor a level or an earlier page gave, with the cursor for the
	// page after it, or null at the column's end. A cursor that is not in the
	// form the API gives is a malformed request.
	listColumn(parent: string | null, column: Column, after: string): Promise<ColumnPage>;
	// Returns the first `count` cards of one column of a level, or all of
	// them when it holds fewer, in board order, with the cursor after the last
	// card given, or null at the column's end. It needs no cursor, so it can
	// go beside `getLevel`. A count that is not a whole number from 1 to
	// `columnFirstCardsMax` is a malformed request.
	listColumnFirst(parent: string | null, column: Column, count: number): Promise<ColumnPage>;

	// A new ticket goes to the end of Backlog under `parent` (null for the top
	// level), with no sub-tickets and no description. It gets the next `TL-`
	// ID. Numbers are never reused, even after a ticket is removed; the API
	// keeps the next one itself and never sends it. Once they run out
	// (`generatedNumberMax`), a new ticket is `ticket_limit`.
	createTicket(name: string, schedule: Schedule, parent: string | null): Promise<Ticket>;
	renameTicket(id: string, name: string): Promise<Ticket>;
	setSchedule(id: string, schedule: Schedule): Promise<Ticket>;
	// Replaces the description. An empty one (after trimming) clears it; one
	// over `descriptionCharsMax` is `too_long`.
	setDescription(id: string, description: string): Promise<Ticket>;
	// Gives the ticket a colour, which tints its card, or none (null). A
	// name that is not one of `ticketColours` is `bad_colour`.
	setColour(id: string, colour: TicketColour | null): Promise<Ticket>;
	// Puts the ticket at `index` in `column` among the tickets under the same
	// parent, counted as if it were already taken out of its current place: 0
	// is the top, and the column's length (without it) is the bottom. A safe
	// whole number outside that range is `bad_position`; any other index is a
	// malformed request. Sends the wanted column rather than a step, so a
	// repeated request (a double click, a retry) changes nothing.
	moveTicket(id: string, column: Column, index: number): Promise<Ticket>;
	// Removes a ticket that has no sub-tickets; one that has is
	// `has_sub_tickets`.
	removeTicket(id: string): Promise<void>;

	// Returns the comments on the ticket and on every ticket under it, newest
	// first, `commentPageComments` at a time, each with its ticket's name.
	// `before` is null for the first page, or the `next` an earlier page gave:
	// the page holds the comments before that one. A `before` that is not a
	// comment ID is a malformed request.
	listComments(ticketId: string, before: string | null): Promise<CommentPage>;
	// Adds a comment to a ticket, stamped with the time the API received it.
	// Comments are not edited, only added and removed; removing a ticket
	// removes its comments.
	addComment(ticketId: string, text: string): Promise<TicketComment>;
	removeComment(id: string): Promise<void>;

	// Asks the operator a question on the ticket `ticketId`, or on the board
	// itself when it is null, as the agent `askedBy`. The decision starts open,
	// stamped with the time the API received it, and gets the next `D-` ID. Its
	// options are fixed from then on. A decision on the board is in the whole
	// board's decisions only, in no ticket's.
	askDecision(
		ticketId: string | null,
		question: string,
		options: DecisionOption[],
		askedBy: string
	): Promise<Decision>;
	// Records a decision the agent `agent` made itself, on the ticket
	// `ticketId` or on the board when it is null: a new decision that starts
	// decided with `answer` and `note` (which may be empty).
	recordDecision(
		ticketId: string | null,
		question: string,
		options: DecisionOption[],
		agent: string,
		answer: Answer,
		note: string
	): Promise<Decision>;
	// Returns the open or the decided decisions on the ticket `scope` and every
	// ticket below it (the whole board when `scope` is null),
	// `decisionPageDecisions` at a time, each with its ticket's name (null on
	// the board): open ones
	// oldest first, decided ones newest first, both by decision number, so a
	// cursor orders the decisions after it. `after` is null for the first
	// page, or the `next` an earlier page gave. A page also gives the scope's
	// counts. An `after` that is not a decision ID is a malformed request.
	listDecisions(
		scope: string | null,
		tab: DecisionTab,
		after: string | null
	): Promise<DecisionPage>;
	// Decides an open decision as the operator. The same answer again changes
	// nothing; another answer on a decided decision is `already_decided`.
	decide(id: string, answer: Answer): Promise<Decision>;
	// Opens a decided decision again, whoever decided it: its answer, who and
	// note are cleared. An open decision stays as it is.
	reopen(id: string): Promise<Decision>;

	// Searches the names, IDs, descriptions and comments of every ticket, by
	// the search rules: each ticket at most once, by its best match, the best
	// first, `searchResultsMax` at most. A query under `searchQueryCharsMin`
	// characters, or with no word that long, finds nothing; one over
	// `searchQueryCharsMax` is `too_long`.
	searchTickets(query: string): Promise<SearchPage>;

	// Calls `onChange` whenever the board may have changed, by this page or
	// any other client, so the page can read it again; the call carries no
	// data. Calls `onNewVersion` when the server serves a build of the page
	// other than the one running, so an old tab can load the new one. Calls
	// `onLive` with whether the board is live: true when the page hears of
	// changes as they happen, false when it does not. Gives a function that
	// stops watching.
	watch(
		onChange: () => void,
		onNewVersion: () => void,
		onLive: (live: boolean) => void
	): () => void;
}
