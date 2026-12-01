import { describe, expect, it } from 'vitest';
import { trailParts, type Place, type Shown } from './trail';

const all: Place = { kind: 'all' };
const more: Shown = { kind: 'more' };

function ticket(level: number): Place {
	return { kind: 'ticket', step: { id: `TL-${level}`, name: `Ticket ${level}` } };
}

function steps(count: number) {
	return Array.from({ length: count }, (_, index) => ({
		id: `TL-${index + 1}`,
		name: `Ticket ${index + 1}`
	}));
}

describe('trailParts on a desktop', () => {
	it('shows all tickets, "…" and the parent, and hides every step between them in "…"', () => {
		expect(trailParts(steps(4), false)).toEqual({
			hidden: [ticket(1), ticket(2), ticket(3)],
			shown: [all, more, ticket(4)]
		});
	});

	it('hides nothing, and shows no "…", when the parent is the only step under all tickets', () => {
		expect(trailParts(steps(1), false)).toEqual({ hidden: [], shown: [all, ticket(1)] });
	});

	it('hides one step when there is one between all tickets and the parent', () => {
		expect(trailParts(steps(2), false)).toEqual({
			hidden: [ticket(1)],
			shown: [all, more, ticket(2)]
		});
	});

	it('shows only all tickets on a top-level ticket', () => {
		expect(trailParts([], false)).toEqual({ hidden: [], shown: [all] });
	});
});

describe('trailParts on a phone', () => {
	it('shows "…" and the parent, and hides all tickets and every step above the parent in "…"', () => {
		expect(trailParts(steps(3), true)).toEqual({
			hidden: [all, ticket(1), ticket(2)],
			shown: [more, ticket(3)]
		});
	});

	it('hides all tickets when it is the only place above the parent', () => {
		expect(trailParts(steps(1), true)).toEqual({ hidden: [all], shown: [more, ticket(1)] });
	});

	it('hides nothing on a top-level ticket, where all tickets is the parent', () => {
		expect(trailParts([], true)).toEqual({ hidden: [], shown: [all] });
	});
});
