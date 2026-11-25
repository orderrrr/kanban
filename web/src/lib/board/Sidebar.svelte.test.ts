// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import SidebarWithOpener from './SidebarWithOpener.test.svelte';

// Renders the sidebar's page and opens it with its button, which keeps focus.
async function opened(props: Record<string, unknown> = {}) {
	const outside = vi.fn();
	render(SidebarWithOpener, { ...props, onOutside: outside });
	const opener = screen.getByRole('button', { name: 'Notes' });
	opener.focus();
	await fireEvent.click(opener);
	const sidebar = within(screen.getByRole('complementary', { name: /^Notes/ }));
	return { opener, sidebar, outside };
}

const closed = () => screen.queryByRole('complementary', { name: /^Notes/ }) === null;

// A press as a pointer gives it: the press, then its click.
async function press(element: Element) {
	const pressed = await fireEvent.pointerDown(element, { button: 0, isPrimary: true });
	await fireEvent.click(element, { detail: 1 });
	return pressed;
}

describe('a sidebar', () => {
	it('is named by its title, with its count when it has one', async () => {
		const { sidebar } = await opened({ count: 4 });
		expect(sidebar.getByRole('heading', { level: 2, name: 'Notes 4' })).toBeTruthy();
		expect(sidebar.getByRole('button', { name: 'Close the notes' })).toBeTruthy();
	});

	it('shows no count when it has none', async () => {
		const { sidebar } = await opened();
		expect(sidebar.getByRole('heading', { level: 2, name: 'Notes' })).toBeTruthy();
	});

	it('holds what goes under the title in its header', async () => {
		const { sidebar } = await opened({ withBelow: true });
		expect(sidebar.getByText('Under the title')).toBeTruthy();
	});

	it('closes with its close button, and gives focus back to the button that opened it', async () => {
		const { opener, sidebar } = await opened();
		await fireEvent.click(sidebar.getByRole('button', { name: 'Close the notes' }));
		expect(closed()).toBe(true);
		expect(document.activeElement).toBe(opener);
	});

	it('closes on Escape, but not on an Escape in a field', async () => {
		const { opener, sidebar } = await opened();
		await fireEvent.keyDown(sidebar.getByLabelText('Inside field'), { key: 'Escape' });
		expect(closed()).toBe(false);
		await fireEvent.keyDown(window, { key: 'Escape' });
		expect(closed()).toBe(true);
		expect(document.activeElement).toBe(opener);
	});

	it('closes on a press outside, and the press does nothing else', async () => {
		const { opener, outside } = await opened();
		const pressed = await press(screen.getByRole('button', { name: 'Outside' }));
		expect(pressed).toBe(false);
		expect(closed()).toBe(true);
		expect(outside).not.toHaveBeenCalled();
		expect(document.activeElement).toBe(opener);
	});

	it('drops only the click of that press, never a click from the keyboard', async () => {
		const { outside } = await opened();
		const button = screen.getByRole('button', { name: 'Outside' });
		await fireEvent.pointerDown(button, { button: 0, isPrimary: true });
		await fireEvent.click(button, { detail: 0 });
		expect(outside).toHaveBeenCalledTimes(1);
		await fireEvent.click(button, { detail: 1 });
		expect(outside).toHaveBeenCalledTimes(2);
	});

	it('drops no click after a press that gave none, as a drag gives none', async () => {
		const { outside } = await opened();
		const button = screen.getByRole('button', { name: 'Outside' });
		await fireEvent.pointerDown(button, { button: 0, isPrimary: true });
		await fireEvent.pointerUp(button, { button: 0, isPrimary: true });
		await fireEvent.pointerDown(button, { button: 0, isPrimary: true });
		await fireEvent.click(button, { detail: 1 });
		expect(outside).toHaveBeenCalledTimes(1);
	});

	it('stays open on a press inside it', async () => {
		const { sidebar } = await opened();
		await press(sidebar.getByLabelText('Inside field'));
		expect(closed()).toBe(false);
	});

	it('leaves a press on a button that opens a sidebar to that button', async () => {
		const { opener } = await opened();
		await fireEvent.pointerDown(opener, { button: 0, isPrimary: true });
		expect(closed()).toBe(false);
		// The button's own click closes it, once.
		await fireEvent.click(opener, { detail: 1 });
		expect(closed()).toBe(true);
	});

	it('leaves focus in a field outside it where it is when it closes', async () => {
		await opened();
		const field = screen.getByLabelText('Outside field');
		field.focus();
		await fireEvent.keyDown(window, { key: 'Escape' });
		expect(closed()).toBe(true);
		expect(document.activeElement).toBe(field);
	});

	it('gives focus to its close button when it opens with focus nowhere', async () => {
		render(SidebarWithOpener);
		const opener = screen.getByRole('button', { name: 'Notes' });
		if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
		await fireEvent.click(opener);
		const sidebar = within(screen.getByRole('complementary', { name: /^Notes/ }));
		expect(document.activeElement).toBe(sidebar.getByRole('button', { name: 'Close the notes' }));
	});
});
