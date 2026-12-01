import { describe, expect, it } from 'vitest';
import { isColumnPage, isCommentPage, isLevel, isTicketCard } from './types';

// One whole value of each shape, as the server answers; each test changes one
// field to something the check must refuse.
const card = {
	id: 'TL-7',
	name: 'Draft email',
	column: 'in_progress',
	schedule: null,
	parent: 'TL-3',
	colour: null,
	progress: { backlog: 2, todo: 2, in_progress: 1, done: 3 },
	commentCount: 2,
	openDecisions: 1,
	rank: 'V002'
};
const parent = {
	id: 'TL-3',
	name: 'Plan the launch',
	column: 'in_progress',
	schedule: null,
	parent: 'TL-2',
	description: '',
	colour: null
};
const emptyColumn = { count: 0, cards: [], next: null };
const level = {
	trail: [
		{ id: 'TL-2', name: 'Launch' },
		{ id: 'TL-3', name: 'Plan the launch' }
	],
	parent,
	parentCommentCount: 4,
	// The 120 in progress under it, and what its one loaded card counts below it.
	parentProgress: { backlog: 2, todo: 2, in_progress: 121, done: 3 },
	decisions: { open: 2, decided: 5 },
	columns: {
		backlog: emptyColumn,
		todo: emptyColumn,
		in_progress: { count: 120, cards: [card], next: '1.0.V002' },
		done: emptyColumn
	}
};
const top = {
	trail: [],
	parent: null,
	parentCommentCount: null,
	parentProgress: null,
	decisions: { open: 0, decided: 0 },
	columns: { backlog: emptyColumn, todo: emptyColumn, in_progress: emptyColumn, done: emptyColumn }
};
const comment = {
	id: 'C-9',
	ticketId: 'TL-7',
	ticketName: 'Draft email',
	text: 'Started on the shapes.',
	at: '2026-11-24T09:00:00.000Z'
};

// A copy of `value` with `key` set to `to`, or left out when `to` is `undefined`.
function changed(value: object, key: string, to: unknown): object {
	const copy: Record<string, unknown> = { ...value };
	if (to === undefined) delete copy[key];
	else copy[key] = to;
	return copy;
}

describe('isTicketCard', () => {
	it('takes a whole card', () => {
		expect(isTicketCard(card)).toBe(true);
	});

	it.each([
		['no progress', 'progress', undefined],
		['a progress missing a stage', 'progress', { backlog: 0, todo: 0, in_progress: 0 }],
		[
			'a negative count in its progress',
			'progress',
			{ backlog: -1, todo: 0, in_progress: 0, done: 0 }
		],
		['a count that is not whole', 'progress', { backlog: 0.5, todo: 0, in_progress: 0, done: 0 }],
		['no count of open decisions', 'openDecisions', undefined],
		['a negative count of open decisions', 'openDecisions', -1],
		['no comment count', 'commentCount', undefined],
		['a negative comment count', 'commentCount', -1],
		['no rank', 'rank', undefined],
		['an empty rank', 'rank', ''],
		['a rank that is not text', 'rank', 2],
		['a malformed ID', 'id', 'TL-0'],
		['a blank name', 'name', ' '],
		['an unknown column', 'column', 'later'],
		['a bad schedule', 'schedule', { start: '2026-11-05', due: '2026-11-04' }],
		['no colour', 'colour', undefined],
		['an unknown colour', 'colour', 'pink'],
		['a description, which a card leaves out', 'description', 'Text']
	])('refuses a card with %s', (_why, key, to) => {
		expect(isTicketCard(changed(card, key, to))).toBe(false);
	});
});

describe('isLevel', () => {
	it('takes a ticket level and the top level', () => {
		expect(isLevel(level)).toBe(true);
		expect(isLevel(top)).toBe(true);
	});

	it('takes a card with exactly as many open decisions as its level', () => {
		expect(isLevel(changed(level, 'decisions', { open: 1, decided: 5 }))).toBe(true);
	});

	it("takes two cards whose open decisions together are exactly their level's", () => {
		const both = {
			...level,
			parentProgress: { backlog: 9, todo: 9, in_progress: 200, done: 9 },
			decisions: { open: 2, decided: 5 },
			columns: {
				...level.columns,
				in_progress: {
					count: 120,
					cards: [card, { ...card, id: 'TL-8', rank: 'V003' }],
					next: '1.0.V003'
				}
			}
		};
		expect(isLevel(both)).toBe(true);
	});

	it('takes a card with exactly as many comments as its parent', () => {
		expect(isLevel(changed(level, 'parentCommentCount', 2))).toBe(true);
	});

	it("takes two cards whose comments together are exactly their parent's", () => {
		const both = {
			...level,
			parentProgress: { backlog: 9, todo: 9, in_progress: 200, done: 9 },
			parentCommentCount: 4,
			columns: {
				...level.columns,
				in_progress: {
					count: 120,
					cards: [card, { ...card, id: 'TL-8', rank: 'V003', openDecisions: 0 }],
					next: '1.0.V003'
				}
			}
		};
		expect(isLevel(both)).toBe(true);
	});

	it('takes a column whose count is exactly the cards it gives', () => {
		const whole = { ...level.columns, in_progress: { count: 1, cards: [card], next: null } };
		expect(isLevel(changed(level, 'columns', whole))).toBe(true);
	});

	it.each([
		['no trail', changed(level, 'trail', undefined)],
		['a trail step without a name', changed(level, 'trail', [{ id: 'TL-2' }])],
		[
			'a trail that does not end at its parent',
			changed(level, 'trail', [{ id: 'TL-2', name: 'Launch' }])
		],
		['a parent that is not a ticket', changed(level, 'parent', { id: 'TL-3' })],
		['no parent field', changed(level, 'parent', undefined)],
		['no comment count field', changed(level, 'parentCommentCount', undefined)],
		['no comment count under a parent', changed(level, 'parentCommentCount', null)],
		['no decision counts', changed(level, 'decisions', undefined)],
		['decision counts that are null', changed(level, 'decisions', null)],
		['a negative decided count', changed(level, 'decisions', { open: 2, decided: -1 })],
		[
			'a card with more open decisions than its level',
			changed(level, 'decisions', { open: 0, decided: 5 })
		],
		[
			"two cards with more open decisions together than their level's",
			{
				...level,
				// The progress leaves room for both cards, so only the decisions refuse it.
				parentProgress: { backlog: 9, todo: 9, in_progress: 200, done: 9 },
				decisions: { open: 1, decided: 5 },
				columns: {
					...level.columns,
					in_progress: {
						count: 120,
						cards: [card, { ...card, id: 'TL-8', rank: 'V003' }],
						next: '1.0.V003'
					}
				}
			}
		],
		[
			'a top-level card with more open decisions than the board',
			changed(top, 'columns', {
				...top.columns,
				in_progress: { count: 1, cards: [{ ...card, parent: null }], next: null }
			})
		],
		['a card with more comments than its parent', changed(level, 'parentCommentCount', 1)],
		[
			"two cards with more comments together than their parent's",
			{
				...level,
				// The progress leaves room for both cards, so only the comments refuse it.
				parentProgress: { backlog: 9, todo: 9, in_progress: 200, done: 9 },
				parentCommentCount: 3,
				columns: {
					...level.columns,
					in_progress: {
						count: 120,
						cards: [card, { ...card, id: 'TL-8', rank: 'V003', openDecisions: 0 }],
						next: '1.0.V003'
					}
				}
			}
		],
		['no progress field', changed(level, 'parentProgress', undefined)],
		['no progress under a parent', changed(level, 'parentProgress', null)],
		[
			'a progress with a stage missing',
			changed(level, 'parentProgress', { backlog: 2, todo: 2, in_progress: 121 })
		],
		[
			'a progress below what its cards count under them',
			changed(level, 'parentProgress', { backlog: 1, todo: 2, in_progress: 121, done: 3 })
		],
		[
			'a progress below the cards its columns hold',
			changed(level, 'parentProgress', { backlog: 2, todo: 2, in_progress: 120, done: 3 })
		],
		[
			'a trail step with a malformed ID',
			changed(level, 'trail', [{ id: 'TL-0', name: 'Launch' }, level.trail[1]])
		],
		['no columns', changed(level, 'columns', undefined)],
		[
			'a card under another parent',
			changed(level, 'columns', {
				...level.columns,
				in_progress: { count: 1, cards: [{ ...card, parent: 'TL-9' }], next: null }
			})
		],
		[
			'a card under a ticket at the top',
			changed(top, 'columns', {
				...top.columns,
				in_progress: { count: 1, cards: [card], next: null }
			})
		],
		...(['count', 'cards', 'next'] as const).map((key): [string, object] => [
			`a column with no ${key}`,
			changed(level, 'columns', { ...level.columns, done: changed(emptyColumn, key, undefined) })
		]),
		['a comment count at the top', changed(top, 'parentCommentCount', 4)],
		['a progress at the top', changed(top, 'parentProgress', level.parentProgress)],
		['a trail at the top', changed(top, 'trail', [{ id: 'TL-2', name: 'Launch' }])],
		['a column missing', changed(level, 'columns', { ...level.columns, done: undefined })],
		[
			'a count below the cards it gives',
			changed(level, 'columns', {
				...level.columns,
				in_progress: { count: 0, cards: [card], next: null }
			})
		],
		[
			'a card in the wrong column',
			changed(level, 'columns', { ...level.columns, todo: { count: 1, cards: [card], next: null } })
		],
		[
			'a cursor that is not text',
			changed(level, 'columns', {
				...level.columns,
				in_progress: { count: 120, cards: [card], next: 5 }
			})
		]
	])('refuses a level with %s', (_why, value) => {
		expect(isLevel(value)).toBe(false);
	});
});

describe('isColumnPage', () => {
	it('takes a page, and the last page', () => {
		expect(isColumnPage({ cards: [card], next: '1.0.V002' })).toBe(true);
		expect(isColumnPage({ cards: [], next: null })).toBe(true);
	});

	it.each([
		['no cards', { next: null }],
		['a card that is not one', { cards: [{ id: 'TL-7' }], next: null }],
		['no cursor', { cards: [] }],
		['an empty cursor', { cards: [], next: '' }]
	])('refuses a page with %s', (_why, value) => {
		expect(isColumnPage(value)).toBe(false);
	});
});

describe('isCommentPage', () => {
	it('takes a page, and the last page', () => {
		expect(isCommentPage({ comments: [comment], next: 'C-9' })).toBe(true);
		expect(isCommentPage({ comments: [], next: null })).toBe(true);
	});

	it.each([
		[
			'a comment without its ticket name',
			{ comments: [changed(comment, 'ticketName', undefined)], next: null }
		],
		['a blank ticket name', { comments: [changed(comment, 'ticketName', ' ')], next: null }],
		['a comment that is not one', { comments: [changed(comment, 'at', 'yesterday')], next: null }],
		['a cursor that is not a comment ID', { comments: [comment], next: 'TL-9' }],
		['a cursor that is not the last comment', { comments: [comment], next: 'C-1' }],
		['a cursor after no comments', { comments: [], next: 'C-9' }],
		['no cursor', { comments: [comment] }]
	])('refuses a page with %s', (_why, value) => {
		expect(isCommentPage(value)).toBe(false);
	});
});
