// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	location.hash = '';
	vi.restoreAllMocks();
});

// The page under an `Api` whose `watch` the test drives. Changes made
// straight through `api` stand for changes made elsewhere: the page learns of
// them only when the test reports a change.
function renderWatched() {
	const api = createFakeApi(localStorage, testToday, () => new Date());
	let report = (): void => {};
	const stop = vi.fn();
	const watched: Api = {
		...api,
		watch(onChange) {
			report = onChange;
			return stop;
		}
	};
	// Each read of the page reads the open level once, so this counts reads.
	const reads = vi.spyOn(watched, 'getLevel');
	const { unmount } = render(PageWithApi, { api: watched });
	return { api, reads, stop, unmount, changed: () => report() };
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
		expect(screen.getByRole('region', { name: /^Comments/ })).toBeTruthy();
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
		expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
		// Unlike a failed refresh, the notice stays through a later working read.
		const readsBefore = reads.mock.calls.length;
		changed();
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(readsBefore + 1));
		expect(screen.getByRole('alert').textContent).toContain('TL-17 was removed elsewhere.');
	});

	it('says nothing of an address that names no ticket', async () => {
		location.hash = '#TL-999';
		const { reads, changed } = renderWatched();
		await screen.findByRole('button', { name: 'Login page' });
		changed();
		// Each read asks for TL-999, then for the top level.
		await vi.waitFor(() => expect(reads).toHaveBeenCalledTimes(4));
		expect(screen.queryByRole('alert')).toBeNull();
	});
});
