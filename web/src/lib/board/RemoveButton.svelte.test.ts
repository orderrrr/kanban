// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { afterEach, describe, expect, it, onTestFinished, vi } from 'vitest';
import RemoveButton, { confirmMilliseconds } from './RemoveButton.svelte';

afterEach(() => {
	vi.useRealTimers();
});

function renderButton(saved = true) {
	const onEdit = vi.fn(async () => saved);
	render(RemoveButton, { ticketId: 'TL-5', onEdit });
	return onEdit;
}

const first = () => screen.getByRole('button', { name: 'Remove TL-5' });
const asking = () => screen.getByRole('button', { name: 'Remove TL-5? Press again to remove it' });

describe('the Remove button', () => {
	it('asks again on the first press, and removes nothing', async () => {
		const onEdit = renderButton();
		await fireEvent.click(first());
		expect(asking().textContent?.trim()).toBe('Remove?');
		expect(onEdit).not.toHaveBeenCalled();
	});

	it('removes the ticket, once, on the second press', async () => {
		const onEdit = renderButton();
		await fireEvent.click(first());
		await fireEvent.click(asking());
		expect(onEdit).toHaveBeenCalledTimes(1);
		expect(onEdit).toHaveBeenCalledWith({ kind: 'removeTicket', ticketId: 'TL-5' });
	});

	it('takes the second click of a double-click as no press', async () => {
		const onEdit = renderButton();
		await fireEvent.click(first(), { detail: 1 });
		await fireEvent.click(asking(), { detail: 2 });
		expect(onEdit).not.toHaveBeenCalled();
		await fireEvent.click(asking(), { detail: 1 });
		expect(onEdit).toHaveBeenCalledTimes(1);
	});

	it('takes a held Enter on the button, which repeats, as no press', async () => {
		renderButton();
		await fireEvent.click(first());
		expect(await fireEvent.keyDown(asking(), { key: 'Enter', repeat: true })).toBe(false);
		expect(await fireEvent.keyDown(asking(), { key: 'Enter' })).toBe(true);
	});

	it('leaves a held Enter elsewhere, and other held keys, alone', async () => {
		renderButton();
		await fireEvent.click(first());
		const field = document.createElement('input');
		document.body.append(field);
		onTestFinished(() => field.remove());
		expect(await fireEvent.keyDown(field, { key: 'Enter', repeat: true })).toBe(true);
		expect(await fireEvent.keyDown(asking(), { key: 'ArrowDown', repeat: true })).toBe(true);
	});

	it('takes no press while the remove is under way', async () => {
		const onEdit = vi.fn(() => new Promise<boolean>(() => {}));
		render(RemoveButton, { ticketId: 'TL-5', onEdit });
		await fireEvent.click(first());
		await fireEvent.click(asking());
		expect(screen.getByRole('button', { name: /^Remove TL-5/ }).hasAttribute('disabled')).toBe(
			true
		);
	});

	it('stays disabled after a remove that worked, until the page moves on', async () => {
		renderButton(true);
		await fireEvent.click(first());
		await fireEvent.click(asking());
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(screen.getByRole('button', { name: /^Remove TL-5/ }).hasAttribute('disabled')).toBe(
			true
		);
	});

	it('asks again from the start after a remove is refused, with focus back on it', async () => {
		const onEdit = renderButton(false);
		await fireEvent.click(first());
		await fireEvent.click(asking());
		await vi.waitFor(() => expect(first().hasAttribute('disabled')).toBe(false));
		expect(document.activeElement).toBe(first());
		await fireEvent.click(first());
		expect(onEdit).toHaveBeenCalledTimes(1);
	});

	it('leaves focus where it went while a refused remove was under way', async () => {
		let finish: (saved: boolean) => void = () => {};
		const onEdit = vi.fn(() => new Promise<boolean>((resolve) => (finish = resolve)));
		render(RemoveButton, { ticketId: 'TL-5', onEdit });
		await fireEvent.click(first());
		await fireEvent.click(asking());
		const field = document.createElement('input');
		document.body.append(field);
		onTestFinished(() => field.remove());
		field.focus();
		finish(false);
		await vi.waitFor(() => expect(first().hasAttribute('disabled')).toBe(false));
		expect(document.activeElement).toBe(field);
	});

	it('goes back when focus leaves it', async () => {
		const onEdit = renderButton();
		await fireEvent.click(first());
		await fireEvent.focusOut(asking());
		await fireEvent.click(first());
		expect(onEdit).not.toHaveBeenCalled();
	});

	it('leaves Escape typed in a field to the field', async () => {
		renderButton();
		await fireEvent.click(first());
		const field = document.createElement('input');
		document.body.append(field);
		onTestFinished(() => field.remove());
		await fireEvent.keyDown(field, { key: 'Escape' });
		expect(asking()).toBeTruthy();
	});

	it('goes back on Escape, which nothing else then hears', async () => {
		const onEdit = renderButton();
		await fireEvent.click(first());
		const heard = vi.fn((event: KeyboardEvent) => event.defaultPrevented);
		window.addEventListener('keydown', heard);
		await fireEvent.keyDown(asking(), { key: 'Escape' });
		window.removeEventListener('keydown', heard);
		expect(heard).toHaveReturnedWith(true);
		await fireEvent.click(first());
		expect(onEdit).not.toHaveBeenCalled();
	});

	it('leaves Escape to others while it is not asking', async () => {
		renderButton();
		const heard = vi.fn((event: KeyboardEvent) => event.defaultPrevented);
		window.addEventListener('keydown', heard);
		await fireEvent.keyDown(window, { key: 'Escape' });
		window.removeEventListener('keydown', heard);
		expect(heard).toHaveReturnedWith(false);
	});

	it('goes back on a press elsewhere, and keeps asking on a press on itself', async () => {
		renderButton();
		await fireEvent.click(first());
		await fireEvent.pointerDown(asking());
		expect(asking()).toBeTruthy();
		await fireEvent.pointerDown(document.body);
		expect(first()).toBeTruthy();
	});

	it('goes back once the wait is over, and not before', async () => {
		vi.useFakeTimers();
		const onEdit = renderButton();
		await fireEvent.click(first());
		await vi.advanceTimersByTimeAsync(confirmMilliseconds - 1);
		expect(asking()).toBeTruthy();
		await vi.advanceTimersByTimeAsync(1);
		await fireEvent.click(first());
		expect(onEdit).not.toHaveBeenCalled();
	});
});
