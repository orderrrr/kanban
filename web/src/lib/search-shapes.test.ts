import { describe, expect, it } from 'vitest';
import {
	isSearchPage,
	isTicketColour,
	searchQueryCharsMax,
	searchQueryCharsMin,
	searchResultsMax,
	snippetCharsMax,
	textCharsMax,
	ticketColours
} from './types';

// These are whole values of each shape, as the server answers. Each test
// changes one part to something the check must refuse.
const byName = {
	ticketId: 'TL-131',
	ticketName: 'Nightly backup script',
	column: 'done',
	match: { in: 'name', marks: [[8, 21]] }
};
const byId = {
	ticketId: 'TL-162',
	ticketName: 'Archive old logs',
	column: 'in_progress',
	match: { in: 'id', marks: [[0, 6]] }
};
const byDescription = {
	ticketId: 'TL-112',
	ticketName: 'Weekly report',
	column: 'done',
	match: { in: 'description', text: '…runs with the backup script…', marks: [[15, 28]] }
};
const byComment = {
	ticketId: 'TL-170',
	ticketName: 'Disk alerts',
	column: 'todo',
	match: {
		in: 'comment',
		text: 'changed backup.sh to wait',
		marks: [
			[8, 14],
			[21, 25]
		],
		commentId: 'C-412',
		at: '2026-11-25T15:42:49.000Z'
	}
};

function page(...results: unknown[]): unknown {
	return { results, capped: false };
}

// Returns a page of `byDescription`, with its match changed by `change`.
function withMatch(change: Record<string, unknown>): unknown {
	return page({ ...byDescription, match: { ...byDescription.match, ...change } });
}

describe('the ticket colours', () => {
	it('are six, by name', () => {
		expect(ticketColours).toEqual(['red', 'orange', 'yellow', 'green', 'blue', 'purple']);
	});

	it('take each colour name and nothing else', () => {
		for (const colour of ticketColours) expect(isTicketColour(colour)).toBe(true);
		for (const other of ['Red', 'pink', '', null, 0, undefined]) {
			expect(isTicketColour(other)).toBe(false);
		}
	});
});

describe('the search limits', () => {
	it('are 3 to 100 query characters, 50 results and 160 snippet characters', () => {
		expect([searchQueryCharsMin, searchQueryCharsMax]).toEqual([3, 100]);
		expect(searchResultsMax).toBe(50);
		expect(snippetCharsMax).toBe(160);
	});
});

describe('a search page', () => {
	it('takes a match of each kind, and no results', () => {
		expect(isSearchPage(page(byName, byId, byDescription, byComment))).toBe(true);
		expect(isSearchPage(page())).toBe(true);
	});

	it('takes searchResultsMax results, and refuses one more', () => {
		const many = (count: number) =>
			Array.from({ length: count }, (_, index) => ({ ...byName, ticketId: `TL-${index + 1}` }));
		expect(isSearchPage(page(...many(searchResultsMax)))).toBe(true);
		expect(isSearchPage(page(...many(searchResultsMax + 1)))).toBe(false);
	});

	it('refuses two results for one ticket', () => {
		expect(isSearchPage(page(byName, { ...byDescription, ticketId: byName.ticketId }))).toBe(false);
	});

	it('refuses a result with a bad ticket, name or column', () => {
		expect(isSearchPage(page({ ...byName, ticketId: 'C-1' }))).toBe(false);
		expect(isSearchPage(page({ ...byName, ticketName: '' }))).toBe(false);
		expect(isSearchPage(page({ ...byName, ticketName: 'x'.repeat(textCharsMax + 1) }))).toBe(false);
		expect(isSearchPage(page({ ...byName, column: 'review' }))).toBe(false);
	});

	it('refuses an unknown kind of match', () => {
		expect(isSearchPage(page({ ...byName, match: { in: 'trail', marks: [[0, 1]] } }))).toBe(false);
		expect(isSearchPage(page({ ...byName, match: null }))).toBe(false);
	});

	it('takes marks inside the text, in order, and refuses any other', () => {
		// The marks count characters, so an emoji is one.
		expect(isSearchPage(withMatch({ text: '🙂 restart', marks: [[2, 9]] }))).toBe(true);
		expect(isSearchPage(withMatch({ text: '🙂 restart', marks: [[2, 10]] }))).toBe(false);
		expect(isSearchPage(withMatch({ marks: [] }))).toBe(false);
		expect(isSearchPage(withMatch({ marks: [[3, 3]] }))).toBe(false);
		expect(isSearchPage(withMatch({ marks: [[-1, 2]] }))).toBe(false);
		expect(isSearchPage(withMatch({ marks: [[1.5, 2]] }))).toBe(false);
		expect(isSearchPage(withMatch({ marks: [[1, 2, 3]] }))).toBe(false);
		expect(
			isSearchPage(
				withMatch({
					marks: [
						[5, 9],
						[1, 3]
					]
				})
			)
		).toBe(false);
		expect(
			isSearchPage(
				withMatch({
					marks: [
						[1, 5],
						[4, 9]
					]
				})
			)
		).toBe(false);
	});

	it('takes a mark that starts where the one before it ends', () => {
		const touching = [
			[1, 5],
			[5, 9]
		];
		expect(isSearchPage(withMatch({ marks: touching }))).toBe(true);
	});

	it('takes marks on the name and the ID only within them', () => {
		expect(isSearchPage(page({ ...byName, match: { in: 'name', marks: [[0, 21]] } }))).toBe(true);
		expect(isSearchPage(page({ ...byName, match: { in: 'name', marks: [[0, 22]] } }))).toBe(false);
		expect(isSearchPage(page({ ...byId, match: { in: 'id', marks: [[0, 7]] } }))).toBe(false);
	});

	it('takes a snippet of snippetCharsMax characters, and refuses one more or none', () => {
		const text = (count: number) => 'a'.repeat(count);
		expect(isSearchPage(withMatch({ text: text(snippetCharsMax) }))).toBe(true);
		expect(isSearchPage(withMatch({ text: text(snippetCharsMax + 1) }))).toBe(false);
		expect(isSearchPage(withMatch({ text: '', marks: [[0, 1]] }))).toBe(false);
	});

	it('refuses a comment match with a bad or missing comment ID or time', () => {
		const { commentId, at, ...withoutBoth } = byComment.match;
		expect(isSearchPage(page({ ...byComment, match: { ...withoutBoth, at } }))).toBe(false);
		expect(isSearchPage(page({ ...byComment, match: { ...withoutBoth, commentId } }))).toBe(false);
		const comment = byComment.match;
		expect(isSearchPage(page({ ...byComment, match: { ...comment, commentId: 'TL-1' } }))).toBe(
			false
		);
		expect(isSearchPage(page({ ...byComment, match: { ...comment, at: '25/11/2026' } }))).toBe(
			false
		);
	});

	it('refuses a page without its results', () => {
		expect(isSearchPage({ capped: false })).toBe(false);
		expect(isSearchPage({ results: null, capped: false })).toBe(false);
		expect(isSearchPage(null)).toBe(false);
	});

	it('takes a page that stopped at the cap, and refuses one that does not say', () => {
		expect(isSearchPage({ results: [byName], capped: true })).toBe(true);
		expect(isSearchPage({ results: [byName] })).toBe(false);
		expect(isSearchPage({ results: [byName], capped: 'yes' })).toBe(false);
		expect(isSearchPage({ results: [byName], capped: null })).toBe(false);
	});
});
