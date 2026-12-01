// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { createRawSnippet } from 'svelte';
import { afterEach, describe, expect, it } from 'vitest';
import { escapeIsFree } from './overlay-keys';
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

// Gives each link's text and address, in order.
function textAndAddress(links: HTMLElement[]): [string | null, string | null][] {
	return links.map((link) => [link.textContent, link.getAttribute('href')]);
}

// Gives the trail's links. The tests call it while the list of hidden steps
// is closed, so it holds none of them.
function linksShown(): [string | null, string | null][] {
	return textAndAddress(trail().getAllByRole('link'));
}

// Gives the links in the open list of hidden steps.
function linksHidden(): [string | null, string | null][] {
	return textAndAddress(
		within(screen.getByRole('list', { name: 'Hidden steps' })).getAllByRole('link')
	);
}

function hiddenStepsButton(): HTMLElement {
	return trail().getByRole('button', { name: 'Hidden steps' });
}

// The ticket is four levels down, with two steps between all tickets and its parent.
const stepsDeep = [
	{ id: 'TL-2', name: 'Kanban' },
	{ id: 'TL-3', name: 'Web' },
	{ id: 'TL-4', name: 'Login page' }
];
const currentDeep = { id: 'TL-6', name: 'Develop with tests' };

describe('PageHeader', () => {
	it('at the top, shows all tickets as where you are, with nothing to follow', () => {
		render(PageHeader, { steps: [], current: null, actions: null, live: true });
		expect(trail().queryAllByRole('link')).toHaveLength(0);
		expect(trail().getByText('All tickets').getAttribute('aria-current')).toBe('page');
		expect(screen.getByRole('heading', { level: 1, name: 'All tickets' })).toBeTruthy();
	});

	it('on a ticket, links all tickets and the parent by name, with its ID, and ends at the ticket', () => {
		render(PageHeader, {
			steps: [
				{ id: 'TL-2', name: 'Kanban' },
				{ id: 'TL-3', name: 'Login page' }
			],
			current: { id: 'TL-6', name: 'Develop with tests' },
			actions: null,
			live: true
		});
		expect(linksShown()).toEqual([
			['All tickets', '#'],
			['Login page TL-3', '#TL-3']
		]);
		expect(currentStep()).toBe('Develop with tests TL-6');
		expect(trail().queryByRole('link', { name: /Develop with tests/ })).toBeNull();
		// The ticket's own heading is the view's, not the header's.
		expect(screen.queryByRole('heading', { level: 1 })).toBeNull();
	});

	it('on a ticket with steps between all tickets and the parent, hides them behind "…"', async () => {
		render(PageHeader, { steps: stepsDeep, current: currentDeep, actions: null, live: true });
		const more = hiddenStepsButton();
		expect(more.getAttribute('aria-expanded')).toBe('false');
		expect(screen.queryByRole('list', { name: 'Hidden steps' })).toBeNull();
		await fireEvent.click(more);
		expect(more.getAttribute('aria-expanded')).toBe('true');
		expect(linksHidden()).toEqual([
			['Kanban TL-2', '#TL-2'],
			['Web TL-3', '#TL-3']
		]);
	});

	it('on a ticket whose parent is a top-level ticket, shows no "…"', () => {
		render(PageHeader, {
			steps: [{ id: 'TL-2', name: 'Kanban' }],
			current: { id: 'TL-6', name: 'Develop with tests' },
			actions: null,
			live: true
		});
		expect(trail().queryByRole('button')).toBeNull();
	});

	it('closes the hidden steps on Escape, and gives focus back to "…"', async () => {
		render(PageHeader, { steps: stepsDeep, current: currentDeep, actions: null, live: true });
		const more = hiddenStepsButton();
		await fireEvent.click(more);
		const link = within(screen.getByRole('list', { name: 'Hidden steps' })).getByRole('link', {
			name: /Kanban/
		});
		link.focus();
		await fireEvent.keyDown(link, { key: 'Escape' });
		expect(screen.queryByRole('list', { name: 'Hidden steps' })).toBeNull();
		expect(more.getAttribute('aria-expanded')).toBe('false');
		expect(document.activeElement).toBe(more);
	});

	it('takes the Escape that closes the hidden steps, so an open sidebar stays open', async () => {
		render(PageHeader, { steps: stepsDeep, current: currentDeep, actions: null, live: true });
		await fireEvent.click(hiddenStepsButton());
		// A sidebar hears Escape on the window as it bubbles, and closes only
		// on an Escape nothing else has taken.
		let sidebarSawFree = true;
		const sidebar = (event: KeyboardEvent) => (sidebarSawFree = escapeIsFree(event));
		window.addEventListener('keydown', sidebar);
		await fireEvent.keyDown(hiddenStepsButton(), { key: 'Escape' });
		window.removeEventListener('keydown', sidebar);
		expect(screen.queryByRole('list', { name: 'Hidden steps' })).toBeNull();
		expect(sidebarSawFree).toBe(false);
	});

	it('closes the hidden steps on a press outside, which does nothing else', async () => {
		render(PageHeader, { steps: stepsDeep, current: currentDeep, actions: null, live: true });
		await fireEvent.click(hiddenStepsButton());
		const outside = await fireEvent.pointerDown(document.body, { button: 0, isPrimary: true });
		expect(outside).toBe(false);
		expect(screen.queryByRole('list', { name: 'Hidden steps' })).toBeNull();
	});

	it('keeps the hidden steps open on a press inside them', async () => {
		render(PageHeader, { steps: stepsDeep, current: currentDeep, actions: null, live: true });
		await fireEvent.click(hiddenStepsButton());
		const list = screen.getByRole('list', { name: 'Hidden steps' });
		await fireEvent.pointerDown(within(list).getAllByRole('link')[0]!, {
			button: 0,
			isPrimary: true
		});
		expect(screen.queryByRole('list', { name: 'Hidden steps' })).not.toBeNull();
	});

	it('closes the hidden steps when one is chosen', async () => {
		render(PageHeader, { steps: stepsDeep, current: currentDeep, actions: null, live: true });
		await fireEvent.click(hiddenStepsButton());
		const list = screen.getByRole('list', { name: 'Hidden steps' });
		await fireEvent.click(within(list).getByRole('link', { name: /Web/ }));
		expect(screen.queryByRole('list', { name: 'Hidden steps' })).toBeNull();
	});

	describe('on a phone', () => {
		afterEach(() => {
			window.innerWidth = 1024;
		});

		it('shows only the parent and the ticket, with all tickets behind "…"', async () => {
			window.innerWidth = 699;
			render(PageHeader, { steps: stepsDeep, current: currentDeep, actions: null, live: true });
			expect(linksShown()).toEqual([['Login page TL-4', '#TL-4']]);
			expect(currentStep()).toBe('Develop with tests TL-6');
			await fireEvent.click(hiddenStepsButton());
			expect(linksHidden()).toEqual([
				['All tickets', '#'],
				['Kanban TL-2', '#TL-2'],
				['Web TL-3', '#TL-3']
			]);
		});

		it('on a top-level ticket, shows all tickets and the ticket, with no "…"', () => {
			window.innerWidth = 699;
			render(PageHeader, {
				steps: [],
				current: { id: 'TL-2', name: 'Kanban' },
				actions: null,
				live: true
			});
			expect(linksShown()).toEqual([['All tickets', '#']]);
			expect(trail().queryByRole('button')).toBeNull();
		});
	});

	it('on a top-level ticket, links only all tickets, and ends at the ticket', () => {
		render(PageHeader, {
			steps: [],
			current: { id: 'TL-2', name: 'Kanban' },
			actions: null,
			live: true
		});
		expect(linksShown()).toEqual([['All tickets', '#']]);
		expect(currentStep()).toBe('Kanban TL-2');
		expect(trail().queryByRole('link', { name: /Kanban/ })).toBeNull();
	});

	it('says when the board is not live', () => {
		render(PageHeader, { steps: [], current: null, actions: null, live: false });
		expect(screen.getByRole('status').textContent).toBe('Not live: reconnecting…');
	});

	it('says nothing of the board while it is live', () => {
		render(PageHeader, { steps: [], current: null, actions: null, live: true });
		expect(screen.getByRole('status').textContent).toBe('');
	});

	it("shows the view's own controls at its end", () => {
		const actions = createRawSnippet(() => ({
			render: () => '<button type="button">Comments 3</button>'
		}));
		render(PageHeader, { steps: [], current: { id: 'TL-2', name: 'Kanban' }, actions, live: true });
		expect(screen.getByRole('button', { name: 'Comments 3' })).toBeTruthy();
	});
});
