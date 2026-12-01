// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { reloadPage } from '../lib/board/reload';
import { createFakeApi } from '../lib/fake-api';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

vi.mock('../lib/board/reload', () => ({ reloadPage: vi.fn() }));

afterEach(() => {
	localStorage.clear();
	location.hash = '';
	vi.clearAllMocks();
});

// The page under an `Api` whose report of a new build the test drives.
function renderWatched() {
	const api = createFakeApi(localStorage, testToday, () => new Date());
	let newVersion = (): void => {};
	const watched: Api = {
		...api,
		watch(_onChange, onNewVersion) {
			newVersion = onNewVersion;
			return () => {};
		}
	};
	render(PageWithApi, { api: watched });
	return { served: () => newVersion() };
}

describe('a new build of the page', () => {
	it('loads at once when no field holds text', async () => {
		const { served } = renderWatched();
		await screen.findByRole('button', { name: 'Login page' });
		served();
		expect(reloadPage).toHaveBeenCalledOnce();
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('loads at once though an empty field is open', async () => {
		location.hash = '#TL-1';
		const { served } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		await screen.findByLabelText('Write a comment');
		served();
		expect(reloadPage).toHaveBeenCalledOnce();
	});

	it('keeps saying a new version is ready, with Reload, though an edit fails after it', async () => {
		location.hash = '#TL-1';
		const { served } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		const box = await screen.findByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'Half written' } });
		served();
		await screen.findByText('A new version of the board is ready.');
		// TL-1 has sub-tickets, so it cannot be removed.
		await fireEvent.click(screen.getByRole('button', { name: 'Remove TL-1' }));
		await fireEvent.click(
			screen.getByRole('button', { name: 'Remove TL-1? Press again to remove it' })
		);
		await screen.findByText(/still has sub-tickets/);
		expect(screen.getByText('A new version of the board is ready.')).toBeTruthy();
		expect(screen.getByRole('button', { name: 'Reload' })).toBeTruthy();
	});

	it('loads at once when a field holds only spaces', async () => {
		location.hash = '#TL-1';
		const { served } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		const box = await screen.findByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: '   ' } });
		served();
		expect(reloadPage).toHaveBeenCalledOnce();
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('says a new version is ready, and loads it from Reload, when a field holds text', async () => {
		location.hash = '#TL-1';
		const { served } = renderWatched();
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(screen.getByRole('button', { name: /^Comments/ }));
		const box = await screen.findByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'Half written' } });
		served();
		expect(reloadPage).not.toHaveBeenCalled();
		expect((await screen.findByRole('alert')).textContent).toContain(
			'A new version of the board is ready.'
		);
		await fireEvent.click(screen.getByRole('button', { name: 'Reload' }));
		expect(reloadPage).toHaveBeenCalledOnce();
	});
});
