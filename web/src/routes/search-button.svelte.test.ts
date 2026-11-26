// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { tick } from 'svelte';
import { afterEach, describe, expect, it } from 'vitest';
import { createFakeApi } from '../lib/fake-api';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

// Makes the page take this browser for a Mac, or not, as `navigator.platform` says.
function onPlatform(platform: string): void {
	Object.defineProperty(navigator, 'platform', { configurable: true, get: () => platform });
}

afterEach(() => {
	localStorage.clear();
	location.hash = '';
	onPlatform('');
});

// Renders the page over the seed board, once the level is read.
async function renderPage(): Promise<void> {
	render(PageWithApi, { api: createFakeApi(localStorage, testToday, () => new Date()) });
	await screen.findByRole('banner');
}

function header() {
	return within(screen.getByRole('banner'));
}

function searchButton(): HTMLElement {
	return header().getByRole('button', { name: /^Search/ });
}

describe('the Search button', () => {
	it('shows in the header at the top and on a ticket', async () => {
		await renderPage();
		expect(searchButton()).toBeTruthy();
		location.hash = '#TL-1';
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		expect(searchButton()).toBeTruthy();
	});

	it('opens the search with focus in its box, and says it is open', async () => {
		await renderPage();
		const button = searchButton();
		expect(button.getAttribute('aria-expanded')).toBe('false');
		await fireEvent.click(button);
		const dialog = await screen.findByRole('dialog', { name: 'Search' });
		expect(document.activeElement).toBe(within(dialog).getByRole('combobox'));
		expect(button.getAttribute('aria-expanded')).toBe('true');
	});

	it('closes the search on Escape, with focus back on the button', async () => {
		await renderPage();
		await fireEvent.click(searchButton());
		const dialog = await screen.findByRole('dialog', { name: 'Search' });
		await fireEvent(dialog, new Event('cancel', { cancelable: true }));
		expect(screen.queryByRole('dialog')).toBeNull();
		expect(document.activeElement).toBe(searchButton());
	});
});

describe('the keys that open the search', () => {
	it('are Ctrl+K off a Mac, and not Cmd+K there', async () => {
		onPlatform('Linux x86_64');
		await renderPage();
		await fireEvent.keyDown(window, { key: 'k', metaKey: true });
		expect(screen.queryByRole('dialog')).toBeNull();
		await fireEvent.keyDown(window, { key: 'K', ctrlKey: true });
		expect(await screen.findByRole('dialog', { name: 'Search' })).toBeTruthy();
	});

	it('are Cmd+K on a Mac, where Ctrl+K keeps its own meaning', async () => {
		onPlatform('MacIntel');
		await renderPage();
		await fireEvent.keyDown(window, { key: 'k', ctrlKey: true });
		expect(screen.queryByRole('dialog')).toBeNull();
		await fireEvent.keyDown(window, { key: 'k', metaKey: true });
		expect(await screen.findByRole('dialog', { name: 'Search' })).toBeTruthy();
	});

	it("name themselves in the Search button's tip", async () => {
		onPlatform('MacIntel');
		await renderPage();
		expect(searchButton().getAttribute('title')).toBe('Search (⌘K)');
	});

	it('keep the browser from using them, and open one search only', async () => {
		await renderPage();
		const first = await fireEvent.keyDown(window, { key: 'k', ctrlKey: true });
		expect(first).toBe(false);
		await fireEvent.keyDown(window, { key: 'k', ctrlKey: true });
		expect(screen.getAllByRole('dialog')).toHaveLength(1);
	});

	it('leave plain K, other letters and Shift or Alt with K alone', async () => {
		await renderPage();
		await fireEvent.keyDown(window, { key: 'k' });
		await fireEvent.keyDown(window, { key: 'j', ctrlKey: true });
		await fireEvent.keyDown(window, { key: 'K', ctrlKey: true, shiftKey: true });
		await fireEvent.keyDown(window, { key: 'k', ctrlKey: true, altKey: true });
		expect(screen.queryByRole('dialog')).toBeNull();
	});

	it('do nothing in a text field, which keeps its focus and its text', async () => {
		await renderPage();
		const [newTicket] = screen.getAllByRole('button', { name: /New ticket/ });
		if (newTicket === undefined) throw new Error('no New ticket button');
		await fireEvent.click(newTicket);
		const field = await screen.findByRole('textbox', { name: 'New ticket' });
		await fireEvent.input(field, { target: { value: 'Half typed' } });
		const pressed = await fireEvent.keyDown(field, { key: 'k', ctrlKey: true });
		expect(pressed).toBe(true);
		expect(screen.queryByRole('dialog')).toBeNull();
		expect(document.activeElement).toBe(field);
	});

	it('give focus back to where it was when the search closes', async () => {
		await renderPage();
		const card = screen.getByRole('button', { name: /Login page/ });
		card.focus();
		await fireEvent.keyDown(card, { key: 'k', ctrlKey: true });
		await fireEvent(
			await screen.findByRole('dialog', { name: 'Search' }),
			new Event('cancel', { cancelable: true })
		);
		expect(document.activeElement).toBe(card);
	});
});

describe('the search beside a sidebar', () => {
	it('opens over an open sidebar, which stays open when the search closes', async () => {
		location.hash = '#TL-1';
		await renderPage();
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(header().getByRole('button', { name: /^Comments/ }));
		expect(await screen.findByRole('complementary', { name: /Comments/ })).toBeTruthy();
		const button = searchButton();
		await fireEvent.pointerDown(button);
		await fireEvent.click(button);
		const dialog = await screen.findByRole('dialog', { name: 'Search' });
		expect(screen.getByRole('complementary', { name: /Comments/ })).toBeTruthy();
		// Escape closes the search only: it is used, so the sidebar keeps it.
		const escape = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
		dialog.dispatchEvent(escape);
		await tick();
		expect(screen.queryByRole('dialog')).toBeNull();
		expect(screen.getByRole('complementary', { name: /Comments/ })).toBeTruthy();
		await fireEvent.click(searchButton());
		const again = await screen.findByRole('dialog', { name: 'Search' });
		// A press on the backdrop closes the search and leaves the sidebar.
		await fireEvent.pointerDown(again);
		await fireEvent.mouseDown(again);
		await fireEvent.click(again);
		expect(screen.queryByRole('dialog')).toBeNull();
		expect(screen.getByRole('complementary', { name: /Comments/ })).toBeTruthy();
	});
});
