// @vitest-environment jsdom
import { describe, expect, it } from 'vitest';
import { fitToText } from './text-box';

const border = 2;

// jsdom lays nothing out, so the box reports what a browser would: its text
// is `textHeight` high, but `scrollHeight` is never less than the box's own
// inner height, as in a browser.
function box(textHeight: number): HTMLTextAreaElement {
	const textarea = document.createElement('textarea');
	const heightInner = () => {
		const set = textarea.style.height;
		return set === '' || set === 'auto' ? 0 : Number.parseFloat(set) - border;
	};
	Object.defineProperty(textarea, 'scrollHeight', {
		get: () => Math.max(textHeight, heightInner())
	});
	Object.defineProperty(textarea, 'clientHeight', { get: heightInner });
	Object.defineProperty(textarea, 'offsetHeight', { get: () => heightInner() + border });
	return textarea;
}

describe('fitToText', () => {
	it('makes the box as tall as its text and its border', () => {
		const textarea = box(120);
		fitToText(textarea);
		expect(textarea.style.height).toBe(`${120 + border}px`);
	});

	it('shrinks a box back once its text is shorter', () => {
		const textarea = box(30);
		textarea.style.height = `${120 + border}px`;
		fitToText(textarea);
		expect(textarea.style.height).toBe(`${30 + border}px`);
	});
});
