import type {
	Column,
	ColumnPage,
	DecisionCounts,
	Level,
	LevelColumn,
	Progress,
	Schedule,
	StoredDecision,
	Ticket,
	TicketCard,
	TicketComment
} from './types';
import { columns, depthMax, levelPageCards, noProgress } from './types';

// Questions about the flat board that the fake API answers, kept here so its
// tests can ask them by the same rules.

// The tickets directly under `parent` (null for the top level), in board order.
export function childrenOf(tickets: Ticket[], parent: string | null): Ticket[] {
	return tickets.filter((ticket) => ticket.parent === parent);
}

// The ticket and the ones above it, from the top level down to it. Empty when
// `id` isn't on the board. Its length is the ticket's depth.
export function trailTo(tickets: Ticket[], id: string): Ticket[] {
	const trail: Ticket[] = [];
	let current = tickets.find((ticket) => ticket.id === id);
	// Bounded by the depth limit, so a damaged board can't loop forever.
	for (let depth = 0; current !== undefined && depth < depthMax; depth++) {
		trail.unshift(current);
		const parent = current.parent;
		current = parent === null ? undefined : tickets.find((ticket) => ticket.id === parent);
	}
	return trail;
}

// The IDs of the ticket and every ticket below it, at any depth. Each level is
// one step, so a damaged board's loop can't run on: it stops at the depth limit.
export function familyOf(tickets: Ticket[], id: string): Set<string> {
	const family = new Set([id]);
	let level = [id];
	for (let depth = 1; level.length > 0 && depth < depthMax; depth++) {
		level = tickets
			.filter((ticket) => ticket.parent !== null && level.includes(ticket.parent))
			.map((ticket) => ticket.id)
			.filter((child) => !family.has(child));
		for (const child of level) family.add(child);
	}
	return family;
}

// The board with `ticket` taken out and put back in `column` at `index` among
// the other tickets under its parent there. Board order only matters within
// one parent and column, so a ticket that goes last can go at the very end.
export function placeAt(
	tickets: Ticket[],
	ticket: Ticket,
	column: Column,
	index: number
): Ticket[] {
	const moved: Ticket = { ...ticket, column };
	const others = tickets.filter((other) => other.id !== ticket.id);
	const before = others.filter((other) => other.parent === moved.parent && other.column === column)[
		index
	];
	const at = before === undefined ? others.length : others.indexOf(before);
	return [...others.slice(0, at), moved, ...others.slice(at)];
}

// The level under `parent` (null for the top level) as `getLevel` gives it,
// worked out from the whole board. Each column's cursor is the count of
// cards before its next page, and a card's rank is its index there as
// fixed-width digits, so ranks sort as the column does.
export function levelOf(
	tickets: Ticket[],
	comments: TicketComment[],
	decisions: StoredDecision[],
	parent: Ticket | null
): Level {
	const levelColumn = (column: Column): LevelColumn => {
		const under = parent === null ? null : parent.id;
		const count = childrenOf(tickets, under).filter((ticket) => ticket.column === column).length;
		const page = columnPage(tickets, comments, decisions, under, column, 0, levelPageCards);
		return { count, ...page };
	};
	const levelColumns = {
		backlog: levelColumn('backlog'),
		todo: levelColumn('todo'),
		in_progress: levelColumn('in_progress'),
		done: levelColumn('done')
	};
	if (parent === null) {
		return {
			trail: [],
			parent: null,
			parentCommentCount: null,
			parentProgress: null,
			decisions: decisionCounts(decisions, null),
			columns: levelColumns
		};
	}
	const family = familyOf(tickets, parent.id);
	return {
		trail: trailTo(tickets, parent.id).map(({ id, name }) => ({ id, name })),
		parent: { ...parent, schedule: copySchedule(parent.schedule) },
		parentCommentCount: commentCountIn(comments, family),
		parentProgress: progressBelow(tickets, parent.id, family),
		decisions: decisionCounts(decisions, family),
		columns: levelColumns
	};
}

// Gives up to `size` cards of one column of the level under `parent`, from
// the `start`th on, and the cursor for the page after it.
export function columnPage(
	tickets: Ticket[],
	comments: TicketComment[],
	decisions: StoredDecision[],
	parent: string | null,
	column: Column,
	start: number,
	size: number
): ColumnPage {
	const inColumn = childrenOf(tickets, parent).filter((ticket) => ticket.column === column);
	const cards = inColumn
		.slice(start, start + size)
		.map((ticket, index) => cardOf(tickets, comments, decisions, ticket, start + index));
	const end = start + cards.length;
	return { cards, next: end < inColumn.length ? String(end) : null };
}

// How many tickets below `id`, at any depth, are in each stage. `family` is
// the ticket and every ticket below it, as `familyOf` gives it.
function progressBelow(tickets: Ticket[], id: string, family: Set<string>): Progress {
	const progress = noProgress();
	for (const ticket of tickets) {
		if (ticket.id !== id && family.has(ticket.id)) progress[ticket.column] += 1;
	}
	return progress;
}

// Gives how many `comments` are on the tickets of `family`.
function commentCountIn(comments: TicketComment[], family: Set<string>): number {
	return comments.filter((comment) => family.has(comment.ticketId)).length;
}

// Says whether `decision` is on one of the tickets of `family`, or on the
// whole board when `family` is null. A decision on the board itself is only
// in the whole board.
export function isDecisionIn(decision: StoredDecision, family: Set<string> | null): boolean {
	if (family === null) return true;
	return decision.ticketId !== null && family.has(decision.ticketId);
}

// Gives how many `decisions` are open and decided on the tickets of `family`,
// or on the whole board when `family` is null.
function decisionCounts(decisions: StoredDecision[], family: Set<string> | null): DecisionCounts {
	const inScope = decisions.filter((decision) => isDecisionIn(decision, family));
	const open = inScope.filter((decision) => decision.state.open).length;
	return { open, decided: inScope.length - open };
}

// The card of `ticket`, at `index` in its column.
function cardOf(
	tickets: Ticket[],
	comments: TicketComment[],
	decisions: StoredDecision[],
	ticket: Ticket,
	index: number
): TicketCard {
	const family = familyOf(tickets, ticket.id);
	const progress = progressBelow(tickets, ticket.id, family);
	return {
		id: ticket.id,
		name: ticket.name,
		column: ticket.column,
		schedule: copySchedule(ticket.schedule),
		parent: ticket.parent,
		colour: ticket.colour,
		progress,
		commentCount: commentCountIn(comments, family),
		openDecisions: decisionCounts(decisions, family).open,
		rank: String(index).padStart(8, '0')
	};
}

// A copy of the two dates, so a level never shares them with the board. The
// page's board is Svelte state, which `structuredClone` cannot copy.
function copySchedule(schedule: Schedule): Schedule {
	return schedule === null ? null : { start: schedule.start, due: schedule.due };
}
