// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import type { TicketColour } from '../types';
import type { Edit } from './edits';
import ColourPicker from './ColourPicker.svelte';

function renderPicker(colour: TicketColour | null, answer = true) {
	const onEdit = vi.fn(async (_edit: Edit) => answer);
	const view = render(ColourPicker, { ticket: { id: 'TL-7', colour }, onEdit });
	return { onEdit, view };
}

function checked(): string[] {
	return screen
		.getAllByRole('radio')
		.filter((radio) => radio instanceof HTMLInputElement && radio.checked)
		.map((radio) => radio.getAttribute('aria-label') ?? '');
}

describe('the colour row', () => {
	it('offers None and the six colours, by name, as one group', () => {
		renderPicker(null);
		expect(screen.getByRole('group', { name: 'Colour' })).toBeTruthy();
		const names = screen.getAllByRole('radio').map((radio) => radio.getAttribute('aria-label'));
		expect(names).toEqual(['None', 'Red', 'Orange', 'Yellow', 'Green', 'Blue', 'Purple']);
	});

	it("checks the ticket's colour", () => {
		renderPicker('green');
		expect(checked()).toEqual(['Green']);
	});

	it('checks None for a ticket with no colour', () => {
		renderPicker(null);
		expect(checked()).toEqual(['None']);
	});

	it('asks to set a colour, and to clear it', async () => {
		const { onEdit } = renderPicker('green');
		await fireEvent.click(screen.getByRole('radio', { name: 'Blue' }));
		await fireEvent.click(screen.getByRole('radio', { name: 'None' }));
		expect(onEdit.mock.calls).toEqual([
			[{ kind: 'setColour', ticketId: 'TL-7', colour: 'blue' }],
			[{ kind: 'setColour', ticketId: 'TL-7', colour: null }]
		]);
	});

	it("shows the ticket's colour again when the change is refused", async () => {
		const { onEdit } = renderPicker('green', false);
		await fireEvent.click(screen.getByRole('radio', { name: 'Red' }));
		await vi.waitFor(() => expect(onEdit).toHaveBeenCalled());
		await vi.waitFor(() => expect(checked()).toEqual(['Green']));
	});

	it('sends one change at a time, and then only the last one chosen', async () => {
		const answers: ((made: boolean) => void)[] = [];
		const onEdit = vi.fn((_edit: Edit) => new Promise<boolean>((answer) => answers.push(answer)));
		render(ColourPicker, { ticket: { id: 'TL-7', colour: null }, onEdit });
		for (const name of ['Red', 'Orange', 'Yellow']) {
			await fireEvent.click(screen.getByRole('radio', { name }));
		}
		expect(onEdit.mock.calls.map(([edit]) => edit)).toEqual([
			{ kind: 'setColour', ticketId: 'TL-7', colour: 'red' }
		]);
		answers[0]?.(true);
		await vi.waitFor(() => expect(onEdit).toHaveBeenCalledTimes(2));
		expect(onEdit.mock.calls[1]?.[0]).toEqual({
			kind: 'setColour',
			ticketId: 'TL-7',
			colour: 'yellow'
		});
	});

	it('keeps the check on the choice still to send when an earlier answer lands', async () => {
		const answers: ((made: boolean) => void)[] = [];
		const onEdit = vi.fn((_edit: Edit) => new Promise<boolean>((answer) => answers.push(answer)));
		const view = render(ColourPicker, { ticket: { id: 'TL-7', colour: null }, onEdit });
		for (const name of ['Red', 'Orange', 'Yellow']) {
			await fireEvent.click(screen.getByRole('radio', { name }));
		}
		await view.rerender({ ticket: { id: 'TL-7', colour: 'red' } });
		answers[0]?.(true);
		await vi.waitFor(() => expect(onEdit).toHaveBeenCalledTimes(2));
		expect(checked()).toEqual(['Yellow']);
	});

	it("shows the ticket's colour again when the last of several choices is refused", async () => {
		const answers: ((made: boolean) => void)[] = [];
		const onEdit = vi.fn((_edit: Edit) => new Promise<boolean>((answer) => answers.push(answer)));
		const view = render(ColourPicker, { ticket: { id: 'TL-7', colour: null }, onEdit });
		for (const name of ['Red', 'Orange', 'Yellow']) {
			await fireEvent.click(screen.getByRole('radio', { name }));
		}
		await view.rerender({ ticket: { id: 'TL-7', colour: 'red' } });
		answers[0]?.(true);
		await vi.waitFor(() => expect(onEdit).toHaveBeenCalledTimes(2));
		answers[1]?.(false);
		await vi.waitFor(() => expect(checked()).toEqual(['Red']));
	});

	it('follows the ticket when its colour changes', async () => {
		const { view } = renderPicker('green');
		await view.rerender({ ticket: { id: 'TL-7', colour: 'purple' } });
		expect(checked()).toEqual(['Purple']);
	});
});
