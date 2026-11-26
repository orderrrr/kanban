// @vitest-environment jsdom
import { render, screen } from '@testing-library/svelte';
import { describe, expect, it } from 'vitest';
import type { TicketColour } from '../types';
import { ticketColours } from '../types';
import type { ShownCard } from './level';
import { ticketTints } from './stages';
import TicketCard from './TicketCard.svelte';

function card(colour: TicketColour | null, due: string | null = null): ShownCard {
	return {
		id: 'TL-7',
		name: 'Painted',
		column: 'todo',
		schedule: due === null ? null : { start: '2026-11-01', due },
		parent: null,
		colour,
		progress: { backlog: 0, todo: 0, in_progress: 0, done: 0 },
		commentCount: 0,
		openDecisions: 0
	};
}

// Renders the card and gives its tint and border colours, as its style sets them.
function tintOf(shown: ShownCard): { tint: string; border: string } {
	render(TicketCard, {
		ticket: shown,
		selected: false,
		today: '2026-11-26',
		onEdit: async () => true,
		onMoveKey: () => {},
		onOpen: () => {},
		onCardDecisions: () => {}
	});
	const article = screen.getByRole('article', { name: /^TL-7 / });
	return {
		tint: article.style.getPropertyValue('--card-tint'),
		border: article.style.getPropertyValue('--card-border')
	};
}

describe("a card's colour", () => {
	it.each(ticketColours)('tints a %s card with its tint and border', (colour) => {
		expect(tintOf(card(colour))).toEqual(ticketTints[colour]);
	});

	it('leaves a card with no colour as it was', () => {
		expect(tintOf(card(null))).toEqual({ tint: '', border: '' });
	});

	it('keeps the tint on an overdue card', () => {
		const overdue = card('blue', '2026-11-20');
		expect(tintOf(overdue)).toEqual(ticketTints.blue);
		expect(screen.getByText('Overdue')).toBeTruthy();
	});
});
