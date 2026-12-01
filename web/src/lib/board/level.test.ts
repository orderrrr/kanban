import { describe, expect, it } from 'vitest';
import type { Column, Level, Ticket, TicketCard } from '../types';
import {
	levelFrom,
	withChanged,
	withCreated,
	withFirstCards,
	withMoved,
	withPage,
	withRemoved,
	withoutCard,
	type LevelState
} from './level';

const parent: Ticket = {
	id: 'TL-1',
	name: 'Launch',
	column: 'in_progress',
	schedule: null,
	parent: null,
	description: '',
	colour: null
};

function ticket(id: string, column: Column = 'todo'): Ticket {
	return {
		id,
		name: `Name of ${id}`,
		column,
		schedule: null,
		parent: 'TL-1',
		description: '',
		colour: null
	};
}

function card(id: string, column: Column = 'todo'): TicketCard {
	const { description: _description, ...rest } = ticket(id, column);
	return {
		...rest,
		progress: { backlog: 1, todo: 0, in_progress: 0, done: 2 },
		commentCount: 3,
		openDecisions: 1,
		rank: `rank-${id}`
	};
}

// The level under TL-1: To do holds TL-2 and TL-3 of 5 (more to load);
// Backlog holds TL-4, all of it; In progress and Done are empty.
const level: Level = {
	trail: [{ id: 'TL-1', name: 'Launch' }],
	parent,
	parentCommentCount: 4,
	parentProgress: { backlog: 1, todo: 7, in_progress: 0, done: 2 },
	decisions: { open: 2, decided: 4 },
	columns: {
		backlog: { count: 1, cards: [card('TL-4', 'backlog')], next: null },
		todo: { count: 5, cards: [card('TL-2'), card('TL-3')], next: '2' },
		in_progress: { count: 0, cards: [], next: null },
		done: { count: 0, cards: [], next: null }
	}
};

function ids(state: LevelState, column: Column): string[] {
	return state.columns[column].cards.map((shown) => shown.id);
}

describe('levelFrom', () => {
	it('keeps the trail, the parent, the counts, the cards and the cursors, without ranks', () => {
		const state = levelFrom(level);
		expect(state.trail).toEqual(level.trail);
		expect(state.parent).toEqual(parent);
		expect(state.parentCommentCount).toBe(4);
		expect(state.decisions).toEqual({ open: 2, decided: 4 });
		expect(state.parentProgress).toEqual({ backlog: 1, todo: 7, in_progress: 0, done: 2 });
		expect(state.columns.todo.count).toBe(5);
		expect(state.columns.todo.next).toBe('2');
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-3']);
		expect('rank' in state.columns.todo.cards[0]!).toBe(false);
	});
});

describe('levelFrom at the top', () => {
	it('gives no trail, no parent, no comment count and no progress', () => {
		const top: Level = {
			...level,
			trail: [],
			parent: null,
			parentCommentCount: null,
			parentProgress: null
		};
		const state = levelFrom(top);
		expect([state.trail, state.parent, state.parentCommentCount, state.parentProgress]).toEqual([
			[],
			null,
			null,
			null
		]);
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-3']);
	});
});

describe('withCreated', () => {
	it('adds a new ticket at the end of Backlog when Backlog is loaded to its end', () => {
		const state = withCreated(levelFrom(level), ticket('TL-9', 'backlog'));
		expect(ids(state, 'backlog')).toEqual(['TL-4', 'TL-9']);
		expect(state.columns.backlog.count).toBe(2);
		expect(state.columns.backlog.cards[1]).toMatchObject({
			progress: { backlog: 0, todo: 0, in_progress: 0, done: 0 },
			commentCount: 0
		});
	});

	it('changes nothing when a page that loaded first shows it, counted', () => {
		const created = ticket('TL-9', 'backlog');
		const loaded = withPage(levelFrom(level), 'backlog', {
			cards: [
				{ ...card('TL-9', 'backlog'), progress: { backlog: 0, todo: 0, in_progress: 0, done: 0 } }
			],
			next: null
		});
		expect(withCreated(loaded, created)).toBe(loaded);
	});

	it('only counts it when Backlog has more to load, as its page will bring it', () => {
		const more: Level = {
			...level,
			columns: { ...level.columns, backlog: { ...level.columns.backlog, count: 3, next: '1' } }
		};
		const state = withCreated(levelFrom(more), ticket('TL-9', 'backlog'));
		expect(ids(state, 'backlog')).toEqual(['TL-4']);
		expect(state.columns.backlog.count).toBe(4);
	});
});

describe('withChanged', () => {
	it("replaces the card's ticket fields and keeps its progress and comment count", () => {
		const renamed = {
			...ticket('TL-3'),
			name: 'New name',
			schedule: { start: '2026-11-24', due: '2026-11-25' }
		};
		const state = withChanged(levelFrom(level), renamed);
		const shown = state.columns.todo.cards[1]!;
		expect(shown).toMatchObject({ name: 'New name', schedule: renamed.schedule });
		expect(shown.progress).toEqual(card('TL-3').progress);
		expect(shown.commentCount).toBe(3);
		expect('description' in shown).toBe(false);
	});

	it('replaces the parent when it is the ticket changed, and its name in the trail', () => {
		const renamed = { ...parent, name: 'Relaunch', description: 'Now with text' };
		const state = withChanged(levelFrom(level), renamed);
		expect(state.parent).toEqual(renamed);
		expect(state.trail).toEqual([{ id: 'TL-1', name: 'Relaunch' }]);
	});

	it('changes nothing shown for a card not loaded', () => {
		const state = withChanged(levelFrom(level), { ...ticket('TL-8'), name: 'Elsewhere' });
		expect(state.columns).toEqual(levelFrom(level).columns);
	});
});

describe('withMoved', () => {
	it('places the card at the index asked for, and moves one from count to count', () => {
		const state = withMoved(levelFrom(level), ticket('TL-4', 'todo'), 1);
		expect(ids(state, 'backlog')).toEqual([]);
		expect(state.columns.backlog.count).toBe(0);
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-4', 'TL-3']);
		expect(state.columns.todo.count).toBe(6);
		expect(state.columns.todo.cards[1]?.commentCount).toBe(3);
	});

	it('reorders within a column without changing its count', () => {
		const state = withMoved(levelFrom(level), ticket('TL-3'), 0);
		expect(ids(state, 'todo')).toEqual(['TL-3', 'TL-2']);
		expect(state.columns.todo.count).toBe(5);
	});

	it('only counts a card moved past the loaded cards of a column with more to load', () => {
		const state = withMoved(levelFrom(level), ticket('TL-4', 'todo'), 5);
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-3']);
		expect(state.columns.todo.count).toBe(6);
	});

	it('leaves a card no longer shown as it is, as a re-read already shows the move', () => {
		const state = levelFrom(level);
		expect(withMoved(state, ticket('TL-8', 'backlog'), 0)).toBe(state);
	});

	it('shows a card moved to just after the loaded cards of a column with more', () => {
		const state = withMoved(levelFrom(level), ticket('TL-4', 'todo'), 2);
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-3', 'TL-4']);
		expect(state.columns.todo.count).toBe(6);
	});

	it('moves a card down its own column', () => {
		const state = withMoved(levelFrom(level), ticket('TL-2'), 1);
		expect(ids(state, 'todo')).toEqual(['TL-3', 'TL-2']);
	});

	it('adds it at the end of a column loaded to its end', () => {
		const state = withMoved(levelFrom(level), ticket('TL-2', 'backlog'), 1);
		expect(ids(state, 'backlog')).toEqual(['TL-4', 'TL-2']);
	});
});

describe('withRemoved', () => {
	it('takes the card out and one from its count', () => {
		const state = withRemoved(levelFrom(level), ticket('TL-2'));
		expect(ids(state, 'todo')).toEqual(['TL-3']);
		expect(state.columns.todo.count).toBe(4);
	});

	it('takes one from the count of a column whose card is not loaded', () => {
		const state = withRemoved(levelFrom(level), ticket('TL-8'));
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-3']);
		expect(state.columns.todo.count).toBe(4);
	});
});

describe('withoutCard', () => {
	it('takes a shown card out of its column and its count', () => {
		const state = withoutCard(levelFrom(level), 'TL-3');
		expect(ids(state, 'todo')).toEqual(['TL-2']);
		expect(state.columns.todo.count).toBe(4);
	});

	it('changes nothing for a ticket not shown', () => {
		const state = levelFrom(level);
		expect(withoutCard(state, 'TL-8')).toBe(state);
	});
});

describe('withPage', () => {
	it('adds a page at the end of its column, with its cursor', () => {
		const state = withPage(levelFrom(level), 'todo', {
			cards: [card('TL-5'), card('TL-6')],
			next: '4'
		});
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-3', 'TL-5', 'TL-6']);
		expect(state.columns.todo.next).toBe('4');
		expect(state.columns.todo.count).toBe(5);
	});

	it('skips a card already shown, as a move can bring it in twice', () => {
		const state = withPage(levelFrom(level), 'todo', {
			cards: [card('TL-3'), card('TL-7')],
			next: null
		});
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-3', 'TL-7']);
		expect(state.columns.todo.next).toBeNull();
	});
});

describe('withFirstCards', () => {
	it("puts a column's first cards read again in place of the level's, with their cursor", () => {
		const state = withFirstCards(levelFrom(level), 'todo', {
			cards: [card('TL-2'), card('TL-3'), card('TL-5')],
			next: '3'
		});
		expect(ids(state, 'todo')).toEqual(['TL-2', 'TL-3', 'TL-5']);
		expect(state.columns.todo.next).toBe('3');
		expect(state.columns.todo.count).toBe(5);
	});

	it('shows a column read again to its end with no cursor, and shows no rank', () => {
		const state = withFirstCards(levelFrom(level), 'todo', { cards: [card('TL-6')], next: null });
		expect(ids(state, 'todo')).toEqual(['TL-6']);
		expect(state.columns.todo.next).toBeNull();
		expect(state.columns.todo.cards[0]).not.toHaveProperty('rank');
	});
});
