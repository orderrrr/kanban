// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import { commentPageComments } from '../lib/types';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	location.hash = '';
	vi.restoreAllMocks();
});

// Renders the page over the seed board, once the level is read, and gives
// its `Api`.
async function renderPage(): Promise<Api> {
	const api = createFakeApi(localStorage, testToday, () => new Date());
	render(PageWithApi, { api });
	await screen.findByRole('banner');
	return api;
}

// Opens the search with its keys, types `query`, and gives the results once
// they show.
async function searchFor(query: string): Promise<HTMLElement[]> {
	await fireEvent.keyDown(window, { key: 'k', ctrlKey: true });
	const dialog = within(await screen.findByRole('dialog', { name: 'Search' }));
	await fireEvent.input(dialog.getByRole('combobox'), { target: { value: query } });
	return dialog.findAllByRole('option');
}

// Gives the first result of a search for `query`.
async function firstResult(query: string): Promise<HTMLElement> {
	const [result] = await searchFor(query);
	if (result === undefined) throw new Error(`no result for ${query}`);
	return result;
}

describe('opening a search result', () => {
	it('opens the ticket of an ID match and of a description match', async () => {
		const api = await renderPage();
		const described = await api.createTicket('Plain name', null, null);
		await api.setDescription(described.id, 'Mentions the walrus once');
		await fireEvent.click(await firstResult('walrus'));
		expect(await screen.findByRole('heading', { level: 1, name: 'Plain name' })).toBeTruthy();
		const byId = await api.createTicket('Found by its ID', null, null);
		await fireEvent.click(await firstResult(byId.id));
		expect(await screen.findByRole('heading', { level: 1, name: 'Found by its ID' })).toBeTruthy();
	});

	it('gives the Search button focus when the result is the ticket already open', async () => {
		location.hash = '#TL-1';
		await renderPage();
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(await firstResult('Login page'));
		await vi.waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
		expect(document.activeElement?.getAttribute('aria-label')).toMatch(/^Search/);
	});

	it('opens nothing when the search closes while the ticket is checked', async () => {
		const fake = createFakeApi(localStorage, testToday, () => new Date());
		let release: () => void = () => {};
		const held: Api = {
			...fake,
			getLevel: async (parent) => {
				if (parent === 'TL-1') await new Promise<void>((resolve) => (release = resolve));
				return fake.getLevel(parent);
			}
		};
		render(PageWithApi, { api: held });
		await screen.findByRole('banner');
		const result = await firstResult('Login page');
		await fireEvent.click(result);
		await fireEvent(screen.getByRole('dialog'), new Event('cancel', { cancelable: true }));
		release();
		await vi.waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
		await new Promise((resolve) => setTimeout(resolve, 50));
		expect(location.hash).toBe('');
	});

	it('opens the ticket of a name match, and closes the search', async () => {
		await renderPage();
		const [result] = await searchFor('Login page');
		if (result === undefined) throw new Error('no result');
		await fireEvent.click(result);
		expect(await screen.findByRole('heading', { level: 1, name: 'Login page' })).toBeTruthy();
		expect(location.hash).toBe('#TL-1');
		expect(screen.queryByRole('dialog')).toBeNull();
		expect(screen.queryByRole('complementary', { name: /^Comments/ })).toBeNull();
	});

	it('opens the ticket of a comment match with its comments, on that comment', async () => {
		const api = await renderPage();
		// The match is the oldest of more than a page of comments, so it is on a
		// later page than the first one the sidebar reads.
		await api.addComment('TL-1', 'The zebra crossing is broken');
		for (let count = 0; count < commentPageComments; count++) {
			await api.addComment('TL-1', `Later note ${count}`);
		}
		const scrolled: Element[] = [];
		vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(function (this: Element) {
			scrolled.push(this);
		});
		const [result] = await searchFor('zebra');
		if (result === undefined) throw new Error('no result');
		await fireEvent.keyDown(screen.getByRole('combobox'), { key: 'Enter' });
		const sidebar = within(await screen.findByRole('complementary', { name: /^Comments/ }));
		expect(location.hash).toBe('#TL-1');
		const shown = await sidebar.findByText('The zebra crossing is broken');
		await vi.waitFor(() => expect(scrolled.some((element) => element.contains(shown))).toBe(true));
	});

	it('opens the comments with nothing marked when the comment is gone', async () => {
		const api = await renderPage();
		const target = await api.addComment('TL-1', 'The zebra crossing is broken');
		const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView');
		const [result] = await searchFor('zebra');
		if (result === undefined) throw new Error('no result');
		await api.removeComment(target.id);
		await fireEvent.click(result);
		const sidebar = within(await screen.findByRole('complementary', { name: /^Comments/ }));
		await sidebar.findAllByRole('listitem');
		expect(location.hash).toBe('#TL-1');
		expect(sidebar.queryByText('The zebra crossing is broken')).toBeNull();
		expect(scrolled).not.toHaveBeenCalled();
	});

	it('says a ticket gone since the search is gone, and stays open', async () => {
		const api = await renderPage();
		const ticket = await api.createTicket('Gone soon', null, null);
		const [result] = await searchFor('Gone soon');
		if (result === undefined) throw new Error('no result');
		await api.removeTicket(ticket.id);
		await fireEvent.click(result);
		const dialog = within(screen.getByRole('dialog', { name: 'Search' }));
		expect((await dialog.findByRole('alert')).textContent).toContain('no longer on the board');
		expect(dialog.getAllByRole('option')).toHaveLength(1);
		expect(location.hash).toBe('');
	});
});
