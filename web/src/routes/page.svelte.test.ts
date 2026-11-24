// @vitest-environment jsdom
import { render, screen } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi, storageKey } from '../lib/fake-api';
import LayoutWithPage from './LayoutWithPage.test.svelte';
import PageWithApi from './PageWithApi.test.svelte';
import { renderBoard } from './render-board';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	vi.restoreAllMocks();
	vi.unstubAllGlobals();
});

describe('the board page', () => {
	it('loads the seed tickets through the fake Api on the first visit, and saves them', async () => {
		renderBoard();
		expect(await screen.findByRole('article', { name: /^TL-1 / })).toBeTruthy();
		expect(localStorage.getItem(storageKey)).not.toBeNull();
	});

	it('shows the board the fake Api saved on a later visit', async () => {
		const board = {
			tickets: [
				{ id: 'TL-7', name: 'Saved earlier', column: 'done', schedule: null, parent: null }
			],
			generatedNumberNext: 8
		};
		localStorage.setItem(storageKey, JSON.stringify(board));
		renderBoard();
		expect(await screen.findByRole('article', { name: 'TL-7 Saved earlier' })).toBeTruthy();
		expect(screen.queryByRole('article', { name: /^TL-1 / })).toBeNull();
	});

	it('starts with the seed board when only a board with typed IDs is saved, and leaves that board alone', async () => {
		// Boards saved with typed DEV- IDs were kept under this key.
		const boardBefore = JSON.stringify({
			tickets: [{ id: 'DEV-1234', name: 'Typed', column: 'todo', schedule: null, parent: null }],
			generatedNumberNext: 1
		});
		localStorage.setItem('ticket-board', boardBefore);
		renderBoard();
		expect(await screen.findByRole('article', { name: 'TL-1 Login page' })).toBeTruthy();
		expect(screen.queryByRole('alert')).toBeNull();
		expect(localStorage.getItem('ticket-board')).toBe(boardBefore);
	});

	it('reads the board from the server through the root layout, not from this browser', async () => {
		const asked: string[] = [];
		const ticket = {
			id: 'TL-7',
			name: 'From the server',
			column: 'done',
			schedule: null,
			parent: null,
			description: ''
		};
		// A board this browser kept before the page moved to the server.
		const kept = JSON.stringify({
			tickets: [{ ...ticket, id: 'TL-1', name: 'Saved earlier' }],
			generatedNumberNext: 2
		});
		localStorage.setItem(storageKey, kept);
		vi.stubGlobal('fetch', async (path: string) => {
			asked.push(path);
			const body = path === '/api/board' ? [ticket] : [];
			return new Response(JSON.stringify(body), { status: 200 });
		});
		render(LayoutWithPage);
		expect(await screen.findByRole('article', { name: 'TL-7 From the server' })).toBeTruthy();
		expect(asked.toSorted()).toEqual(['/api/board', '/api/comments']);
		expect(screen.queryByRole('article', { name: 'TL-1 Saved earlier' })).toBeNull();
		expect(localStorage.length).toBe(1);
		expect(localStorage.getItem(storageKey)).toBe(kept);
	});

	it('says something went wrong, and logs why, when the server cannot be reached', async () => {
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.stubGlobal('fetch', async () => {
			throw new TypeError('Failed to fetch');
		});
		render(LayoutWithPage);
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Something went wrong loading the board'
		);
		expect(logged).toHaveBeenCalledOnce();
	});

	it('says something went wrong, and logs why, when loading the comments fails', async () => {
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const api: Api = {
			...working,
			listComments: () => Promise.reject(new Error('server down'))
		};
		render(PageWithApi, { api });
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Something went wrong loading the board'
		);
		expect(logged).toHaveBeenCalledOnce();
	});

	it('says something went wrong, and logs why, when loading the tickets fails', async () => {
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const api: Api = {
			...working,
			listTickets: () => Promise.reject(new Error('server down'))
		};
		render(PageWithApi, { api });
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Something went wrong loading the board'
		);
		expect(logged).toHaveBeenCalledOnce();
	});
});
