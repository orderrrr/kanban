// @vitest-environment jsdom
import { render, screen, within } from '@testing-library/svelte';
import { createRawSnippet } from 'svelte';
import { describe, expect, it } from 'vitest';
import PageHeader from './PageHeader.svelte';

// The step marked as the current page, read as a whole.
function currentStep(): string | undefined {
	return trail()
		.getByText((_content, element) => element?.getAttribute('aria-current') === 'page')
		.textContent?.replace(/\s+/g, ' ')
		.trim();
}

function trail() {
	return within(screen.getByRole('navigation', { name: 'Where you are' }));
}

describe('PageHeader', () => {
	it('at the top, shows all tickets as where you are, with nothing to follow', () => {
		render(PageHeader, { steps: [], current: null, actions: null });
		expect(trail().queryAllByRole('link')).toHaveLength(0);
		expect(trail().getByText('All tickets').getAttribute('aria-current')).toBe('page');
		expect(screen.getByRole('heading', { level: 1, name: 'All tickets' })).toBeTruthy();
	});

	it('on a ticket, links each step above it by name, with its ID, and ends at the ticket', () => {
		render(PageHeader, {
			steps: [
				{ id: 'TL-2', name: 'Kanban' },
				{ id: 'TL-3', name: 'Login page' }
			],
			current: { id: 'TL-6', name: 'Develop with tests' },
			actions: null
		});
		const links = trail().getAllByRole('link');
		expect(links.map((link) => [link.textContent, link.getAttribute('href')])).toEqual([
			['All tickets', '#'],
			['Kanban TL-2', '#TL-2'],
			['Login page TL-3', '#TL-3']
		]);
		expect(currentStep()).toBe('Develop with tests TL-6');
		expect(trail().queryByRole('link', { name: /Develop with tests/ })).toBeNull();
		// The ticket's own heading is the view's, not the header's.
		expect(screen.queryByRole('heading', { level: 1 })).toBeNull();
	});

	it('on a top-level ticket, links only all tickets, and ends at the ticket', () => {
		render(PageHeader, { steps: [], current: { id: 'TL-2', name: 'Kanban' }, actions: null });
		expect(
			trail()
				.getAllByRole('link')
				.map((link) => [link.textContent, link.getAttribute('href')])
		).toEqual([['All tickets', '#']]);
		expect(currentStep()).toBe('Kanban TL-2');
		expect(trail().queryByRole('link', { name: /Kanban/ })).toBeNull();
	});

	it("shows the view's own controls at its end", () => {
		const actions = createRawSnippet(() => ({
			render: () => '<button type="button">Comments 3</button>'
		}));
		render(PageHeader, { steps: [], current: { id: 'TL-2', name: 'Kanban' }, actions });
		expect(screen.getByRole('button', { name: 'Comments 3' })).toBeTruthy();
	});
});
