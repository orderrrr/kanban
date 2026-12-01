// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { tick } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi, storageKey } from '../lib/fake-api';
import { stubObservers } from '../lib/stub-observer';
import {
	ApiError,
	columnFirstCardsMax,
	columnPageCards,
	commentPageComments,
	levelPageCards
} from '../lib/types';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	location.hash = '';
	vi.restoreAllMocks();
	vi.unstubAllGlobals();
});

// Changes the address to `to`, and waits until the page has heard it.
async function goTo(to: string): Promise<void> {
	const heard = new Promise((resolve) =>
		window.addEventListener('hashchange', resolve, { once: true })
	);
	location.hash = to;
	await heard;
}

// The page under an `Api` whose `watch` the test drives. Changes made
// straight through `api` stand for changes made elsewhere: the page learns of
// them only when the test reports a change.
function renderWatched() {
	const api = createFakeApi(localStorage, testToday, () => new Date());
	let report = (): void => {};
	let reportLive = (_live: boolean): void => {};
	const stop = vi.fn();
	const watched: Api = {
		...api,
		watch(onChange, _onNewVersion, onLive) {
			report = onChange;
			reportLive = onLive;
			return stop;
		}
	};
	// Each read of the page reads the open level once, so this counts reads.
	const reads = vi.spyOn(watched, 'getLevel');
	const { unmount } = render(PageWithApi, { api: watched });
	return {
		api,
		watched,
		reads,
		stop,
		unmount,
		changed: () => report(),
		live: (live: boolean) => reportLive(live)
	};
}

describe('the page, when the board changes elsewhere', () => {
	it('shows a ticket added elsewhere', async () => {
		const { api, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Login page' });
		await api.createTicket('Made elsewhere', null, null);
		changed();
		expect(await screen.findByRole('button', { name: 'Made elsewhere' })).toBeTruthy();
	});

	it('shows a new name given elsewhere', async () => {
		const { api, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Disk space alert' });
		await api.renameTicket('TL-17', 'Disk alerts');
		changed();
		expect(await screen.findByRole('button', { name: 'Disk alerts' })).toBeTruthy();
	});

	it('keeps what is typed in an open card editor, though its ticket changed elsewhere', async () => {
		const { api, reads, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Disk space alert' });
		await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-17' }));
		const name = within(screen.getByRole('form', { name: 'Edit TL-17' })).getByLabelText('Name');
		await fireEvent.input(name, { target: { value: 'Half typed' } });
		await api.setSchedule('TL-17', { start: '2026-11-04', due: '2026-11-06' });
		changed();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(2));
		expect(
			within(screen.getByRole('form', { name: 'Edit TL-17' })).getByLabelText('Name')
		).toHaveProperty('value', 'Half typed');
	});

	it("keeps what is typed in the description, and the open sidebar, on a ticket's view", async () => {
		location.hash = '#TL-1';
		const { api, changed } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await fireEvent.click(screen.getByRole('button', { name: 'Edit the description' }));
		await fireEvent.input(screen.getByLabelText('Description'), {
			target: { value: 'Half written' }
		});
		await api.createTicket('Made elsewhere', null, 'TL-1');
		changed();
		await screen.findByRole('button', { name: 'Made elsewhere' });
		expect(screen.getByLabelText('Description')).toHaveProperty('value', 'Half written');
		expect(screen.getByRole('complementary', { name: /^Comments/ })).toBeTruthy();
	});

	it('keeps the board and says so when a later read fails', async () => {
		const { reads, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Login page' });
		vi.spyOn(console, 'error').mockImplementation(() => {});
		reads.mockRejectedValueOnce(new Error('server down'));
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Could not refresh the board; it may be out of date.'
		);
		expect(screen.getByRole('button', { name: 'Login page' })).toBeTruthy();
	});

	it('reads at most twice for a burst of changes: the one under way and one more', async () => {
		const { reads, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Login page' });
		expect(reads).toHaveBeenCalledTimes(1);
		for (let call = 0; call < 5; call++) changed();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(3));
		// A moment more, in case a stray read were still to start.
		await new Promise((resolve) => setTimeout(resolve, 20));
		expect(reads).toHaveBeenCalledTimes(3);
	});

	it('clears that message once a read works again', async () => {
		const { reads, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Login page' });
		vi.spyOn(console, 'error').mockImplementation(() => {});
		reads.mockRejectedValueOnce(new Error('server down'));
		changed();
		await screen.findByRole('alert');
		changed();
		await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull());
	});

	it('drops a read that was under way when the page made a change, and reads again', async () => {
		const { api, reads, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Disk space alert' });
		// A read that answers with the level as it was before the change below.
		const before = await api.getLevel(null);
		let answer = (): void => {};
		reads.mockImplementationOnce(() => new Promise((resolve) => (answer = () => resolve(before))));
		changed();
		await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-17' }));
		const form = within(screen.getByRole('form', { name: 'Edit TL-17' }));
		await fireEvent.input(form.getByLabelText('Name'), { target: { value: 'Disk alerts' } });
		await fireEvent.click(form.getByRole('button', { name: 'Save' }));
		await screen.findByRole('button', { name: 'Disk alerts' });
		answer();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(3));
		expect(screen.getByRole('button', { name: 'Disk alerts' })).toBeTruthy();
	});

	it('stops watching when the page goes', async () => {
		const { stop, unmount } = renderWatched();
		await screen.findByRole('button', { name: 'Login page' });
		unmount();
		expect(stop).toHaveBeenCalledOnce();
	});

	it('says so, and goes to all tickets, when the open ticket is removed elsewhere', async () => {
		location.hash = '#TL-17';
		const { api, reads, changed } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Disk space alert' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		const pages = history.length;
		await api.removeTicket('TL-17');
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain(
			'TL-17 was removed elsewhere.'
		);
		await vi.waitFor(() => expect(location.hash).toBe(''));
		// The removed ticket's address is replaced, not added to: Back skips it.
		expect(history.length).toBe(pages);
		expect(screen.queryByRole('heading', { level: 1, name: 'Disk space alert' })).toBeNull();
		expect(screen.queryByRole('complementary', { name: /^Comments/ })).toBeNull();
		// Unlike a failed refresh, the notice stays through a later working read.
		const readsBefore = reads.mock.calls.length;
		changed();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(readsBefore + 1));
		expect(screen.getByRole('alert').textContent).toContain('TL-17 was removed elsewhere.');
	});

	it('reads only all tickets again, once an address that names no ticket is replaced', async () => {
		location.hash = '#TL-999';
		const { reads, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Login page' });
		await vi.waitFor(() => expect(location.hash).toBe(''));
		const readsBefore = reads.mock.calls.length;
		changed();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(readsBefore + 1));
		expect(reads).toHaveBeenLastCalledWith(null);
		// The word on the missing ticket stays through a later working read.
		expect(screen.getByRole('alert').textContent).toContain('TL-999 is not on the board.');
	});
});

describe('the page, reading again what it has loaded', () => {
	// The sub-tickets of TL-1: three pages and some more.
	const wide = levelPageCards + 2 * columnPageCards + 10;

	// Saves a board where TL-1 has `wide` sub-tickets, TL-2 on, in To do, and
	// one comment.
	function saveWideBoard(): void {
		const ticket = { column: 'todo', schedule: null, description: '', colour: null };
		const subTickets = Array.from({ length: wide }, (_unused, index) => ({
			...ticket,
			id: `TL-${index + 2}`,
			name: `Wide ${index + 1}`,
			parent: 'TL-1'
		}));
		const tickets = [{ ...ticket, id: 'TL-1', name: 'Wide', parent: null }, ...subTickets];
		const comments = [
			{ id: 'C-1', ticketId: 'TL-1', text: 'First', at: '2026-11-24T09:00:00.000Z' }
		];
		const board = { tickets, generatedNumberNext: wide + 2, comments, commentNumberNext: 2 };
		localStorage.setItem(storageKey, JSON.stringify(board));
	}

	function todoCards(): string[] {
		return within(screen.getByRole('region', { name: 'To do' }))
			.getAllByRole('article')
			.map((card) => card.getAttribute('aria-label') ?? '');
	}

	it('keeps a column loaded to its third page, with a change made elsewhere in it', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { api, changed } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		for (const total of [levelPageCards + columnPageCards, levelPageCards + 2 * columnPageCards]) {
			const watched = observers.watching()!;
			watched.observer.show(watched.element);
			await vi.waitFor(() => expect(todoCards()).toHaveLength(total));
		}
		// A card on the third page.
		await api.renameTicket(`TL-${wide - 10}`, 'Renamed elsewhere');
		changed();
		await screen.findByRole('button', { name: 'Renamed elsewhere' });
		expect(todoCards()).toHaveLength(levelPageCards + 2 * columnPageCards);
	});

	it('shows a comment added elsewhere in the open sidebar', async () => {
		saveWideBoard();
		vi.stubGlobal('IntersectionObserver', stubObservers().Observer);
		location.hash = '#TL-1';
		const { api, changed } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		const sidebar = within(await screen.findByRole('complementary', { name: /^Comments/ }));
		await sidebar.findByText('First');
		await api.addComment('TL-5', 'Said elsewhere');
		changed();
		expect(await sidebar.findByText('Said elsewhere')).toBeTruthy();
		await vi.waitFor(() => expect(sidebar.getByText('2')).toBeTruthy());
	});

	it('reads no further cards of a column with only its first page loaded', async () => {
		saveWideBoard();
		vi.stubGlobal('IntersectionObserver', stubObservers().Observer);
		location.hash = '#TL-1';
		const { api, changed, watched } = renderWatched();
		const pages = vi.spyOn(watched, 'listColumn');
		const firsts = vi.spyOn(watched, 'listColumnFirst');
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		await api.renameTicket('TL-2', 'Renamed elsewhere');
		changed();
		await screen.findByRole('button', { name: 'Renamed elsewhere' });
		expect(pages).not.toHaveBeenCalled();
		expect(firsts).not.toHaveBeenCalled();
		expect(todoCards()).toHaveLength(levelPageCards);
	});

	it('shows fewer cards when the column became shorter elsewhere', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { api, changed } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		await vi.waitFor(() => expect(todoCards()).toHaveLength(levelPageCards + columnPageCards));
		// All but the first 60 move to Done elsewhere.
		for (let number = 62; number <= wide + 1; number += 1) {
			await api.moveTicket(`TL-${number}`, 'done', 0);
		}
		changed();
		await vi.waitFor(() => expect(todoCards()).toHaveLength(60));
	});

	it('keeps the board and says so when a further page cannot be read again', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		await vi.waitFor(() => expect(todoCards()).toHaveLength(levelPageCards + columnPageCards));
		vi.spyOn(watched, 'listColumnFirst').mockRejectedValueOnce(new Error('server down'));
		vi.spyOn(console, 'error').mockImplementation(() => {});
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain('Could not refresh');
		expect(todoCards()).toHaveLength(levelPageCards + columnPageCards);
	});

	it('reads the open sidebar at most twice for a burst of changes', async () => {
		saveWideBoard();
		vi.stubGlobal('IntersectionObserver', stubObservers().Observer);
		location.hash = '#TL-1';
		const { changed, watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await within(await screen.findByRole('complementary', { name: /^Comments/ })).findByText(
			'First'
		);
		const commentReads = vi.spyOn(watched, 'listComments');
		// All five come before the first read of the sidebar, which covers them.
		for (let call = 0; call < 5; call++) changed();
		await vi.waitFor(() => expect(commentReads).toHaveBeenCalledTimes(1));
		await new Promise((resolve) => setTimeout(resolve, 20));
		expect(commentReads).toHaveBeenCalledTimes(1);
	});

	it('shows a card added elsewhere at the end of a column shown to its end', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { api, changed } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		for (const total of [
			levelPageCards + columnPageCards,
			levelPageCards + 2 * columnPageCards,
			wide
		]) {
			const watchedCard = observers.watching()!;
			watchedCard.observer.show(watchedCard.element);
			await vi.waitFor(() => expect(todoCards()).toHaveLength(total));
		}
		const added = await api.createTicket('Added at the end', null, 'TL-1');
		await api.moveTicket(added.id, 'todo', wide);
		changed();
		await screen.findByRole('button', { name: 'Added at the end' });
		expect(todoCards()).toHaveLength(wide + 1);
	});

	it('keeps a page loaded by scrolling while a read was under way', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, reads } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		let release = () => {};
		reads.mockImplementationOnce(async (parent) => {
			await new Promise<void>((resolve) => (release = resolve));
			return createFakeApi(localStorage, testToday, () => new Date()).getLevel(parent);
		});
		changed();
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		await vi.waitFor(() => expect(todoCards()).toHaveLength(levelPageCards + columnPageCards));
		release();
		await vi.waitFor(() => expect(reads.mock.calls.length).toBeGreaterThanOrEqual(3));
		await new Promise((resolve) => setTimeout(resolve, 20));
		expect(todoCards()).toHaveLength(levelPageCards + columnPageCards);
	});

	it('drops a read whose further pages were under way when the page made a change, and reads again', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		await vi.waitFor(() => expect(todoCards()).toHaveLength(levelPageCards + columnPageCards));
		const pages = vi.spyOn(watched, 'listColumnFirst');
		let release = () => {};
		const working = createFakeApi(localStorage, testToday, () => new Date());
		pages.mockImplementationOnce(async (parent, column, count) => {
			// The cards as they were before the rename below.
			const page = await working.listColumnFirst(parent, column, count);
			await new Promise<void>((resolve) => (release = resolve));
			return page;
		});
		changed();
		await vi.waitFor(() => expect(pages).toHaveBeenCalled());
		await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-60' }));
		const form = within(screen.getByRole('form', { name: 'Edit TL-60' }));
		await fireEvent.input(form.getByLabelText('Name'), { target: { value: 'Renamed here' } });
		await fireEvent.click(form.getByRole('button', { name: 'Save' }));
		await screen.findByRole('button', { name: 'Renamed here' });
		release();
		await vi.waitFor(() => expect(pages.mock.calls.length).toBeGreaterThanOrEqual(2));
		await new Promise((resolve) => setTimeout(resolve, 20));
		expect(screen.getByRole('button', { name: 'Renamed here' })).toBeTruthy();
	});

	it('stops reading again, and says so, when a column page adds nothing but gives a cursor', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		await vi.waitFor(() => expect(todoCards()).toHaveLength(levelPageCards + columnPageCards));
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.spyOn(watched, 'listColumnFirst').mockResolvedValue({ cards: [], next: 'again' });
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain('Could not refresh');
		expect(logged).toHaveBeenCalled();
		expect(todoCards()).toHaveLength(levelPageCards + columnPageCards);
	});

	it('says nothing when a further page fails after another level opened', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		let fail = () => {};
		const pages = vi
			.spyOn(watched, 'listColumn')
			.mockImplementationOnce(
				() => new Promise((_resolve, reject) => (fail = () => reject(new Error('server down'))))
			);
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		location.hash = '';
		await screen.findByRole('button', { name: 'Wide' });
		fail();
		// The page hears the failure first, then this test, then the view updates.
		// The page has handled the rejection; the test only waits for it.
		await pages.mock.results[0]?.value.catch(() => {});
		await tick();
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('keeps saying a refresh failed after a column page loads', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, reads } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		vi.spyOn(console, 'error').mockImplementation(() => {});
		reads.mockRejectedValueOnce(new Error('server down'));
		changed();
		await screen.findByRole('alert');
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		await vi.waitFor(() => expect(todoCards()).toHaveLength(levelPageCards + columnPageCards));
		expect(screen.getByRole('alert').textContent).toContain('Could not refresh');
	});

	it('stops reading again, and says so, when a column page gives back its own cursor', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		for (const total of [
			levelPageCards + columnPageCards,
			levelPageCards + 2 * columnPageCards,
			wide
		]) {
			const watchedCard = observers.watching()!;
			watchedCard.observer.show(watchedCard.element);
			await vi.waitFor(() => expect(todoCards()).toHaveLength(total));
		}
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		// The first cards stop short of the end, as for a column longer than
		// the cap, so the read goes on a page at a time.
		vi.spyOn(watched, 'listColumnFirst').mockImplementation((parent, column) =>
			working.listColumnFirst(parent, column, levelPageCards + columnPageCards)
		);
		// A page with cards, but the same cursor it was asked with.
		vi.spyOn(watched, 'listColumn').mockImplementation(async (parent, column, after) => ({
			...(await working.listColumn(parent, column, after)),
			next: after
		}));
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain('Could not refresh');
		expect(logged).toHaveBeenCalled();
	});

	it('takes away a failed column page once the level is read again', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.spyOn(watched, 'listColumn').mockRejectedValueOnce(new Error('server down'));
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		expect((await screen.findByRole('alert')).textContent).toContain('loading more tickets');
		changed();
		await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull());
	});

	it('says nothing when a column page fails after the level was read again', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, reads, watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		let fail = () => {};
		const pages = vi
			.spyOn(watched, 'listColumn')
			.mockImplementationOnce(
				() => new Promise((_resolve, reject) => (fail = () => reject(new Error('server down'))))
			);
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		const readsBefore = reads.mock.calls.length;
		changed();
		await vi.waitFor(() => expect(reads.mock.calls.length).toBe(readsBefore + 1));
		await reads.mock.results.at(-1)?.value;
		await tick();
		fail();
		// The page has handled the rejection; the test only waits for it.
		await pages.mock.results[0]?.value.catch(() => {});
		await tick();
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('reads a column loaded to its third page again in one request, beside the level', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { api, changed, watched, reads } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		const loaded = levelPageCards + 2 * columnPageCards;
		for (const total of [levelPageCards + columnPageCards, loaded]) {
			const watchedCard = observers.watching()!;
			watchedCard.observer.show(watchedCard.element);
			await vi.waitFor(() => expect(todoCards()).toHaveLength(total));
		}
		const pages = vi.spyOn(watched, 'listColumn');
		const firsts = vi.spyOn(watched, 'listColumnFirst');
		let release = () => {};
		const working = createFakeApi(localStorage, testToday, () => new Date());
		reads.mockImplementationOnce(async (parent) => {
			await new Promise<void>((resolve) => (release = resolve));
			return working.getLevel(parent);
		});
		await api.renameTicket(`TL-${loaded}`, 'Renamed elsewhere');
		changed();
		// The column's read is sent while the level read is still under way.
		await vi.waitFor(() => expect(firsts).toHaveBeenCalledTimes(1));
		release();
		await screen.findByRole('button', { name: 'Renamed elsewhere' });
		expect(firsts).toHaveBeenCalledWith('TL-1', 'todo', loaded);
		expect(pages).not.toHaveBeenCalled();
		expect(todoCards()).toHaveLength(loaded);
	});

	it('reads a column shown to its end again up to the cap, then on a page at a time', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { api, changed, watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		for (const total of [
			levelPageCards + columnPageCards,
			levelPageCards + 2 * columnPageCards,
			wide
		]) {
			const watchedCard = observers.watching()!;
			watchedCard.observer.show(watchedCard.element);
			await vi.waitFor(() => expect(todoCards()).toHaveLength(total));
		}
		const working = createFakeApi(localStorage, testToday, () => new Date());
		// The column stands for one longer than the cap: its first cards stop
		// short of the end, with a cursor.
		const short = levelPageCards + columnPageCards;
		const firsts = vi
			.spyOn(watched, 'listColumnFirst')
			.mockImplementation((parent, column) => working.listColumnFirst(parent, column, short));
		const pages = vi.spyOn(watched, 'listColumn');
		const added = await api.createTicket('Added at the end', null, 'TL-1');
		await api.moveTicket(added.id, 'todo', wide);
		changed();
		await screen.findByRole('button', { name: 'Added at the end' });
		expect(firsts).toHaveBeenCalledWith('TL-1', 'todo', columnFirstCardsMax);
		expect(pages).toHaveBeenCalledTimes(2);
		expect(todoCards()).toHaveLength(wide + 1);
	});

	it('drops the column reads, and their refusal, when the open ticket was removed elsewhere', async () => {
		saveWideBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const { changed, watched, reads } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Wide' });
		const watchedCard = observers.watching()!;
		watchedCard.observer.show(watchedCard.element);
		await vi.waitFor(() => expect(todoCards()).toHaveLength(levelPageCards + columnPageCards));
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const removed = new ApiError('not_found');
		reads.mockImplementation((parent) =>
			parent === 'TL-1' ? Promise.reject(removed) : working.getLevel(parent)
		);
		vi.spyOn(watched, 'listColumnFirst').mockRejectedValue(removed);
		changed();
		await screen.findByText('TL-1 was removed elsewhere.');
		expect(screen.getByRole('button', { name: 'Wide' })).toBeTruthy();
		expect(screen.queryByText(/Could not refresh/)).toBeNull();
		expect(logged).not.toHaveBeenCalled();
	});
});

describe('the open sidebar, reading again what it has loaded', () => {
	// Saves a board where TL-1 holds 120 comments, C-1 the oldest.
	function saveCommentedBoard(): void {
		const tickets = [
			{
				id: 'TL-1',
				name: 'Talked about',
				column: 'todo',
				schedule: null,
				parent: null,
				description: '',
				colour: null
			}
		];
		const comments = Array.from({ length: 120 }, (_unused, index) => ({
			id: `C-${index + 1}`,
			ticketId: 'TL-1',
			text: `Note ${index + 1}`,
			at: '2026-11-24T09:00:00.000Z'
		}));
		const board = { tickets, generatedNumberNext: 2, comments, commentNumberNext: 121 };
		localStorage.setItem(storageKey, JSON.stringify(board));
	}

	function shown(): string[] {
		const sidebar = within(screen.getByRole('complementary', { name: /^Comments/ }));
		return sidebar.queryAllByRole('listitem').map((item) => item.textContent ?? '');
	}

	async function openSidebar() {
		saveCommentedBoard();
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		location.hash = '#TL-1';
		const watchedPage = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Talked about' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(shown()).toHaveLength(commentPageComments));
		const older = async (total: number) => {
			const oldest = observers.watching()!;
			oldest.observer.show(oldest.element);
			await vi.waitFor(() => expect(shown()).toHaveLength(total));
		};
		return { ...watchedPage, older, observers };
	}

	it('keeps two loaded pages, with a comment added elsewhere', async () => {
		const { api, changed, older } = await openSidebar();
		await older(2 * commentPageComments);
		await api.addComment('TL-1', 'Said elsewhere');
		changed();
		await vi.waitFor(() => expect(shown().at(-1)).toContain('Said elsewhere'));
		// The oldest comment that was shown is still shown.
		const oldestShown = `Note ${120 - 2 * commentPageComments + 1}`;
		expect(shown().some((text) => text.endsWith(oldestShown))).toBe(true);
	});

	it('keeps every comment when all were loaded, with one added elsewhere', async () => {
		const { api, changed, older } = await openSidebar();
		await older(2 * commentPageComments);
		await older(120);
		await api.addComment('TL-1', 'Said elsewhere');
		changed();
		await vi.waitFor(() => expect(shown()).toHaveLength(121));
		expect(shown()[0]).toContain('Note 1');
	});

	it('keeps an older page loaded while a read again was under way', async () => {
		const { changed, older, watched } = await openSidebar();
		const reads = vi.spyOn(watched, 'listComments');
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let release = () => {};
		reads.mockImplementationOnce(async (ticketId, before) => {
			const page = await working.listComments(ticketId, before);
			await new Promise<void>((resolve) => (release = resolve));
			return page;
		});
		changed();
		await vi.waitFor(() => expect(reads).toHaveBeenCalled());
		await older(2 * commentPageComments);
		release();
		// The held read has landed once its answer is in.
		await reads.mock.results[0]?.value;
		await vi.waitFor(() => expect(shown()).toHaveLength(2 * commentPageComments));
	});

	it('keeps the oldest comment scrolled to, though comments were added elsewhere meanwhile', async () => {
		const { api, changed, older, watched } = await openSidebar();
		const reads = vi.spyOn(watched, 'listComments');
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let release = () => {};
		reads.mockImplementationOnce(async (ticketId, before) => {
			await new Promise<void>((resolve) => (release = resolve));
			return working.listComments(ticketId, before);
		});
		changed();
		await vi.waitFor(() => expect(reads).toHaveBeenCalled());
		await older(2 * commentPageComments);
		for (let added = 0; added < 60; added += 1) await api.addComment('TL-1', `Later ${added}`);
		release();
		await reads.mock.results[0]?.value;
		const oldestShown = `Note ${120 - 2 * commentPageComments + 1}`;
		await vi.waitFor(() => expect(shown().at(-1)).toContain('Later 59'));
		expect(shown().some((text) => text.endsWith(oldestShown))).toBe(true);
	});

	it('reads only the first page when the sidebar opens again', async () => {
		const { older, watched } = await openSidebar();
		await older(2 * commentPageComments);
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		const reads = vi.spyOn(watched, 'listComments');
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(reads).toHaveBeenCalled());
		await reads.mock.results[0]?.value;
		await tick();
		expect(reads).toHaveBeenCalledTimes(1);
		expect(reads).toHaveBeenCalledWith('TL-1', null);
	});

	it('says so when the sidebar cannot be read again after a change elsewhere', async () => {
		const { changed, watched } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.spyOn(watched, 'listComments').mockRejectedValueOnce(new Error('server down'));
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain(
			'Something went wrong loading the comments.'
		);
	});

	it("keeps an edit's refusal shown through a read that works, though a read failed in the same words", async () => {
		const { api, changed, watched } = await openSidebar();
		// A read again of the sidebar is refused first, in the same words, then works.
		vi.spyOn(watched, 'listComments').mockRejectedValueOnce(new ApiError('not_found'));
		changed();
		await screen.findByRole('alert');
		changed();
		await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull());
		await api.removeComment('C-120');
		const sidebar = within(screen.getByRole('complementary', { name: /^Comments/ }));
		const remove = sidebar.getAllByRole('button', { name: /^Delete the comment/ }).at(-1)!;
		await fireEvent.click(remove);
		const refusal = 'That ticket, comment or decision is no longer on the board.';
		expect((await screen.findByRole('alert')).textContent).toContain(refusal);
		// A comment added elsewhere shows once the read lands.
		await api.addComment('TL-1', 'After the refusal');
		changed();
		await vi.waitFor(() => expect(shown().at(-1)).toContain('After the refusal'));
		expect(screen.getByRole('alert').textContent).toContain(refusal);
	});

	it('stops reading again, and says so, when a comment page adds nothing but gives a cursor', async () => {
		const { changed, older, watched } = await openSidebar();
		await older(2 * commentPageComments);
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const first = await working.listComments('TL-1', null);
		// The server gives the first page again for each cursor.
		vi.spyOn(watched, 'listComments').mockResolvedValue(first);
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain('loading the comments');
		expect(logged).toHaveBeenCalled();
	});

	it('says nothing when an older page fails after the sidebar closed', async () => {
		const { observers, watched } = await openSidebar();
		let fail = () => {};
		const reads = vi
			.spyOn(watched, 'listComments')
			.mockImplementationOnce(
				() => new Promise((_resolve, reject) => (fail = () => reject(new Error('server down'))))
			);
		const oldest = observers.watching()!;
		oldest.observer.show(oldest.element);
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		fail();
		// The page has handled the rejection; the test only waits for it.
		await reads.mock.results[0]?.value.catch(() => {});
		await tick();
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('keeps "Could not refresh" through an edit that works', async () => {
		const { changed, reads } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		reads.mockRejectedValueOnce(new Error('server down'));
		changed();
		await screen.findByRole('alert');
		await fireEvent.click(screen.getByRole('button', { name: 'Add a description' }));
		const box = screen.getByLabelText('Description');
		await fireEvent.input(box, { target: { value: 'Saved here' } });
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		await screen.findByText('Saved here');
		expect(screen.getByRole('alert').textContent).toContain('Could not refresh');
	});

	it('takes away a failed read of comments when the sidebar closes', async () => {
		const { changed, watched } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		const reads = vi.spyOn(watched, 'listComments').mockRejectedValueOnce(new Error('server down'));
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain('loading the comments');
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		expect(screen.queryByRole('alert')).toBeNull();
		// Open again, with its read held: the old failure is gone, not hidden.
		reads.mockImplementationOnce(() => new Promise(() => {}));
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await screen.findByRole('complementary', { name: /^Comments/ });
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('takes away a failed read of comments when the operator goes back to all tickets', async () => {
		const { changed, watched } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.spyOn(watched, 'listComments').mockRejectedValueOnce(new Error('server down'));
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain('loading the comments');
		location.hash = '';
		await screen.findByRole('button', { name: 'Talked about' });
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('takes away one message for each Dismiss, the failed level read last', async () => {
		const { api, changed, reads } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		reads.mockRejectedValueOnce(new Error('server down'));
		changed();
		await screen.findByRole('alert');
		await api.removeComment('C-120');
		const sidebar = within(screen.getByRole('complementary', { name: /^Comments/ }));
		await fireEvent.click(sidebar.getAllByRole('button', { name: /^Delete the comment/ }).at(-1)!);
		await vi.waitFor(() =>
			expect(screen.getByRole('alert').textContent).toContain('no longer on the board')
		);
		await fireEvent.click(screen.getByRole('button', { name: 'Dismiss' }));
		expect(screen.getByRole('alert').textContent).toContain('Could not refresh');
		await fireEvent.click(screen.getByRole('button', { name: 'Dismiss' }));
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('says nothing when an older page fails after the sidebar was read again', async () => {
		const { api, changed, observers, watched } = await openSidebar();
		let fail = () => {};
		const reads = vi
			.spyOn(watched, 'listComments')
			.mockImplementationOnce(
				() => new Promise((_resolve, reject) => (fail = () => reject(new Error('server down'))))
			);
		const oldest = observers.watching()!;
		oldest.observer.show(oldest.element);
		await api.addComment('TL-1', 'Read again');
		changed();
		await vi.waitFor(() => expect(shown().at(-1)).toContain('Read again'));
		fail();
		// The page has handled the rejection; the test only waits for it.
		await reads.mock.results[0]?.value.catch(() => {});
		await tick();
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('keeps "Could not refresh" when a failed read of comments goes with its sidebar', async () => {
		const { changed, reads, watched } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		reads.mockRejectedValueOnce(new Error('server down'));
		changed();
		expect((await screen.findByRole('alert')).textContent).toContain('Could not refresh');
		vi.spyOn(watched, 'listComments').mockRejectedValueOnce(new Error('server down'));
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		expect((await screen.findByRole('alert')).textContent).toContain('loading the comments');
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		expect(screen.getByRole('alert').textContent).toContain('Could not refresh');
	});

	it('keeps "Could not refresh" under an edit that was refused, then one that works', async () => {
		const { api, changed, reads } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		reads.mockRejectedValueOnce(new Error('server down'));
		changed();
		await screen.findByRole('alert');
		await api.removeComment('C-120');
		const sidebar = within(screen.getByRole('complementary', { name: /^Comments/ }));
		await fireEvent.click(sidebar.getAllByRole('button', { name: /^Delete the comment/ }).at(-1)!);
		await vi.waitFor(() =>
			expect(screen.getByRole('alert').textContent).toContain('no longer on the board')
		);
		// A description saved works and reads nothing again, so the level stays
		// out of date.
		await fireEvent.click(screen.getByRole('button', { name: 'Add a description' }));
		const box = screen.getByLabelText('Description');
		await fireEvent.input(box, { target: { value: 'Saved here' } });
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		await screen.findByText('Saved here');
		expect(screen.getByRole('alert').textContent).toContain('Could not refresh');
	});

	it('asks again for an older page that a read again of the sidebar overtook', async () => {
		const { api, changed, observers, watched } = await openSidebar();
		const reads = vi.spyOn(watched, 'listComments');
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let release = () => {};
		// The older page is held; the read again after the change is not.
		reads.mockImplementationOnce(async (ticketId, before) => {
			await new Promise<void>((resolve) => (release = resolve));
			return working.listComments(ticketId, before);
		});
		const oldest = observers.watching()!;
		oldest.observer.show(oldest.element);
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		await api.renameTicket('TL-1', 'Renamed elsewhere');
		changed();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(2));
		await reads.mock.results[1]?.value;
		await tick();
		// The sidebar's list is new, so the browser reports what shows again.
		const again = observers.watching()!;
		again.observer.show(again.element);
		release();
		await vi.waitFor(() => expect(shown()).toHaveLength(2 * commentPageComments));
	});

	it('says nothing of a read for the old ticket once the address names another', async () => {
		const { watched } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		let fail = () => {};
		const reads = vi
			.spyOn(watched, 'listComments')
			.mockImplementationOnce(
				() => new Promise((_resolve, reject) => (fail = () => reject(new Error('server down'))))
			);
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		// The address names another ticket; its level is held, so the sidebar
		// still names the old one.
		vi.spyOn(watched, 'getLevel').mockImplementationOnce(() => new Promise(() => {}));
		await goTo('#TL-5555');
		fail();
		// The page has handled the rejection; the test only waits for it.
		await reads.mock.results[0]?.value.catch(() => {});
		await tick();
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('leaves no gap when an older page lands after a reopened sidebar read a moved first page', async () => {
		const { api, watched, observers } = await openSidebar();
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		await api.addComment('TL-1', 'Said elsewhere');
		const reads = vi.spyOn(watched, 'listComments');
		const working = createFakeApi(localStorage, testToday, () => new Date());
		const releases: (() => void)[] = [];
		const held = async (ticketId: string, before: string | null) => {
			await new Promise<void>((resolve) => releases.push(resolve));
			return working.listComments(ticketId, before);
		};
		reads.mockImplementationOnce(held).mockImplementationOnce(held);
		// Reopened, the old pages show while the first page is read; the older
		// page under them is asked for too.
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		const oldest = observers.watching()!;
		oldest.observer.show(oldest.element);
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(2));
		releases[0]!();
		await reads.mock.results[0]?.value;
		await tick();
		releases[1]!();
		await reads.mock.results[1]?.value;
		await tick();
		const numbers = shown().flatMap((text) => {
			const note = /Note (\d+)$/.exec(text);
			return note === null ? [] : [Number(note[1])];
		});
		expect(numbers.at(-1)! - numbers[0]! + 1).toBe(numbers.length);
	});

	it('keeps the first page read while the address was away, once it comes back', async () => {
		saveCommentedBoard();
		vi.stubGlobal('IntersectionObserver', stubObservers().Observer);
		location.hash = '#TL-1';
		const { watched } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Talked about' });
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let release = () => {};
		const reads = vi
			.spyOn(watched, 'listComments')
			.mockImplementationOnce(async (ticketId, before) => {
				await new Promise<void>((resolve) => (release = resolve));
				return working.listComments(ticketId, before);
			});
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		// The address names another ticket, whose level is slow; the first page
		// lands meanwhile, then the address comes back.
		let level = () => {};
		vi.spyOn(watched, 'getLevel').mockImplementationOnce(async (id) => {
			await new Promise<void>((resolve) => (level = resolve));
			return working.getLevel(id);
		});
		await goTo('#TL-5555');
		release();
		await reads.mock.results[0]?.value;
		await tick();
		await goTo('#TL-1');
		level();
		await vi.waitFor(() => expect(shown()).toHaveLength(commentPageComments));
	});

	it('keeps an older page that lands while the address is away', async () => {
		const { observers, watched } = await openSidebar();
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let release = () => {};
		const reads = vi
			.spyOn(watched, 'listComments')
			.mockImplementationOnce(async (ticketId, before) => {
				await new Promise<void>((resolve) => (release = resolve));
				return working.listComments(ticketId, before);
			});
		const oldest = observers.watching()!;
		oldest.observer.show(oldest.element);
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		// The other ticket's level is slow, so the sidebar still shows TL-1.
		vi.spyOn(watched, 'getLevel').mockImplementationOnce(() => new Promise(() => {}));
		await goTo('#TL-5555');
		release();
		await reads.mock.results[0]?.value;
		await tick();
		await goTo('#TL-1');
		await vi.waitFor(() => expect(shown()).toHaveLength(2 * commentPageComments));
	});

	it('reads the comments again once the address comes back, after a read failed while it was away', async () => {
		const { watched } = await openSidebar();
		const working = createFakeApi(localStorage, testToday, () => new Date());
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		vi.spyOn(console, 'error').mockImplementation(() => {});
		let fail = () => {};
		const reads = vi.spyOn(watched, 'listComments').mockImplementationOnce(async () => {
			await new Promise<void>((resolve) => (fail = resolve));
			throw new Error('server down');
		});
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		let level = () => {};
		vi.spyOn(watched, 'getLevel').mockImplementationOnce(async (id) => {
			await new Promise<void>((resolve) => (level = resolve));
			return working.getLevel(id);
		});
		await goTo('#TL-5555');
		fail();
		// The page has handled the rejection; the test only waits for it.
		await reads.mock.results[0]?.value.catch(() => {});
		await tick();
		await goTo('#TL-1');
		level();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(2));
		await vi.waitFor(() => expect(shown()).toHaveLength(commentPageComments));
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('reads the comments again when the address comes back, after their failure was shown', async () => {
		const { watched } = await openSidebar();
		const working = createFakeApi(localStorage, testToday, () => new Date());
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		vi.spyOn(console, 'error').mockImplementation(() => {});
		const reads = vi.spyOn(watched, 'listComments').mockRejectedValueOnce(new Error('server down'));
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await screen.findByRole('alert');
		let level = () => {};
		vi.spyOn(watched, 'getLevel').mockImplementationOnce(async (id) => {
			await new Promise<void>((resolve) => (level = resolve));
			return working.getLevel(id);
		});
		await goTo('#TL-5555');
		await goTo('#TL-1');
		level();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(2));
		await reads.mock.results[1]?.value;
		await tick();
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('reads a newly shown ticket once, though a read failed while the address was moving to it', async () => {
		const { api, watched } = await openSidebar();
		const other = await api.createTicket('Other', null, null);
		const working = createFakeApi(localStorage, testToday, () => new Date());
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		vi.spyOn(console, 'error').mockImplementation(() => {});
		let fail = () => {};
		const reads = vi.spyOn(watched, 'listComments').mockImplementationOnce(async () => {
			await new Promise<void>((resolve) => (fail = resolve));
			throw new Error('server down');
		});
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		let level = () => {};
		vi.spyOn(watched, 'getLevel').mockImplementationOnce(async (id) => {
			await new Promise<void>((resolve) => (level = resolve));
			return working.getLevel(id);
		});
		await goTo(`#${other.id}`);
		fail();
		// The page has handled the rejection; the test only waits for it.
		await reads.mock.results[0]?.value.catch(() => {});
		await tick();
		level();
		await screen.findByRole('heading', { level: 1, name: 'Other' });
		await vi.waitFor(() =>
			expect(reads.mock.calls.filter(([id]) => id === other.id)).toHaveLength(1)
		);
		await reads.mock.results.at(-1)?.value;
		await tick();
		expect(reads.mock.calls.filter(([id]) => id === other.id)).toHaveLength(1);
	});

	it('asks again for an older page that failed while the address was away, once it is back', async () => {
		const { observers, watched } = await openSidebar();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		let fail = () => {};
		const reads = vi.spyOn(watched, 'listComments').mockImplementationOnce(async () => {
			await new Promise<void>((resolve) => (fail = resolve));
			throw new Error('server down');
		});
		const oldest = observers.watching()!;
		oldest.observer.show(oldest.element);
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		const working = createFakeApi(localStorage, testToday, () => new Date());
		let level = () => {};
		vi.spyOn(watched, 'getLevel').mockImplementationOnce(async (id) => {
			await new Promise<void>((resolve) => (level = resolve));
			return working.getLevel(id);
		});
		await goTo('#TL-5555');
		fail();
		// The page has handled the rejection; the test only waits for it.
		await reads.mock.results[0]?.value.catch(() => {});
		await tick();
		await goTo('#TL-1');
		level();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(2));
		await reads.mock.results[1]?.value;
		await tick();
		// The pages read again are new, so the browser reports what shows again.
		const again = observers.watching()!;
		again.observer.show(again.element);
		await vi.waitFor(() => expect(shown()).toHaveLength(2 * commentPageComments));
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('says nothing when an older page fails after a reopened sidebar read a moved first page', async () => {
		const { api, watched, observers } = await openSidebar();
		await fireEvent.click(screen.getByRole('button', { name: 'Close the comments' }));
		await api.addComment('TL-1', 'Said elsewhere');
		const reads = vi.spyOn(watched, 'listComments');
		const working = createFakeApi(localStorage, testToday, () => new Date());
		vi.spyOn(console, 'error').mockImplementation(() => {});
		let releaseFirst = () => {};
		let failOlder = () => {};
		reads
			.mockImplementationOnce(async (ticketId, before) => {
				await new Promise<void>((resolve) => (releaseFirst = resolve));
				return working.listComments(ticketId, before);
			})
			.mockImplementationOnce(async () => {
				await new Promise<void>((resolve) => (failOlder = resolve));
				throw new Error('server down');
			});
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(1));
		const oldest = observers.watching()!;
		oldest.observer.show(oldest.element);
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(2));
		releaseFirst();
		await reads.mock.results[0]?.value;
		await tick();
		failOlder();
		// The page has handled the rejection; the test only waits for it.
		await reads.mock.results[1]?.value.catch(() => {});
		await tick();
		expect(screen.queryByRole('alert')).toBeNull();
	});
});

describe('the page, when the board is not live', () => {
	afterEach(() => {
		vi.useRealTimers();
	});

	const notLive = 'Not live: reconnecting…';
	const notSaved = "Can't reach the server, and the change was not saved.";

	// It renders the page under a watched `Api`, waits until it loads, then
	// fakes only its timeouts.
	async function renderLoaded() {
		const watched = renderWatched();
		await screen.findByRole('button', { name: 'Disk space alert' });
		vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'], shouldAdvanceTime: true });
		return watched;
	}

	// Renames TL-17 through its card editor.
	async function renameDiskAlert(): Promise<void> {
		await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-17' }));
		const form = within(screen.getByRole('form', { name: 'Edit TL-17' }));
		await fireEvent.input(form.getByLabelText('Name'), { target: { value: 'Disk alerts' } });
		await fireEvent.click(form.getByRole('button', { name: 'Save' }));
	}

	// Gives the text of the header's line on the stream.
	function liveLine(): string {
		return screen.getByRole('status').textContent ?? '';
	}

	it('says so once the stream has been down for 2 s', async () => {
		const { live } = await renderLoaded();
		live(false);
		await vi.advanceTimersByTimeAsync(1_999);
		expect(liveLine()).toBe('');
		await vi.advanceTimersByTimeAsync(1);
		expect(liveLine()).toBe(notLive);
	});

	it('says nothing of a stream down for less than 2 s, through each error', async () => {
		const { live } = await renderLoaded();
		live(false);
		await vi.advanceTimersByTimeAsync(1_000);
		live(false);
		await vi.advanceTimersByTimeAsync(999);
		live(true);
		await vi.advanceTimersByTimeAsync(5_000);
		expect(liveLine()).toBe('');
	});

	it('stops saying so when a stream opens', async () => {
		const { live } = await renderLoaded();
		live(false);
		await vi.advanceTimersByTimeAsync(2_000);
		live(true);
		await tick();
		expect(liveLine()).toBe('');
	});

	it("says so on a ticket's level too", async () => {
		const { live } = await renderLoaded();
		await goTo('#TL-1');
		await screen.findByRole('region', { name: 'TL-1' });
		live(false);
		await vi.advanceTimersByTimeAsync(2_000);
		expect(liveLine()).toBe(notLive);
	});

	it('says the server cannot be reached when an edit fails while the board is not live, until a stream opens', async () => {
		const { watched, live } = await renderLoaded();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.spyOn(watched, 'renameTicket').mockRejectedValue(new TypeError('Failed to fetch'));
		live(false);
		await vi.advanceTimersByTimeAsync(2_000);
		await renameDiskAlert();
		await vi.waitFor(() => expect(screen.getByRole('alert').textContent).toContain(notSaved));
		live(true);
		await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull());
	});

	it('gives a refusal its own words while the board is not live', async () => {
		const { watched, live } = await renderLoaded();
		vi.spyOn(watched, 'renameTicket').mockRejectedValue(new ApiError('not_found'));
		live(false);
		await vi.advanceTimersByTimeAsync(2_000);
		await renameDiskAlert();
		await vi.waitFor(() =>
			expect(screen.getByRole('alert').textContent).toContain(
				'That ticket, comment or decision is no longer on the board.'
			)
		);
	});

	it('takes away what a failed edit said while the board was not live, once an edit works', async () => {
		const { watched, live } = await renderLoaded();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.spyOn(watched, 'renameTicket').mockRejectedValueOnce(new TypeError('Failed to fetch'));
		live(false);
		await vi.advanceTimersByTimeAsync(2_000);
		await renameDiskAlert();
		await vi.waitFor(() => expect(screen.getByRole('alert').textContent).toContain(notSaved));
		await fireEvent.click(
			within(screen.getByRole('form', { name: 'Edit TL-17' })).getByRole('button', { name: 'Save' })
		);
		await vi.waitFor(() => expect(screen.queryByRole('alert')).toBeNull());
	});

	it('says something went wrong when an edit fails while the board is live', async () => {
		const { watched } = await renderLoaded();
		vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.spyOn(watched, 'renameTicket').mockRejectedValue(new TypeError('Failed to fetch'));
		await renameDiskAlert();
		await vi.waitFor(() =>
			expect(screen.getByRole('alert').textContent).toContain('Something went wrong')
		);
	});
});
