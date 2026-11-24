// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi, storageKey } from '../lib/fake-api';
import { stubObservers } from '../lib/stub-observer';
import { columnPageCards, levelPageCards } from '../lib/types';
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

describe('loading a column on scroll', () => {
	// A saved board of `count` top-level tickets in Backlog, TL-1 first.
	function saveWideBoard(count = 120): void {
		const tickets = Array.from({ length: count }, (_unused, index) => ({
			id: `TL-${index + 1}`,
			name: `Wide ${index + 1}`,
			column: 'backlog',
			schedule: null,
			parent: null,
			description: ''
		}));
		const board = { tickets, generatedNumberNext: count + 1, comments: [], commentNumberNext: 1 };
		localStorage.setItem(storageKey, JSON.stringify(board));
	}

	function backlogCards(): number {
		return within(screen.getByRole('region', { name: 'Backlog' })).getAllByRole('article').length;
	}

	it('loads the next page once when the watched card shows, then the rest', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const asked: string[] = [];
		const api: Api = {
			...working,
			listColumn: (parent, column, after) => {
				asked.push(after);
				return working.listColumn(parent, column, after);
			}
		};
		render(PageWithApi, { api });
		await screen.findByRole('article', { name: 'TL-1 Wide 1' });
		expect(backlogCards()).toBe(levelPageCards);
		const first = observers.watching()!;
		first.observer.show(first.element);
		first.observer.show(first.element);
		await vi.waitFor(() => expect(backlogCards()).toBe(120));
		expect(asked).toEqual([String(levelPageCards)]);
		// The column is loaded to its end, so it watches nothing more.
		expect(observers.watching()).toBeNull();
	});

	it('says why a page failed, and loads it when the card shows again', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let fails = true;
		const api: Api = {
			...working,
			listColumn: (parent, column, after) =>
				fails ? Promise.reject(new Error('server down')) : working.listColumn(parent, column, after)
		};
		render(PageWithApi, { api });
		await screen.findByRole('article', { name: 'TL-1 Wide 1' });
		const first = observers.watching()!;
		first.observer.show(first.element);
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Something went wrong loading more tickets.'
		);
		expect(logged).toHaveBeenCalledOnce();
		fails = false;
		first.observer.show(first.element);
		await vi.waitFor(() => expect(backlogCards()).toBe(120));
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('drops a page that lands after another level opened', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let release = () => {};
		const held = new Promise<void>((resolve) => (release = resolve));
		const api: Api = {
			...working,
			listColumn: async (parent, column, after) => {
				await held;
				return working.listColumn(parent, column, after);
			}
		};
		render(PageWithApi, { api });
		await screen.findByRole('article', { name: 'TL-1 Wide 1' });
		const first = observers.watching()!;
		first.observer.show(first.element);
		location.hash = '#TL-1';
		await screen.findByRole('heading', { level: 1, name: 'Wide 1' });
		release();
		await held;
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(screen.queryAllByRole('article')).toEqual([]);
		location.hash = '';
	});

	it('watches the new tenth card from the end after each page', async () => {
		saveWideBoard(200);
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		render(PageWithApi, { api: createFakeApi(localStorage, testToday, () => new Date()) });
		await screen.findByRole('article', { name: 'TL-1 Wide 1' });
		const first = observers.watching()!;
		first.observer.show(first.element);
		const total = levelPageCards + columnPageCards;
		await vi.waitFor(() => expect(backlogCards()).toBe(total));
		const second = observers.watching()!;
		expect(second.element.textContent).toContain(`Wide ${total - 9}`);
		second.observer.show(second.element);
		await vi.waitFor(() => expect(backlogCards()).toBe(200));
	});

	it('asks again for a column read again from its first page while its page was under way', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let calls = 0;
		const never = new Promise<never>(() => {});
		const api: Api = {
			...working,
			listColumn: (parent, column, after) => {
				calls += 1;
				return calls === 1 ? never : working.listColumn(parent, column, after);
			}
		};
		render(PageWithApi, { api });
		await screen.findByRole('article', { name: 'TL-1 Wide 1' });
		const first = observers.watching()!;
		first.observer.show(first.element);
		// The top level is read again from its first page: away and back.
		location.hash = '#TL-1';
		await screen.findByRole('heading', { level: 1, name: 'Wide 1' });
		location.hash = '';
		await screen.findByRole('article', { name: 'TL-1 Wide 1' });
		const again = observers.watching()!;
		again.observer.show(again.element);
		await vi.waitFor(() => expect(backlogCards()).toBe(120));
		expect(calls).toBe(2);
	});

	it('on a phone, pages only the stage shown', async () => {
		window.innerWidth = 699;
		try {
			saveWideBoard();
			const observers = stubObservers();
			vi.stubGlobal('IntersectionObserver', observers.Observer);
			render(PageWithApi, { api: createFakeApi(localStorage, testToday, () => new Date()) });
			await screen.findByRole('tab', { name: /^Backlog/ });
			// In progress shows first, and has nothing to load.
			expect(observers.watching()).toBeNull();
			await fireEvent.click(screen.getByRole('tab', { name: /^Backlog/ }));
			const shown = observers.watching()!;
			shown.observer.show(shown.element);
			await vi.waitFor(() => expect(backlogCards()).toBe(120));
		} finally {
			window.innerWidth = 1024;
		}
	});
});
