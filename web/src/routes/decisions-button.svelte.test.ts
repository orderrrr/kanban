// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import type { DecisionOption } from '../lib/types';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	location.hash = '';
	window.innerWidth = 1024;
});

const options: DecisionOption[] = [
	{ label: 'Keep it', cost: 'No setup', recommended: true },
	{ label: 'Move it', cost: 'An hour', recommended: false }
];

// Renders the page over the seed board with `count` open decisions on TL-1
// ("Login page") and `decided` decided ones, and gives its `Api`.
async function renderWith(count: number, decided = 0): Promise<Api> {
	const api = createFakeApi(localStorage, testToday, () => new Date());
	for (let asked = 0; asked < count + decided; asked += 1) {
		const decision = await api.askDecision('TL-1', `Question ${asked}?`, options, 'agent-a');
		if (asked >= count) await api.decide(decision.id, { option: 0 });
	}
	render(PageWithApi, { api });
	// The header shows once the level is read.
	await screen.findByRole('banner');
	return api;
}

function header() {
	return within(screen.getByRole('banner'));
}

describe('the Decisions button', () => {
	it('shows the open decisions on the whole board at the top', async () => {
		await renderWith(2, 1);
		const button = await header().findByRole('button', { name: 'Decisions, 2 open' });
		expect(within(button).getByText('2')).toBeTruthy();
	});

	it('is plain, with no count, when no decision is open', async () => {
		await renderWith(0, 1);
		const button = await header().findByRole('button', { name: 'Decisions' });
		// It shows only its icon: no count, and no word.
		expect(button.textContent?.trim()).toBe('');
	});

	it('shows its icon and count only, as the Comments button does', async () => {
		await renderWith(2);
		const button = await header().findByRole('button', { name: 'Decisions, 2 open' });
		expect(button.textContent?.trim()).toBe('2');
	});

	it('sits beside the Comments button in the header on a ticket, on a phone too', async () => {
		window.innerWidth = 390;
		location.hash = '#TL-1';
		await renderWith(1);
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		const buttons = header()
			.getAllByRole('button')
			.map((button) => button.getAttribute('aria-label'));
		expect(buttons).toEqual(['Search (Ctrl+K)', 'Decisions, 1 open', 'Comments, 4']);
		const details = within(screen.getByRole('region', { name: 'Ticket details' }));
		expect(details.queryByRole('button', { name: /^Comments/ })).toBeNull();
	});

	it('counts the open decisions on the open ticket and every ticket below it', async () => {
		location.hash = '#TL-1';
		await renderWith(2);
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		expect(header().getByRole('button', { name: 'Decisions, 2 open' })).toBeTruthy();
		location.hash = '#TL-8';
		await screen.findByRole('heading', { level: 1, name: 'Search index' });
		expect(await header().findByRole('button', { name: 'Decisions' })).toBeTruthy();
	});

	it('says whether the pane is open, and closes it again', async () => {
		await renderWith(1);
		const button = await header().findByRole('button', { name: /^Decisions/ });
		expect(button.getAttribute('aria-expanded')).toBe('false');
		await fireEvent.click(button);
		expect(button.getAttribute('aria-expanded')).toBe('true');
		await fireEvent.click(button);
		expect(button.getAttribute('aria-expanded')).toBe('false');
	});

	it('closes the comments sidebar when it opens, and the other way round', async () => {
		location.hash = '#TL-1';
		await renderWith(1);
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		const comments = header().getByRole('button', { name: /^Comments/ });
		const decisions = header().getByRole('button', { name: /^Decisions/ });
		await fireEvent.click(comments);
		expect(comments.getAttribute('aria-expanded')).toBe('true');
		await fireEvent.click(decisions);
		expect(decisions.getAttribute('aria-expanded')).toBe('true');
		expect(comments.getAttribute('aria-expanded')).toBe('false');
		await fireEvent.click(comments);
		expect(comments.getAttribute('aria-expanded')).toBe('true');
		expect(decisions.getAttribute('aria-expanded')).toBe('false');
	});

	it('opens with one mouse click while the comments sidebar is open', async () => {
		location.hash = '#TL-1';
		await renderWith(1);
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		const comments = header().getByRole('button', { name: /^Comments/ });
		const decisions = header().getByRole('button', { name: /^Decisions/ });
		await fireEvent.click(comments);
		// A real click: a press, then a click with a pointer's detail.
		await fireEvent.pointerDown(decisions, { button: 0, isPrimary: true });
		await fireEvent.click(decisions, { detail: 1 });
		expect(decisions.getAttribute('aria-expanded')).toBe('true');
		expect(comments.getAttribute('aria-expanded')).toBe('false');
	});

	it('stays open on the level the operator moves to', async () => {
		await renderWith(1);
		await fireEvent.click(header().getByRole('button', { name: /^Decisions/ }));
		location.hash = '#TL-1';
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		const button = header().getByRole('button', { name: /^Decisions/ });
		expect(button.getAttribute('aria-expanded')).toBe('true');
	});
});
