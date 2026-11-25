// Sizes a text box to its text, as far as its CSS `max-height`, after which it
// scrolls. The height covers the text and the border, which `scrollHeight`
// leaves out, so the box never scrolls before it reaches its limit. A box that
// is empty again shrinks back to its rows.
export function fitToText(textarea: HTMLTextAreaElement): void {
	textarea.style.height = 'auto';
	const border = textarea.offsetHeight - textarea.clientHeight;
	textarea.style.height = `${textarea.scrollHeight + border}px`;
}
