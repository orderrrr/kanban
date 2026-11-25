// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import SmallButtonWithFocus from './SmallButtonWithFocus.test.svelte';

describe('a small button', () => {
	it('shows its words and does its action when pressed', async () => {
		const onclick = vi.fn();
		render(SmallButtonWithFocus, { onclick });
		await fireEvent.click(screen.getByRole('button', { name: 'Edit' }));
		expect(onclick).toHaveBeenCalledTimes(1);
	});

	it('is disabled while what it asked for is under way, so a browser takes no press', () => {
		render(SmallButtonWithFocus, { disabled: true, onclick: () => {} });
		expect(screen.getByRole('button', { name: 'Edit' }).hasAttribute('disabled')).toBe(true);
	});

	it('carries the names its owner gives it', () => {
		render(SmallButtonWithFocus, { onclick: () => {} });
		const button = screen.getByRole('button', { name: 'Edit' });
		expect(button.getAttribute('aria-describedby')).toBe('note');
		expect(button.getAttribute('type')).toBe('button');
	});

	it('takes focus when its owner gives it back', async () => {
		render(SmallButtonWithFocus, { onclick: () => {} });
		await fireEvent.click(screen.getByRole('button', { name: 'Back' }));
		expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Edit' }));
	});
});
