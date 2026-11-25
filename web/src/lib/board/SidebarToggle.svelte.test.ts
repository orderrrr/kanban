// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import SidebarToggleWithWord from './SidebarToggleWithWord.test.svelte';

describe('a sidebar toggle', () => {
	it('shows what its owner gives it, and names the sidebar it controls', () => {
		render(SidebarToggleWithWord, { expanded: false, onToggle: () => {} });
		const button = screen.getByRole('button', { name: 'Notes 3' });
		expect(button.getAttribute('aria-controls')).toBe('notes-panel');
		expect(button.getAttribute('aria-expanded')).toBe('false');
		expect(button.hasAttribute('data-opens-sidebar')).toBe(true);
	});

	it('says when its sidebar is open', () => {
		render(SidebarToggleWithWord, { expanded: true, onToggle: () => {} });
		expect(screen.getByRole('button').getAttribute('aria-expanded')).toBe('true');
	});

	it('takes the name its owner gives it over what it shows', () => {
		render(SidebarToggleWithWord, { expanded: false, label: 'Notes, 3', onToggle: () => {} });
		expect(screen.getByRole('button', { name: 'Notes, 3' })).toBeTruthy();
	});

	it('asks its owner to open or close the sidebar when pressed', async () => {
		const onToggle = vi.fn();
		render(SidebarToggleWithWord, { expanded: false, onToggle });
		await fireEvent.click(screen.getByRole('button'));
		expect(onToggle).toHaveBeenCalledTimes(1);
	});
});
