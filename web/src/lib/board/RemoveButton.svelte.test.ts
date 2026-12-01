// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import RemoveButton from './RemoveButton.svelte';
import { confirmMilliseconds } from './RemoveButton.svelte';

afterEach(() => {
	vi.useRealTimers();
});

function renderButton(saved = true) {
	const onEdit = vi.fn(async () => saved);
	render(RemoveButton, { ticketId: 'TL-5', onEdit });
	return onEdit;
}

const first = () => screen.getByRole('button', { name: 'Remove TL-5' });
const confirm = () => screen.getByRole('button', { name: 'Remove TL-5? Press again to remove it' });

describe('the Remove button', () => {
	it('asks again on the first press, and removes nothing', async () => {
		const onEdit = renderButton();
		await fireEvent.click(first());
		expect(confirm().textContent?.trim()).toBe('Remove?');
		expect(onEdit).not.toHaveBeenCalled();
	});

	it('removes the ticket, once, on the second press', async () => {
		const onEdit = renderButton();
		await fireEvent.click(first());
		await fireEvent.click(confirm());
		expect(onEdit).toHaveBeenCalledTimes(1);
		expect(onEdit).toHaveBeenCalledWith({ kind: 'removeTicket', ticketId: 'TL-5' });
	});

	it('takes no press while the remove is under way', async () => {
		const onEdit = vi.fn(() => new Promise<boolean>(() => {}));
		render(RemoveButton, { ticketId: 'TL-5', onEdit });
		await fireEvent.click(first());
		await fireEvent.click(confirm());
		expect(screen.getByRole('button', { name: /^Remove TL-5/ }).hasAttribute('disabled')).toBe(
			true
		);
	});

	it('asks again from the start after a remove is refused', async () => {
		const onEdit = renderButton(false);
		await fireEvent.click(first());
		await fireEvent.click(confirm());
		await vi.waitFor(() => expect(first().hasAttribute('disabled')).toBe(false));
		await fireEvent.click(first());
		expect(onEdit).toHaveBeenCalledTimes(1);
	});

	it('goes back on Escape, which nothing else then hears', async () => {
		const onEdit = renderButton();
		await fireEvent.click(first());
		const heard = vi.fn((event: KeyboardEvent) => event.defaultPrevented);
		window.addEventListener('keydown', heard);
		await fireEvent.keyDown(confirm(), { key: 'Escape' });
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
		await fireEvent.pointerDown(confirm());
		expect(confirm()).toBeTruthy();
		await fireEvent.pointerDown(document.body);
		expect(first()).toBeTruthy();
	});

	it('goes back once the wait is over, and not before', async () => {
		vi.useFakeTimers();
		const onEdit = renderButton();
		await fireEvent.click(first());
		await vi.advanceTimersByTimeAsync(confirmMilliseconds - 1);
		expect(confirm()).toBeTruthy();
		await vi.advanceTimersByTimeAsync(1);
		await fireEvent.click(first());
		expect(onEdit).not.toHaveBeenCalled();
	});
});
