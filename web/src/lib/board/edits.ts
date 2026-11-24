import type { Api } from '../api';
import { placeAt } from '../tickets';
import type { LevelState } from './level';
import { withChanged, withCreated, withMoved, withoutCard } from './level';
import type { ApiErrorCode, Column, Schedule, Ticket, TicketComment } from '../types';
import {
	ApiError,
	commentCharsMax,
	commentsMax,
	depthMax,
	descriptionCharsMax,
	textCharsMax,
	ticketCommentsMax,
	ticketsMax
} from '../types';

// An `Edit` is one change the user asked for. Components report every change
// as an `Edit` through a single `onEdit` callback; the page sends it on.
export type Edit =
	| {
			kind: 'createTicket';
			name: string;
			schedule: Schedule;
			parent: string | null;
	  }
	| { kind: 'renameTicket'; ticketId: string; name: string }
	| { kind: 'setSchedule'; ticketId: string; schedule: Schedule }
	| { kind: 'setDescription'; ticketId: string; description: string }
	| { kind: 'moveTicket'; ticketId: string; column: Column; index: number }
	| { kind: 'removeTicket'; ticketId: string }
	| { kind: 'addComment'; ticketId: string; text: string }
	| { kind: 'removeComment'; commentId: string };

// Resolves to true when the change was made, so a form knows to clear itself.
export type OnEdit = (edit: Edit) => Promise<boolean>;

// What the comments sidebar reads: every ticket and every comment. The
// page keeps it until the sidebar reads its own pages.
export interface BoardData {
	tickets: Ticket[];
	comments: TicketComment[];
}

// What the page holds: the open level, and the sidebar's board.
export interface PageData {
	level: LevelState;
	board: BoardData;
}

// The page's data after an edit, given the data before it.
export type PageChange = (data: PageData) => PageData;

// Gives `items` with `item` last, unless an item with its ID is already there:
// a read of the board that landed after the server made it already holds it.
function withLast<Item extends { id: string }>(items: Item[], item: Item): Item[] {
	return items.some((each) => each.id === item.id) ? items : [...items, item];
}

// Sends the edit and gives how the page's data changes, using what the `Api`
// returned (Web 4.1). On the level (see `level.ts`): a new ticket under the
// open level goes last in Backlog, a moved one to the place the edit asked
// for by the `Api`'s own rule, a removed one goes, any other replaces its
// card; each column's count follows. On the board: the same, and a removed
// ticket takes its comments with it.
export async function send(api: Api, edit: Edit): Promise<PageChange> {
	switch (edit.kind) {
		case 'createTicket': {
			const ticket = await api.createTicket(edit.name, edit.schedule, edit.parent);
			return ({ level, board }) => ({
				level: ticket.parent === parentOf(level) ? withCreated(level, ticket) : level,
				board: { ...board, tickets: withLast(board.tickets, ticket) }
			});
		}
		case 'renameTicket':
			return replaceWith(await api.renameTicket(edit.ticketId, edit.name));
		case 'setSchedule':
			return replaceWith(await api.setSchedule(edit.ticketId, edit.schedule));
		case 'setDescription':
			return replaceWith(await api.setDescription(edit.ticketId, edit.description));
		case 'moveTicket': {
			const ticket = await api.moveTicket(edit.ticketId, edit.column, edit.index);
			return ({ level, board }) => ({
				level: withMoved(level, ticket, edit.index),
				board: { ...board, tickets: placeAt(board.tickets, ticket, edit.column, edit.index) }
			});
		}
		case 'removeTicket':
			await api.removeTicket(edit.ticketId);
			return ({ level, board }) => ({
				level: withoutCard(level, edit.ticketId),
				board: {
					tickets: board.tickets.filter((ticket) => ticket.id !== edit.ticketId),
					comments: board.comments.filter((comment) => comment.ticketId !== edit.ticketId)
				}
			});
		case 'addComment': {
			const comment = await api.addComment(edit.ticketId, edit.text);
			return ({ level, board }) => ({
				level,
				board: { ...board, comments: withLast(board.comments, comment) }
			});
		}
		case 'removeComment':
			await api.removeComment(edit.commentId);
			return ({ level, board }) => ({
				level,
				board: {
					...board,
					comments: board.comments.filter((comment) => comment.id !== edit.commentId)
				}
			});
	}
}

function replaceWith(ticket: Ticket): PageChange {
	return ({ level, board }) => ({
		level: withChanged(level, ticket),
		board: {
			...board,
			tickets: board.tickets.map((other) => (other.id === ticket.id ? ticket : other))
		}
	});
}

// The ID of the ticket the level is under, or null at the top level.
function parentOf(level: LevelState): string | null {
	return level.parent === null ? null : level.parent.id;
}

const messages: Record<ApiErrorCode, string> = {
	invalid_id: 'That ticket ID is not one the board gives.',
	not_found: 'That ticket or comment is no longer on the board.',
	blank: "A name or a comment can't be blank.",
	too_long: `That is too long: names hold up to ${textCharsMax} characters, descriptions ${descriptionCharsMax}, comments ${commentCharsMax}.`,
	bad_schedule: 'Give both dates, with the start on or before the due date.',
	bad_position: "That move didn't work.",
	has_sub_tickets: 'That ticket still has sub-tickets: remove or move them first.',
	ticket_limit: `The board is full: it holds up to ${ticketsMax} tickets.`,
	depth_limit: `Tickets nest up to ${depthMax} levels deep.`,
	comment_limit: `Comments are full: the board holds up to ${commentsMax}, and one ticket up to ${ticketCommentsMax}.`
};

// Says what to tell the user when an edit fails (Web 4.2).
export function failureMessage(error: unknown): string {
	if (error instanceof ApiError) return messages[error.code];
	return 'Something went wrong, and the change was not saved.';
}

// Users never type an ID, so `invalid_id` and `bad_position` mean the page
// itself is wrong; so does any failure that isn't a refusal.
export function isPageFault(error: unknown): boolean {
	if (!(error instanceof ApiError)) return true;
	return error.code === 'invalid_id' || error.code === 'bad_position';
}
