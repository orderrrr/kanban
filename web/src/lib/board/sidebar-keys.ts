// The comments sidebar and the decisions pane lie in one place over the board,
// and close and take focus the same way.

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
	opened.querySelector<HTMLElement>('button')?.focus();
}
