import { describe, expect, it } from 'vitest';
import type { Decision, DecisionPage, DecisionTab } from '../types';
import type { DecisionPaneState } from './decisions';
import { paneOpened, reachesCursor, withDecisionPage, withTab, withTabRead } from './decisions';

// Gives an open decision numbered `number` on TL-1.
function open(number: number): Decision {
	return {
		id: `D-${number}`,
		ticketId: 'TL-1',
		ticketName: 'Login',
		question: `Question ${number}?`,
		options: [
			{ label: 'Keep it', cost: 'None', recommended: true },
			{ label: 'Move it', cost: 'An hour', recommended: false }
		],
		askedBy: 'agent-a',
		askedAt: '2026-11-25T09:00:00.000Z',
		state: { open: true }
	};
}

// Gives the decision numbered `number`, decided by the operator.
function decided(number: number): Decision {
	return {
		...open(number),
		state: {
			open: false,
			answer: { option: 0 },
			decidedBy: { operator: true },
			decidedAt: '2026-11-25T10:00:00.000Z',
			note: ''
		}
	};
}

function page(
	decisions: Decision[],
	next: string | null,
	openCount: number,
	decidedCount: number
): DecisionPage {
	return { decisions, next, counts: { open: openCount, decided: decidedCount } };
}

function ids(pane: DecisionPaneState, tab: DecisionTab): string[] | null {
	return pane.lists[tab]?.decisions.map((decision) => decision.id) ?? null;
}

const level = { of: 'level', ticketId: null } as const;

describe('paneOpened', () => {
	it('starts on the open tab, with no pages and no counts yet', () => {
		expect(paneOpened(level)).toEqual({
			scope: level,
			tab: 'open',
			lists: { open: null, decided: null },
			counts: null
		});
	});

	it("keeps a card's scope with its ticket's name, for the title", () => {
		const card = { of: 'card', ticketId: 'TL-3', ticketName: 'Form' } as const;
		expect(paneOpened(card).scope).toEqual(card);
	});
});

describe('withTab', () => {
	it("shows the other tab and keeps both tabs' pages", () => {
		let loaded = withDecisionPage(paneOpened(level), 'open', page([open(1)], null, 1, 1));
		loaded = withDecisionPage(loaded, 'decided', page([decided(2)], null, 1, 1));
		const shown = withTab(loaded, 'decided');
		expect(shown.tab).toBe('decided');
		expect(ids(shown, 'open')).toEqual(['D-1']);
		expect(ids(shown, 'decided')).toEqual(['D-2']);
	});
});

describe('withDecisionPage', () => {
	it('takes a first page, its cursor and the counts', () => {
		const pane = withDecisionPage(paneOpened(level), 'open', page([open(1), open(2)], 'D-2', 5, 3));
		expect(ids(pane, 'open')).toEqual(['D-1', 'D-2']);
		expect(pane.lists.open?.next).toBe('D-2');
		expect(pane.lists.decided).toBeNull();
		expect(pane.counts).toEqual({ open: 5, decided: 3 });
	});

	it('adds a later page at the end, skipping a decision already shown', () => {
		const first = withDecisionPage(
			paneOpened(level),
			'open',
			page([open(1), open(2)], 'D-2', 4, 0)
		);
		const later = withDecisionPage(first, 'open', page([open(2), open(3)], null, 4, 0));
		expect(ids(later, 'open')).toEqual(['D-1', 'D-2', 'D-3']);
		expect(later.lists.open?.next).toBeNull();
	});
});

describe('withTabRead', () => {
	it("replaces a tab's pages with the pages read again, keeps the tab shown and takes the last counts", () => {
		let pane = withDecisionPage(paneOpened(level), 'open', page([open(1), open(2)], null, 2, 1));
		pane = withDecisionPage(pane, 'decided', page([decided(5)], null, 2, 1));
		pane = withTab(pane, 'decided');
		// D-2 was decided elsewhere: Open no longer has it, and Decided has it in
		// number order, after D-5.
		const read = withTabRead(pane, 'open', [page([open(1)], null, 1, 2)]);
		expect(ids(read, 'open')).toEqual(['D-1']);
		const both = withTabRead(read, 'decided', [page([decided(5), decided(2)], null, 1, 2)]);
		expect(ids(both, 'decided')).toEqual(['D-5', 'D-2']);
		expect(both.tab).toBe('decided');
		expect(both.counts).toEqual({ open: 1, decided: 2 });
	});

	it('joins several pages read again, with the last cursor', () => {
		const pane = withDecisionPage(paneOpened(level), 'open', page([open(1)], 'D-1', 3, 0));
		const read = withTabRead(pane, 'open', [
			page([open(1)], 'D-1', 3, 0),
			page([open(2)], 'D-2', 3, 0)
		]);
		expect(ids(read, 'open')).toEqual(['D-1', 'D-2']);
		expect(read.lists.open?.next).toBe('D-2');
	});

	it('leaves the other tab as it was', () => {
		let pane = withDecisionPage(paneOpened(level), 'open', page([open(1)], null, 1, 1));
		pane = withDecisionPage(pane, 'decided', page([decided(4)], null, 1, 1));
		expect(ids(withTabRead(pane, 'open', [page([], null, 0, 2)]), 'decided')).toEqual(['D-4']);
	});
});

describe('reachesCursor', () => {
	it('never reaches a tab that was loaded to its end', () => {
		expect(reachesCursor('D-90', null, 'open')).toBe(false);
		expect(reachesCursor('D-1', null, 'decided')).toBe(false);
	});

	it('reaches the old cursor of Open at it and above it, as Open runs up', () => {
		expect(reachesCursor('D-19', 'D-20', 'open')).toBe(false);
		expect(reachesCursor('D-20', 'D-20', 'open')).toBe(true);
		expect(reachesCursor('D-21', 'D-20', 'open')).toBe(true);
	});

	it('reaches the old cursor of Decided at it and below it, as Decided runs down', () => {
		expect(reachesCursor('D-21', 'D-20', 'decided')).toBe(false);
		expect(reachesCursor('D-20', 'D-20', 'decided')).toBe(true);
		expect(reachesCursor('D-19', 'D-20', 'decided')).toBe(true);
	});
});
