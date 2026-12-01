// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import type { Ticket } from '../types';
import Description from './Description.svelte';

const ticket: Ticket = {
	id: 'TL-1',
	name: 'Login page',
	column: 'todo',
	schedule: null,
	parent: null,
	description: 'Needs the session store.',
	colour: null
};

function renderDescription(description = ticket.description): void {
	render(Description, {
		ticket: { ...ticket, description },
		onEdit: vi.fn(async () => true),
		folds: false
	});
}

// Finds the element that the box points to with `aria-describedby`.
function boxHint(): HTMLElement {
	const box = screen.getByLabelText('Description');
	const id = box.getAttribute('aria-describedby');
	const hint = id === null ? null : document.getElementById(id);
	expect(hint).not.toBeNull();
	return hint!;
}

describe('the description hint', () => {
	it('shows no hint while the text is only shown', () => {
		renderDescription();
		expect(screen.queryByText(/Esc cancels/)).toBeNull();
		expect(screen.queryByText(/Click the text to edit/)).toBeNull();
		expect(screen.queryByText(/Tap outside to save/)).toBeNull();
	});

	it('points the open box to a hint that holds the key text and the touch text', async () => {
		renderDescription();
		await fireEvent.click(screen.getByRole('button', { name: 'Edit the description' }));
		const hint = boxHint();
		expect(hint.textContent).toContain('Cmd+Enter saves · Esc cancels');
		expect(hint.textContent).toContain('Tap outside to save');
	});

	it('shows the hint under a box opened from "Add a description"', async () => {
		renderDescription('');
		await fireEvent.click(screen.getByRole('button', { name: 'Add a description' }));
		expect(boxHint().textContent).toContain('Cmd+Enter saves · Esc cancels');
	});

	it('takes the hint away when the box closes', async () => {
		renderDescription();
		await fireEvent.click(screen.getByRole('button', { name: 'Edit the description' }));
		await fireEvent.keyDown(screen.getByLabelText('Description'), { key: 'Escape' });
		await screen.findByRole('button', { name: 'Edit the description' });
		expect(screen.queryByText(/Esc cancels/)).toBeNull();
	});
});
