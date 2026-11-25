import type { CommentPage, PagedComment } from '../types';

// This is the comments sidebar's element ID, which the Comments button
// controls.
export const commentsSidebarId = 'comments-panel';

// This is the comments sidebar's width beside the board.
export const commentsSidebarWidth = 360;

// What the comments sidebar holds: the pages of one ticket's comments loaded
// so far, those of every ticket below it included, newest first as the `Api`
// gives them, and the cursor for older ones, or null when all are loaded.
export interface CommentPages {
	ticketId: string;
	comments: PagedComment[];
	next: string | null;
}

export function commentPagesFrom(ticketId: string, page: CommentPage): CommentPages {
	return { ticketId, comments: page.comments, next: page.next };
}

// Gives the loaded comments oldest first, as the sidebar lists them.
export function oldestFirst(pages: CommentPages): PagedComment[] {
	return pages.comments.toReversed();
}

// An older page goes after the loaded comments. A comment already there is
// skipped, as a read again can bring one twice.
export function withOlderPage(pages: CommentPages, page: CommentPage): CommentPages {
	const known = new Set(pages.comments.map((comment) => comment.id));
	const added = page.comments.filter((comment) => !known.has(comment.id));
	return { ...pages, comments: [...pages.comments, ...added], next: page.next };
}
