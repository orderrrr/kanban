import { describe, expect, it } from 'vitest';
import type { PagedComment } from '../types';
import { commentPagesFrom, oldestFirst, withOlderPage } from './comment-pages';

function comment(number: number, ticketId = 'TL-1'): PagedComment {
	return {
		id: `C-${number}`,
		ticketId,
		ticketName: `Name of ${ticketId}`,
		text: `Note ${number}`,
		at: '2026-11-24T09:00:00.000Z'
	};
}

function ids(comments: PagedComment[]): string[] {
	return comments.map((each) => each.id);
}

// The first page of TL-1's comments: C-5, C-4 (on TL-2) and C-3, with older
// ones still to load.
const first = commentPagesFrom('TL-1', {
	comments: [comment(5), comment(4, 'TL-2'), comment(3)],
	next: 'C-3'
});

describe('the comment pages', () => {
	it('keep the first page newest first, and give them oldest first to show', () => {
		expect(first.ticketId).toBe('TL-1');
		expect(ids(first.comments)).toEqual(['C-5', 'C-4', 'C-3']);
		expect(ids(oldestFirst(first))).toEqual(['C-3', 'C-4', 'C-5']);
		expect(first.next).toBe('C-3');
	});

	it('add an older page after the loaded ones, skipping any already there', () => {
		const pages = withOlderPage(first, {
			comments: [comment(3), comment(2), comment(1)],
			next: null
		});
		expect(ids(pages.comments)).toEqual(['C-5', 'C-4', 'C-3', 'C-2', 'C-1']);
		expect(pages.next).toBeNull();
	});
});
