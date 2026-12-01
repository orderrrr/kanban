// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi, storageKey } from '../lib/fake-api';
import { stubObservers } from '../lib/stub-observer';
import { ApiError, columnPageCards, commentPageComments, levelPageCards } from '../lib/types';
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
					description: '',
					colour: null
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
			description: '',
			colour: null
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
			openDecisions: 0,
			rank: 'V'
		};
		const empty = { count: 0, cards: [], next: null };
		const top = {
			trail: [],
			parent: null,
			parentCommentCount: null,
			parentProgress: null,
			decisions: { open: 0, decided: 0 },
			columns: {
				backlog: empty,
				todo: empty,
				in_progress: empty,
				done: { count: 1, cards: [card], next: null }
			}
		};
		vi.stubGlobal('fetch', async (path: string) => {
			asked.push(path);
			const body = path === '/api/levels/top' ? top : [];
			return new Response(JSON.stringify(body), { status: 200 });
		});
		render(LayoutWithPage);
		expect(await screen.findByRole('article', { name: 'TL-7 From the server' })).toBeTruthy();
		expect(asked).toEqual(['/api/levels/top']);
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
		// The page goes to all tickets, which reads the top level again.
		await vi.waitFor(() => expect(read).toEqual([null, null]));
		expect(logged).not.toHaveBeenCalled();
	});

	it('reads a missing ticket once, then the top level in its place, then all tickets', async () => {
		location.hash = '#TL-99999';
		const { api, read } = countingApi();
		render(PageWithApi, { api });
		await vi.waitFor(() => expect(read).toEqual(['TL-99999', null, null]));
	});

	// Waits until the page has put all tickets in the address, then checks that
	// it replaced the address rather than adding one, so Back skips it.
	async function expectAddressReplaced(pages: number): Promise<void> {
		await vi.waitFor(() => expect(location.hash).toBe(''));
		expect(history.length).toBe(pages);
	}

	it('says a ticket is not on the board, and goes to all tickets, when the first address names it', async () => {
		location.hash = '#TL-99999';
		const pages = history.length;
		renderBoard();
		const alert = await screen.findByRole('alert');
		expect(alert.textContent).toContain('TL-99999 is not on the board.');
		expect(within(alert).queryByRole('link')).toBeNull();
		expect(screen.getByRole('article', { name: /^TL-1 / })).toBeTruthy();
		await expectAddressReplaced(pages);
	});

	it('says a ticket is not on the board when the address changes to name it', async () => {
		renderBoard();
		await screen.findByRole('article', { name: /^TL-1 / });
		location.hash = '#TL-99999';
		const pages = history.length;
		expect((await screen.findByRole('alert')).textContent).toContain(
			'TL-99999 is not on the board.'
		);
		await expectAddressReplaced(pages);
	});

	it('says an address that is not a ticket ID names no ticket, and goes to all tickets', async () => {
		location.hash = '#notes';
		const pages = history.length;
		renderBoard();
		expect((await screen.findByRole('alert')).textContent).toContain(
			'That address names no ticket.'
		);
		await expectAddressReplaced(pages);
	});

	it('says an address names no ticket when the address changes to one that is not a ticket ID', async () => {
		renderBoard();
		await screen.findByRole('article', { name: /^TL-1 / });
		location.hash = '#notes';
		const pages = history.length;
		expect((await screen.findByRole('alert')).textContent).toContain(
			'That address names no ticket.'
		);
		await expectAddressReplaced(pages);
	});

	it('takes away the word on a missing ticket with Dismiss', async () => {
		location.hash = '#TL-99999';
		renderBoard();
		const alert = await screen.findByRole('alert');
		await fireEvent.click(within(alert).getByRole('button', { name: 'Dismiss' }));
		await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull());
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
			description: '',
			colour: null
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

describe('the comments sidebar, a page at a time', () => {
	afterEach(() => {
		location.hash = '';
	});

	// A saved board: TL-1 and its sub-ticket TL-2, with 120 comments taking
	// turns on them, C-1 the oldest.
	function saveCommentedBoard(): void {
		const ticket = { column: 'todo', schedule: null, description: '', colour: null };
		const tickets = [
			{ ...ticket, id: 'TL-1', name: 'Talked about', parent: null },
			{ ...ticket, id: 'TL-2', name: 'Part of it', parent: 'TL-1' }
		];
		const comments = Array.from({ length: 120 }, (_unused, index) => ({
			id: `C-${index + 1}`,
			ticketId: index % 2 === 0 ? 'TL-1' : 'TL-2',
			text: `Note ${index + 1}`,
			at: '2026-11-24T09:00:00.000Z'
		}));
		const board = { tickets, generatedNumberNext: 3, comments, commentNumberNext: 121 };
		localStorage.setItem(storageKey, JSON.stringify(board));
	}

	function shownComments(): string[] {
		const sidebar = within(screen.getByRole('complementary', { name: /^Comments/ }));
		return sidebar.getAllByRole('listitem').map((item) => item.textContent ?? '');
	}

	async function openSidebar(observers: ReturnType<typeof stubObservers>): Promise<void> {
		saveCommentedBoard();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		render(PageWithApi, { api: createFakeApi(localStorage, testToday, () => new Date()) });
		await screen.findByRole('heading', { level: 1, name: 'Talked about' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
	}

	it('shows the newest page, oldest first, with the count of them all, each named', async () => {
		await openSidebar(stubObservers());
		await vi.waitFor(() => expect(shownComments()).toHaveLength(commentPageComments));
		const shown = shownComments();
		expect(shown[0]).toContain('Note 71');
		expect(shown.at(-1)).toContain('Note 120');
		expect(shown.at(-1)).toContain('on Part of it TL-2');
		expect(
			within(screen.getByRole('complementary', { name: /^Comments/ })).getByText('120')
		).toBeTruthy();
	});

	it('loads the next older page when the oldest loaded comment shows', async () => {
		const observers = stubObservers();
		await openSidebar(observers);
		await vi.waitFor(() => expect(shownComments()).toHaveLength(commentPageComments));
		const oldest = observers.watching()!;
		expect(oldest.element.textContent).toContain('Note 71');
		oldest.observer.show(oldest.element);
		await vi.waitFor(() => expect(shownComments()).toHaveLength(2 * commentPageComments));
		expect(shownComments()[0]).toContain('Note 21');
	});

	it('adds a comment as the newest, and counts it', async () => {
		await openSidebar(stubObservers());
		await vi.waitFor(() => expect(shownComments()).toHaveLength(commentPageComments));
		const box = screen.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'The newest' } });
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		await vi.waitFor(() => expect(shownComments().at(-1)).toContain('The newest'));
		const sidebar = within(screen.getByRole('complementary', { name: /^Comments/ }));
		await vi.waitFor(() => expect(sidebar.getByText('121')).toBeTruthy());
	});

	it('keeps its place when an older page goes in above', async () => {
		// jsdom lays nothing out: each comment is 20px tall, and the list keeps
		// the last place it was scrolled to.
		vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockImplementation(function (
			this: HTMLElement
		) {
			return this.querySelectorAll('li').length * 20;
		});
		const tops = new Map<HTMLElement, number>();
		vi.spyOn(HTMLElement.prototype, 'scrollTop', 'get').mockImplementation(function (
			this: HTMLElement
		) {
			return tops.get(this) ?? 0;
		});
		vi.spyOn(HTMLElement.prototype, 'scrollTop', 'set').mockImplementation(function (
			this: HTMLElement,
			top: number
		) {
			tops.set(this, top);
		});
		const observers = stubObservers();
		await openSidebar(observers);
		await vi.waitFor(() => expect(shownComments()).toHaveLength(commentPageComments));
		const list = within(screen.getByRole('complementary', { name: /^Comments/ })).getByRole('list');
		// Scrolled up to 100px from the top, 900px from the bottom of 50 comments.
		tops.set(list, 100);
		const oldest = observers.watching()!;
		oldest.observer.show(oldest.element);
		await vi.waitFor(() => expect(shownComments()).toHaveLength(2 * commentPageComments));
		await vi.waitFor(() => expect(tops.get(list)).toBe(100 * 20 - 900));
	});

	it('says why its comments could not be read, and clears it once they are', async () => {
		saveCommentedBoard();
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let fails = true;
		const api: Api = {
			...working,
			listComments: (ticketId, before) =>
				fails ? Promise.reject(new Error('server down')) : working.listComments(ticketId, before)
		};
		location.hash = '#TL-1';
		render(PageWithApi, { api });
		await screen.findByRole('heading', { level: 1, name: 'Talked about' });
		const toggle = screen.getByRole('button', { name: /^Comments/ });
		await fireEvent.click(toggle);
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Something went wrong loading the comments.'
		);
		expect(logged).toHaveBeenCalledOnce();
		fails = false;
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		await fireEvent.click(toggle);
		await vi.waitFor(() => expect(shownComments()).toHaveLength(commentPageComments));
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('asks for no more once the oldest comment is loaded', async () => {
		const observers = stubObservers();
		await openSidebar(observers);
		await vi.waitFor(() => expect(shownComments()).toHaveLength(commentPageComments));
		for (const total of [100, 120]) {
			const oldest = observers.watching()!;
			oldest.observer.show(oldest.element);
			await vi.waitFor(() => expect(shownComments()).toHaveLength(total));
		}
		expect(observers.watching()).toBeNull();
	});

	it('shows a comment added while its first page was being read', async () => {
		saveCommentedBoard();
		vi.stubGlobal('IntersectionObserver', stubObservers().Observer);
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let release = () => {};
		const held = new Promise<void>((resolve) => (release = resolve));
		let reads = 0;
		const api: Api = {
			...working,
			listComments: async (ticketId, before) => {
				reads += 1;
				// The first read takes the page before the comment is added, and lands last.
				if (reads === 1) {
					const page = await working.listComments(ticketId, before);
					await held;
					return page;
				}
				return working.listComments(ticketId, before);
			}
		};
		location.hash = '#TL-1';
		render(PageWithApi, { api });
		await screen.findByRole('heading', { level: 1, name: 'Talked about' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		const box = screen.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'Added meanwhile' } });
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		await vi.waitFor(() => expect(shownComments().at(-1)).toContain('Added meanwhile'));
		release();
		await held;
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(shownComments().at(-1)).toContain('Added meanwhile');
	});

	it("shows none of a ticket's comments under another while that one's are read", async () => {
		saveCommentedBoard();
		vi.stubGlobal('IntersectionObserver', stubObservers().Observer);
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const api: Api = {
			...working,
			listComments: (ticketId, before) =>
				ticketId === 'TL-2' ? new Promise(() => {}) : working.listComments(ticketId, before)
		};
		location.hash = '#TL-1';
		render(PageWithApi, { api });
		await screen.findByRole('heading', { level: 1, name: 'Talked about' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(shownComments()).toHaveLength(commentPageComments));
		await fireEvent.click(screen.getAllByRole('button', { name: 'Part of it' })[0]!);
		await screen.findByRole('heading', { level: 1, name: 'Part of it' });
		const sidebar = within(screen.getByRole('complementary', { name: /^Comments/ }));
		expect(sidebar.queryAllByRole('listitem')).toEqual([]);
	});
});

describe('a read refused by the Api', () => {
	afterEach(() => {
		location.hash = '';
	});

	it('says why in plain words when the first read is refused, and logs it', async () => {
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const api: Api = { ...working, getLevel: () => Promise.reject(new ApiError('invalid_id')) };
		render(PageWithApi, { api });
		expect((await screen.findByRole('alert')).textContent).toContain(
			'That ID is not one the board gives.'
		);
		expect(logged).toHaveBeenCalledOnce();
	});

	it("says why in plain words when the sidebar's comments are refused", async () => {
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const api: Api = {
			...working,
			listComments: () => Promise.reject(new ApiError('not_found'))
		};
		location.hash = '#TL-1';
		render(PageWithApi, { api });
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		expect((await screen.findByRole('alert')).textContent).toContain(
			'That ticket, comment or decision is no longer on the board.'
		);
	});
});
