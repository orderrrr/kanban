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
				{
					id: 'TL-7',
					name: 'Saved earlier',
					column: 'done',
					schedule: null,
					parent: null,
					description: ''
				}
			],
			generatedNumberNext: 8,
			comments: [],
			commentNumberNext: 1
		};
		localStorage.setItem(storageKey, JSON.stringify(board));
		renderBoard();
		expect(await screen.findByRole('article', { name: 'TL-7 Saved earlier' })).toBeTruthy();
		expect(screen.queryByRole('article', { name: /^TL-1 / })).toBeNull();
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
		const { description: _description, ...fields } = ticket;
		const card = {
			...fields,
			progress: { backlog: 0, todo: 0, in_progress: 0, done: 0 },
			commentCount: 0,
			rank: 'V'
		};
		const empty = { count: 0, cards: [], next: null };
		const top = {
			trail: [],
			parent: null,
			parentCommentCount: null,
			columns: {
				backlog: empty,
				todo: empty,
				in_progress: empty,
				done: { count: 1, cards: [card], next: null }
			}
		};
		vi.stubGlobal('fetch', async (path: string) => {
			asked.push(path);
			const body = path === '/api/levels/top' ? top : path === '/api/board' ? [ticket] : [];
			return new Response(JSON.stringify(body), { status: 200 });
		});
		render(LayoutWithPage);
		expect(await screen.findByRole('article', { name: 'TL-7 From the server' })).toBeTruthy();
		expect(asked.toSorted()).toEqual(['/api/board', '/api/comments', '/api/levels/top']);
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
			listAllComments: () => Promise.reject(new Error('server down'))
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

	it('says something went wrong, and logs why, when reading the level fails', async () => {
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const api: Api = { ...working, getLevel: () => Promise.reject(new Error('server down')) };
		render(PageWithApi, { api });
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Something went wrong loading the board'
		);
		expect(logged).toHaveBeenCalledOnce();
	});
});

describe('reading levels', () => {
	afterEach(() => {
		location.hash = '';
	});

	// An `Api` that records the parent of each level read.
	function countingApi(): { api: Api; read: (string | null)[] } {
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const read: (string | null)[] = [];
		const api: Api = {
			...working,
			getLevel: (parent) => {
				read.push(parent);
				return working.getLevel(parent);
			}
		};
		return { api, read };
	}

	it('reads the top level for all tickets', async () => {
		const { api, read } = countingApi();
		render(PageWithApi, { api });
		expect(await screen.findByRole('article', { name: /^TL-1 / })).toBeTruthy();
		expect(read).toEqual([null]);
	});

	it("reads a ticket's level when the address names it, and shows its sub-tickets", async () => {
		location.hash = '#TL-1';
		const { api, read } = countingApi();
		render(PageWithApi, { api });
		expect(await screen.findByRole('heading', { level: 1, name: 'Login page' })).toBeTruthy();
		expect(screen.getByRole('article', { name: /^TL-2 / })).toBeTruthy();
		expect(read).toEqual(['TL-1']);
	});

	it('reads the top level, logging nothing, for an address that is not a ticket ID', async () => {
		const logged = vi.spyOn(console, 'error');
		location.hash = '#notes';
		const { api, read } = countingApi();
		render(PageWithApi, { api });
		expect(await screen.findByRole('article', { name: /^TL-1 / })).toBeTruthy();
		expect(read).toEqual([null]);
		expect(logged).not.toHaveBeenCalled();
	});

	it('reads a level again each time it opens', async () => {
		const { api, read } = countingApi();
		render(PageWithApi, { api });
		await screen.findByRole('article', { name: /^TL-1 / });
		location.hash = '#TL-1';
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		location.hash = '';
		await screen.findByRole('article', { name: /^TL-13 / });
		location.hash = '#TL-1';
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		expect(read).toEqual([null, 'TL-1', null, 'TL-1']);
	});

	it('reads only the level when a ticket opens, not the whole board again', async () => {
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let boardReads = 0;
		const api: Api = {
			...working,
			listTickets: () => {
				boardReads += 1;
				return working.listTickets();
			}
		};
		render(PageWithApi, { api });
		await screen.findByRole('article', { name: /^TL-1 / });
		location.hash = '#TL-1';
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		expect(boardReads).toBe(1);
	});

	it('says something went wrong when the level of a ticket being opened cannot be read', async () => {
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const api: Api = {
			...working,
			getLevel: (parent) =>
				parent === 'TL-1' ? Promise.reject(new Error('server down')) : working.getLevel(parent)
		};
		render(PageWithApi, { api });
		await screen.findByRole('article', { name: /^TL-1 / });
		location.hash = '#TL-1';
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Something went wrong loading the board'
		);
		expect(logged).toHaveBeenCalledOnce();
	});

	it('drops a read that lands after another ticket opened, and shows the one opened', async () => {
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let releaseTop = () => {};
		const topHeld = new Promise<void>((resolve) => (releaseTop = resolve));
		let topReads = 0;
		const api: Api = {
			...working,
			getLevel: async (parent) => {
				if (parent === null && ++topReads === 1) await topHeld;
				return working.getLevel(parent);
			}
		};
		render(PageWithApi, { api });
		location.hash = '#TL-1';
		releaseTop();
		expect(await screen.findByRole('heading', { level: 1, name: 'Login page' })).toBeTruthy();
		expect(screen.queryByRole('article', { name: /^TL-13 / })).toBeNull();
	});
});
