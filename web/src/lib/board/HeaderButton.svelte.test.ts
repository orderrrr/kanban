// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import HeaderButtonWithIcon from './HeaderButtonWithIcon.test.svelte';

describe('a header button', () => {
	it('is named by its label, shows it as a tip, and names what it controls', () => {
		render(HeaderButtonWithIcon, { expanded: false, onToggle: () => {} });
		const button = screen.getByRole('button', { name: 'Notes, 3' });
		expect(button.getAttribute('title')).toBe('Notes, 3');
		expect(button.getAttribute('aria-controls')).toBe('notes-panel');
		expect(button.getAttribute('aria-expanded')).toBe('false');
		expect(button.hasAttribute('data-opens-sidebar')).toBe(true);
		expect(button.textContent?.trim()).toBe('3');
	});

	it('says when what it controls is open', () => {
		render(HeaderButtonWithIcon, { expanded: true, onToggle: () => {} });
		expect(screen.getByRole('button').getAttribute('aria-expanded')).toBe('true');
	});

	it('asks its owner to open or close what it controls when pressed', async () => {
		const onToggle = vi.fn();
		render(HeaderButtonWithIcon, { expanded: false, onToggle });
		await fireEvent.click(screen.getByRole('button'));
		expect(onToggle).toHaveBeenCalledTimes(1);
	});
});
