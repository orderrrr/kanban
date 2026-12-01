import type {
	Column,
	ColumnPage,
	Level,
	LevelColumn,
	LevelHead,
	Ticket,
	TicketCard
} from '../types';
import { columns, noProgress } from '../types';

// What the page holds of the level it shows: the trail, the parent, and for
// each column its count, the cards loaded so far and the cursor for more. The
// page never sorts by rank, and a card it makes itself after a change has
// none, so a shown card leaves it out.

export type ShownCard = Omit<TicketCard, 'rank'>;

export type ShownColumn = Omit<LevelColumn, 'cards'> & { cards: ShownCard[] };

export type LevelState = LevelHead & { columns: Record<Column, ShownColumn> };

// What the page shows of a ticket's level, which has a parent.
export type TicketLevelState = Extract<LevelState, { parent: Ticket }>;

// Gives the ID of the ticket the level is under, or null at the top level.
export function parentOf(state: LevelState): string | null {
	return state.parent === null ? null : state.parent.id;
}

// Gives how many tickets each column holds, loaded or not.
export function columnCounts(state: LevelState): Record<Column, number> {
	return {
		backlog: state.columns.backlog.count,
		todo: state.columns.todo.count,
		in_progress: state.columns.in_progress.count,
		done: state.columns.done.count
	};
}

// Each function below gives a new state for one change, leaving `state` as
// it was.

export function levelFrom(level: Level): LevelState {
	const shown = (column: Column): ShownColumn => {
		const { count, cards, next } = level.columns[column];
		return { count, cards: cards.map(withoutRank), next };
	};
	const levelColumns = {
		backlog: shown('backlog'),
		todo: shown('todo'),
		in_progress: shown('in_progress'),
		done: shown('done')
	};
	if (level.parent === null) {
		return {
			trail: [],
			parent: null,
			parentCommentCount: null,
			parentProgress: null,
			decisions: level.decisions,
			columns: levelColumns
		};
	}
	const { trail, parent, parentCommentCount, parentProgress, decisions } = level;
	return { trail, parent, parentCommentCount, parentProgress, decisions, columns: levelColumns };
}

// A new ticket goes to the end of Backlog. Its card shows only when Backlog
// is loaded to its end; otherwise a later page brings it. A read that landed
// first may show it already, with it counted, so then nothing changes.
export function withCreated(state: LevelState, ticket: Ticket): LevelState {
	const backlog = state.columns.backlog;
	if (backlog.cards.some((card) => card.id === ticket.id)) return state;
	const cards = backlog.next === null ? [...backlog.cards, newCard(ticket)] : backlog.cards;
	return withColumn(state, 'backlog', { ...backlog, count: backlog.count + 1, cards });
}

// A renamed, rescheduled or described ticket: its card takes the new fields
// and keeps its progress, comment count and open decisions. The parent is
// replaced whole, and the trail, which ends at it, takes its name.
export function withChanged(state: LevelState, ticket: Ticket): LevelState {
	if (state.parent !== null && state.parent.id === ticket.id) {
		const trail = state.trail.map((step) =>
			step.id === ticket.id ? { id: ticket.id, name: ticket.name } : step
		);
		return { ...state, trail, parent: ticket };
	}
	const column = state.columns[ticket.column];
	const cards = column.cards.map((card) =>
		card.id === ticket.id ? { ...card, ...cardFields(ticket) } : card
	);
	return withColumn(state, ticket.column, { ...column, cards });
}

// A ticket moved to `index` in its new column, counted as if it were already
// taken out, as `moveTicket` counts. A place past the loaded cards is only
// counted: a later page brings the card. Just after the last loaded card, it
// shows where it was dropped, and the page that brings it again skips it.
// The page moves only cards it shows; when the card is no longer shown, a
// re-read that finished first already shows the move, so nothing changes.
export function withMoved(state: LevelState, ticket: Ticket, index: number): LevelState {
	const found = shownCard(state, ticket.id);
	if (found === null) return state;
	const { column: from, card } = found;
	const taken = withRemoved(state, { id: ticket.id, column: from });
	const target = taken.columns[ticket.column];
	const moved = { ...card, ...cardFields(ticket) };
	const shows = index <= target.cards.length;
	const cards = shows ? target.cards.toSpliced(index, 0, moved) : target.cards;
	return withColumn(taken, ticket.column, { ...target, count: target.count + 1, cards });
}

// A removed ticket: its card goes, if loaded, and its column counts one less.
// Its comments and decisions go with it; the re-read after every change
// corrects the parent's comment count and the level's decision counts.
export function withRemoved(state: LevelState, ticket: Pick<Ticket, 'id' | 'column'>): LevelState {
	const column = state.columns[ticket.column];
	const cards = column.cards.filter((card) => card.id !== ticket.id);
	return withColumn(state, ticket.column, { ...column, count: column.count - 1, cards });
}

// A removed ticket that the page shows: its card goes, and its column counts
// one less. A ticket it does not show changes nothing.
export function withoutCard(state: LevelState, id: string): LevelState {
	const found = shownCard(state, id);
	return found === null ? state : withRemoved(state, { id, column: found.column });
}

// A further page of `column`, added at its end. A card already shown is
// skipped: a move can show a card that a later page then brings again.
export function withPage(state: LevelState, column: Column, page: ColumnPage): LevelState {
	const loaded = state.columns[column];
	const known = new Set(loaded.cards.map((card) => card.id));
	const added = page.cards.filter((card) => !known.has(card.id)).map(withoutRank);
	return withColumn(state, column, {
		...loaded,
		cards: [...loaded.cards, ...added],
		next: page.next
	});
}

// A column's first cards read again beside its level: they take the place of
// the cards the level gave, with the cursor after them. The count stays the
// level's.
export function withFirstCards(state: LevelState, column: Column, page: ColumnPage): LevelState {
	const loaded = state.columns[column];
	return withColumn(state, column, {
		...loaded,
		cards: page.cards.map(withoutRank),
		next: page.next
	});
}

// The level with `column` replaced. The parent's progress and the decision
// counts stay as read: the server's change event after every change starts
// the read that corrects them.
function withColumn(state: LevelState, column: Column, loaded: ShownColumn): LevelState {
	return { ...state, columns: { ...state.columns, [column]: loaded } };
}

// The loaded card of `id` and its column, or null when no column shows it.
function shownCard(state: LevelState, id: string): { column: Column; card: ShownCard } | null {
	for (const column of columns) {
		const card = state.columns[column].cards.find((shown) => shown.id === id);
		if (card !== undefined) return { column, card };
	}
	return null;
}

// The fields a card takes from its ticket: all but the description.
function cardFields(ticket: Ticket): Omit<Ticket, 'description'> {
	const { description: _description, ...fields } = ticket;
	return fields;
}

// The card of a ticket the page has no card for yet: a new ticket has no
// sub-tickets, no comments and no decisions.
function newCard(ticket: Ticket): ShownCard {
	return {
		...cardFields(ticket),
		progress: noProgress(),
		commentCount: 0,
		openDecisions: 0
	};
}

function withoutRank(card: TicketCard): ShownCard {
	const { rank: _rank, ...fields } = card;
	return fields;
}
