import type { Decision, DecisionCounts, DecisionPage, DecisionTab } from '../types';
import { decisionNumber } from '../types';

// A pane shows the decisions of the open level (its ticket, or the whole
// board at the top), or of one card's ticket, whose name is in the pane's
// title.
export type DecisionScope =
	{ of: 'level'; ticketId: string | null } | { of: 'card'; ticketId: string; ticketName: string };

// This is the pane's element ID, which the header's button controls.
export const decisionsPaneId = 'decisions-pane';

// This finds the controls that open the pane, each marked `data-opens-pane`:
// the header's button and a card's "Waiting on a decision". A press on one
// opens the pane, which closes the comments sidebar itself.
export const paneOpeners = '[data-opens-pane]';

// A tab's loaded pages hold its decisions in the tab's order, with the cursor
// for more, or null when all are loaded.
export interface DecisionList {
	decisions: Decision[];
	next: string | null;
}

// The pane holds its scope, the tab it shows, each tab's loaded pages (null
// until its first page comes) and the scope's counts (null until a page gives
// them). Opening another scope starts from empty pages. A decide or a reopen
// changes nothing here: the read after the server's change event brings it
// (Web 4.1).
export interface DecisionPaneState {
	scope: DecisionScope;
	tab: DecisionTab;
	lists: Record<DecisionTab, DecisionList | null>;
	counts: DecisionCounts | null;
}

// Gives a pane opened on `scope`: the open tab, with nothing read yet.
export function paneOpened(scope: DecisionScope): DecisionPaneState {
	return { scope, tab: 'open', lists: { open: null, decided: null }, counts: null };
}

// Gives the pane showing `tab`. Both tabs keep their loaded pages.
export function withTab(pane: DecisionPaneState, tab: DecisionTab): DecisionPaneState {
	return { ...pane, tab };
}

// Gives the pane with `page` of `tab` added after the loaded decisions. A
// decision already shown is skipped, as a read again can bring one twice. The
// page's counts replace the pane's.
export function withDecisionPage(
	pane: DecisionPaneState,
	tab: DecisionTab,
	page: DecisionPage
): DecisionPaneState {
	const loaded = pane.lists[tab]?.decisions ?? [];
	const known = new Set(loaded.map((decision) => decision.id));
	const added = page.decisions.filter((decision) => !known.has(decision.id));
	const list = { decisions: [...loaded, ...added], next: page.next };
	return { ...pane, lists: { ...pane.lists, [tab]: list }, counts: page.counts };
}

// Gives the pane with `tab`'s loaded pages replaced by `pages`, read again in
// order after a change on the server (at least one page; the caller reads
// until it passes the old cursor): what the server gives wins, so a
// decision decided or reopened elsewhere leaves or joins the tab. The scope
// and the tab shown stay. The last page's counts replace the pane's.
export function withTabRead(
	pane: DecisionPaneState,
	tab: DecisionTab,
	pages: [DecisionPage, ...DecisionPage[]]
): DecisionPaneState {
	return pages.reduce((read, page) => withDecisionPage(read, tab, page), {
		...pane,
		lists: { ...pane.lists, [tab]: null }
	});
}

// Says whether a read again of `tab` that has got to the cursor `at` has
// reached the tab's old cursor `old`, so it has read as far as was loaded.
// Open runs up the decision numbers and Decided down them. A tab loaded to its
// end (`old` null) is read to its end.
export function reachesCursor(at: string, old: string | null, tab: DecisionTab): boolean {
	if (old === null) return false;
	const order = tab === 'open' ? 1 : -1;
	return order * (decisionNumber(at) - decisionNumber(old)) >= 0;
}
