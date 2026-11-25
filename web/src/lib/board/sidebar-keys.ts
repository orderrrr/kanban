import { tick } from 'svelte';

// The keys and focus of a sidebar (see `Sidebar.svelte`): the comments and
// the decisions pane lie in one place over the board, and close and take
// focus the same way.

// This finds the controls that open a sidebar, each marked
// `data-opens-sidebar`: the Comments button, the Decisions button and a
// card's "Waiting on a decision". A press on one is left to its own click,
// which opens its sidebar and closes any other.
export const sidebarOpeners = '[data-opens-sidebar]';

// Says whether an Escape keypress is free for a sidebar to close on: nothing
// else heard it first and marked it so, and it was not pressed in a field,
// where it gives up what was typed.
export function escapeIsFree(event: KeyboardEvent): boolean {
	if (event.key !== 'Escape' || event.defaultPrevented) return false;
	const inField =
		event.target instanceof Element &&
		event.target.closest('input, textarea, select, form') !== null;
	return !inField;
}

// When a sidebar opens with focus nowhere (the control that opened it went
// with the old view, or a browser does not focus a clicked button), focus
// goes to its first button: its close button.
export function focusIfLost(opened: HTMLElement): void {
	if (document.activeElement !== document.body) return;
	opened.querySelector('button')?.focus();
}

// Gives focus to the button that opens the sidebar `id`, the one whose
// `aria-controls` names it, when it is on the page.
export function focusOpener(id: string): void {
	const opener = document.querySelector(`button[aria-controls="${id}"]`);
	if (opener instanceof HTMLElement) opener.focus();
}

// Closes the sidebar `id` with `close`, from wherever the close comes. Focus
// inside it would fall to the page's start as it goes, so it goes to the
// button that opens it instead.
export async function closeKeepingFocus(id: string, close: () => void): Promise<void> {
	const focusInside = document.getElementById(id)?.contains(document.activeElement) ?? false;
	close();
	await tick();
	if (focusInside) focusOpener(id);
}

// After a press that closed a sidebar, drops the pointer click that follows
// it, so the press does nothing else. The sidebar is gone by the time the
// click comes, so the listener is the window's. A click from the keyboard (its
// `detail` is 0) is never dropped, and it, the next press or a key ends the
// wait, as a drag gives no click.
export function dropNextPointerClick(): void {
	const drop = (event: MouseEvent): void => {
		stop();
		if (event.detail === 0) return;
		event.preventDefault();
		event.stopPropagation();
	};
	const stop = (): void => {
		window.removeEventListener('click', drop, true);
		window.removeEventListener('pointerdown', stop, true);
		window.removeEventListener('keydown', stop, true);
	};
	// Added while the closing press is still under way, these hear only what
	// comes after it.
	window.addEventListener('click', drop, true);
	window.addEventListener('pointerdown', stop, true);
	window.addEventListener('keydown', stop, true);
}
