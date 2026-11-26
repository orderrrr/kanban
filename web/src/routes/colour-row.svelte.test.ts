// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import { ApiError } from '../lib/types';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	location.hash = '';
});

// Renders the page on TL-1 ("Login page") over `api`, once its heading shows.
async function openLoginPage(api: Api): Promise<void> {
	location.hash = '#TL-1';
	render(PageWithApi, { api });
	await screen.findByRole('heading', { level: 1, name: 'Login page' });
}

function colours() {
	return within(screen.getByRole('group', { name: 'Colour' }));
}

describe("a ticket's colour row", () => {
	it('sets the colour on the board, and keeps focus on the choice', async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date());
		await openLoginPage(api);
		const chosen = colours().getByRole('radio', { name: 'Purple' });
		chosen.focus();
		await fireEvent.click(chosen);
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		const level = await api.getLevel(null);
		const card = Object.values(level.columns)
			.flatMap((column) => column.cards)
			.find((each) => each.id === 'TL-1');
		expect(card?.colour).toBe('purple');
		const purple = colours().getByRole('radio', { name: 'Purple' });
		await vi.waitFor(() => expect(purple instanceof HTMLInputElement && purple.checked).toBe(true));
		expect(document.activeElement).toBe(purple);
	});

	it('checks the colour the board answers with, not the one clicked', async () => {
		const fake = createFakeApi(localStorage, testToday, () => new Date());
		const answersBlue: Api = { ...fake, setColour: (id) => fake.setColour(id, 'blue') };
		await openLoginPage(answersBlue);
		await fireEvent.click(colours().getByRole('radio', { name: 'Red' }));
		const blue = colours().getByRole('radio', { name: 'Blue' });
		await vi.waitFor(() => expect(blue instanceof HTMLInputElement && blue.checked).toBe(true));
	});

	it('says why a refused colour was not set, and keeps the one the ticket has', async () => {
		const fake = createFakeApi(localStorage, testToday, () => new Date());
		const refusing: Api = {
			...fake,
			setColour: async () => {
				throw new ApiError('bad_colour');
			}
		};
		await openLoginPage(refusing);
		await fireEvent.click(colours().getByRole('radio', { name: 'Red' }));
		expect((await screen.findByRole('alert')).textContent).toContain('not one the board offers');
		const none = colours().getByRole('radio', { name: 'None' });
		expect(none instanceof HTMLInputElement && none.checked).toBe(true);
	});
});
