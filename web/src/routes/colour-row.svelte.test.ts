// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import { ticketTints } from '../lib/board/stages';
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

// Finds the Colour group in `container`, by default the whole page.
function colours(container: HTMLElement = document.body) {
	return within(within(container).getByRole('group', { name: 'Colour' }));
}

// Reads the card `id` from the top level as the board has saved it.
async function savedCard(api: Api, id: string) {
	const level = await api.getLevel(null);
	return Object.values(level.columns)
		.flatMap((column) => column.cards)
		.find((each) => each.id === id);
}

describe("a ticket's colour row", () => {
	it('sets the colour on the board, and keeps focus on the choice', async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date());
		await openLoginPage(api);
		const chosen = colours().getByRole('radio', { name: 'Purple' });
		chosen.focus();
		await fireEvent.click(chosen);
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		const card = await savedCard(api, 'TL-1');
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

// Renders the board over `api` and opens TL-1's card edit with its pencil.
async function openCardEdit(api: Api): Promise<HTMLElement> {
	render(PageWithApi, { api });
	const card = await screen.findByRole('article', { name: /^TL-1 / });
	await fireEvent.click(within(card).getByRole('button', { name: 'Edit TL-1' }));
	return screen.getByRole('form', { name: 'Edit TL-1' });
}

function cardTint(): string {
	const card = screen.getByRole('article', { name: /^TL-1 / });
	return card.style.getPropertyValue('--card-tint');
}

describe("a card's edit", () => {
	it('sets the colour, tints the card, and stays open', async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date());
		const editor = await openCardEdit(api);
		const colourRow = colours(editor);
		await fireEvent.click(colourRow.getByRole('radio', { name: 'Purple' }));
		await vi.waitFor(() => expect(cardTint()).toBe(ticketTints.purple.tint));
		expect(screen.getByRole('form', { name: 'Edit TL-1' })).toBe(editor);
	});

	it('clears the colour with None', async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date());
		const editor = await openCardEdit(api);
		const colourRow = colours(editor);
		await fireEvent.click(colourRow.getByRole('radio', { name: 'Purple' }));
		await vi.waitFor(() => expect(cardTint()).toBe(ticketTints.purple.tint));
		await fireEvent.click(colourRow.getByRole('radio', { name: 'None' }));
		await vi.waitFor(() => expect(cardTint()).toBe(''));
	});

	it('says why a refused colour was not set, and leaves the card as it was', async () => {
		const fake = createFakeApi(localStorage, testToday, () => new Date());
		const refusing: Api = {
			...fake,
			setColour: async () => {
				throw new ApiError('bad_colour');
			}
		};
		const editor = await openCardEdit(refusing);
		const colourRow = colours(editor);
		await fireEvent.click(colourRow.getByRole('radio', { name: 'Red' }));
		expect((await screen.findByRole('alert')).textContent).toContain('not one the board offers');
		const none = colourRow.getByRole('radio', { name: 'None' });
		expect(none instanceof HTMLInputElement && none.checked).toBe(true);
		expect(cardTint()).toBe('');
	});

	// Firefox and Safari on macOS do not focus a pressed radio, so focus would
	// leave the fields and the edit would save and close under the press.
	it('stops a press on a swatch from moving focus', async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date());
		const editor = await openCardEdit(api);
		const red = within(editor).getByRole('radio', { name: 'Red' });
		const pressed = await fireEvent.pointerDown(red, { button: 0, isPrimary: true });
		expect(pressed).toBe(false);
	});

	it('lets a press on the name through, so it can take the caret', async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date());
		const editor = await openCardEdit(api);
		const name = within(editor).getByLabelText('Name');
		const pressed = await fireEvent.pointerDown(name, { button: 0, isPrimary: true });
		expect(pressed).toBe(true);
	});

	it('undoes the name and closes on Escape from a swatch', async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date());
		const editor = await openCardEdit(api);
		await fireEvent.input(within(editor).getByLabelText('Name'), {
			target: { value: 'Thrown away' }
		});
		await fireEvent.keyDown(within(editor).getByRole('radio', { name: 'Red' }), { key: 'Escape' });
		expect(screen.queryByRole('form', { name: 'Edit TL-1' })).toBeNull();
		expect(screen.getByRole('article', { name: /^TL-1 Login page/ })).toBeTruthy();
		const card = await savedCard(api, 'TL-1');
		expect(card?.name).toBe('Login page');
	});

	it("is not in the open ticket's edit, whose details have the row", async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date());
		await openLoginPage(api);
		await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-1' }));
		const editor = screen.getByRole('form', { name: 'Edit TL-1' });
		expect(within(editor).queryByRole('group', { name: 'Colour' })).toBeNull();
	});
});
