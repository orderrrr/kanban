import type { Ticket } from '../types';

// The header's trail of the places above the open ticket. It stays on one
// line: it always shows the open ticket's parent, and hides the places above
// the parent behind a "…" button. The rule is fixed, not measured from the
// width, so the header does not change as the window changes.

// The trail needs only a ticket's ID and name.
export type Step = Pick<Ticket, 'id' | 'name'>;

// A place the trail leads to: all tickets, or a ticket above the open one.
export type Place = { kind: 'all' } | { kind: 'ticket'; step: Step };

// What the trail shows in a row before the open ticket: a place, or the "…"
// button that stands for the hidden places.
export type Shown = Place | { kind: 'more' };

// What all tickets is called where its link is shown: the trail itself has
// room on a phone only for "All", and the list of hidden steps has room for
// the whole name.
export type AllLabel = 'All' | 'All tickets';

// Gives what tells a place, or "…", apart from the others in a row of them.
export function keyOf(item: Shown): string {
	return item.kind === 'ticket' ? item.step.id : item.kind;
}

// Splits the places above the open ticket into those hidden behind "…" and
// what the trail shows, each from the top level down. `steps` are the tickets
// above the open one; all tickets comes before them. A desktop shows all
// tickets, "…" and the parent; a phone shows "…" and the parent. With no
// place to hide, there is no "…".
export function trailParts(steps: Step[], phone: boolean): { hidden: Place[]; shown: Shown[] } {
	const tickets = steps.map((step): Place => ({ kind: 'ticket', step }));
	const parent = tickets.at(-1);
	// On a top-level ticket, all tickets is the parent.
	if (parent === undefined) return { hidden: [], shown: [{ kind: 'all' }] };
	const between = tickets.slice(0, -1);
	const hidden: Place[] = phone ? [{ kind: 'all' }, ...between] : between;
	const shownFirst: Shown[] = phone ? [] : [{ kind: 'all' }];
	const more: Shown[] = hidden.length > 0 ? [{ kind: 'more' }] : [];
	return { hidden, shown: [...shownFirst, ...more, parent] };
}
