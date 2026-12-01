import type { Api } from '../api';
import type { CommentPages } from './comment-pages';
import type { LevelState } from './level';
import { parentOf, withChanged, withCreated, withMoved, withoutCard } from './level';
import type { ApiErrorCode, Column, Schedule, Ticket, TicketColour } from '../types';
import {
	ApiError,
	answerCharsMax,
	commentCharsMax,
	commentsMax,
	decisionsMax,
	depthMax,
	descriptionCharsMax,
	optionsMax,
	optionsMin,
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
	| { kind: 'setColour'; ticketId: string; colour: TicketColour | null }
	| { kind: 'moveTicket'; ticketId: string; column: Column; index: number }
	| { kind: 'removeTicket'; ticketId: string }
	| { kind: 'addComment'; ticketId: string; text: string }
	| { kind: 'removeComment'; commentId: string };

// Resolves to true when the change was made, so a form knows to clear itself.
export type OnEdit = (edit: Edit) => Promise<boolean>;

// What the page holds: the open level, and the comment pages of the open
// sidebar, or null when it is closed.
export interface PageData {
	level: LevelState;
	comments: CommentPages | null;
}

// The page's data after an edit, given the data before it.
export type PageChange = (data: PageData) => PageData;

// Sends the edit and gives how the page's data changes, using what the `Api`
// returned (Web 4.1). On the level (see `level.ts`): a new ticket under the
// open level goes last in Backlog, a moved one to the place the edit asked
// for by the `Api`'s own rule, a removed one goes, any other replaces its
// card; each column's count follows. Comments are never changed here: the
// page reads them again (`readsComments`).
export async function send(api: Api, edit: Edit): Promise<PageChange> {
	switch (edit.kind) {
		case 'createTicket': {
			const ticket = await api.createTicket(edit.name, edit.schedule, edit.parent);
			return ({ level, comments }) => ({
				level: ticket.parent === parentOf(level) ? withCreated(level, ticket) : level,
				comments
			});
		}
		case 'renameTicket':
			return replaceWith(await api.renameTicket(edit.ticketId, edit.name));
		case 'setSchedule':
			return replaceWith(await api.setSchedule(edit.ticketId, edit.schedule));
		case 'setDescription':
			return replaceWith(await api.setDescription(edit.ticketId, edit.description));
		case 'setColour':
			return replaceWith(await api.setColour(edit.ticketId, edit.colour));
		case 'moveTicket': {
			const ticket = await api.moveTicket(edit.ticketId, edit.column, edit.index);
			return ({ level, comments }) => ({ level: withMoved(level, ticket, edit.index), comments });
		}
		case 'removeTicket':
			await api.removeTicket(edit.ticketId);
			return ({ level, comments }) => ({ level: withoutCard(level, edit.ticketId), comments });
		case 'addComment':
			await api.addComment(edit.ticketId, edit.text);
			return (data) => data;
		case 'removeComment':
			await api.removeComment(edit.commentId);
			return (data) => data;
	}
}

// Whether an edit changes comments, their counts or the names they carry,
// which the page reads again rather than change itself: a comment added or
// removed, a ticket removed with its comments, or a ticket renamed.
export function readsComments(edit: Edit): boolean {
	return (
		edit.kind === 'addComment' ||
		edit.kind === 'removeComment' ||
		edit.kind === 'removeTicket' ||
		edit.kind === 'renameTicket'
	);
}

function replaceWith(ticket: Ticket): PageChange {
	return ({ level, comments }) => ({ level: withChanged(level, ticket), comments });
}

// What a refused remove says after the ticket it names.
const hasSubTicketsAdvice = 'still has sub-tickets: remove or move them first.';

const messages: Record<ApiErrorCode, string> = {
	invalid_id: 'That ID is not one the board gives.',
	not_found: 'That ticket, comment or decision is no longer on the board.',
	blank: "A name, a comment or an answer can't be blank.",
	too_long: `That is too long: names hold up to ${textCharsMax} characters, descriptions ${descriptionCharsMax}, comments ${commentCharsMax}, answers ${answerCharsMax}.`,
	bad_schedule: 'Give both dates, with the start on or before the due date.',
	bad_position: "That move didn't work.",
	bad_options: `A decision offers ${optionsMin} to ${optionsMax} options, exactly one recommended, each with its own label.`,
	bad_answer: 'That option is not one this decision offers.',
	bad_colour: 'That colour is not one the board offers.',
	has_sub_tickets: `That ticket ${hasSubTicketsAdvice}`,
	already_decided:
		'That decision was already decided with another answer. Reopen it to change the answer.',
	ticket_limit: `The board is full: it holds up to ${ticketsMax} tickets.`,
	depth_limit: `Tickets nest up to ${depthMax} levels deep.`,
	comment_limit: `Comments are full: the board holds up to ${commentsMax}, and one ticket up to ${ticketCommentsMax}.`,
	decision_limit: `Decisions are full: the board holds up to ${decisionsMax}.`
};

// Says what to tell the user when an edit fails (Web 4.2).
// `otherwise` is what to say for a failure that is not a refusal.
export function failureMessage(
	error: unknown,
	otherwise = 'Something went wrong, and the change was not saved.'
): string {
	if (error instanceof ApiError) return messages[error.code];
	return otherwise;
}

// Says what to tell the user when `edit` fails. A refused remove names the
// ticket that still has sub-tickets, as the user may not know which one the
// press was on; every other failure gives `failureMessage`.
export function editFailureMessage(error: unknown, edit: Edit): string {
	if (edit.kind !== 'removeTicket') return failureMessage(error);
	if (!(error instanceof ApiError)) return failureMessage(error);
	if (error.code !== 'has_sub_tickets') return failureMessage(error);
	return `${edit.ticketId} ${hasSubTicketsAdvice}`;
}

// Users never type an ID, so `invalid_id` and `bad_position` mean the page
// itself is wrong; so does any failure that isn't a refusal.
export function isPageFault(error: unknown): boolean {
	if (!(error instanceof ApiError)) return true;
	return error.code === 'invalid_id' || error.code === 'bad_position';
}
