// @vitest-environment jsdom
import { render, screen } from '@testing-library/svelte';
import { describe, expect, it } from 'vitest';
import MarkedText from './MarkedText.svelte';

// Gives the whole text shown, and the text of each mark in it.
function shown(text: string, marks: [number, number][]): { whole: string; marked: string[] } {
	const { container } = render(MarkedText, { text, marks });
	const marked = screen.queryAllByRole('mark').map((mark) => mark.textContent);
	return { whole: container.textContent, marked };
}

describe('MarkedText', () => {
	it('marks each part, at the start, in the middle and at the end', () => {
		const marks: [number, number][] = [
			[0, 6],
			[7, 13],
			[14, 17]
		];
		expect(shown('backup script now', marks)).toEqual({
			whole: 'backup script now',
			marked: ['backup', 'script', 'now']
		});
	});

	it('keeps touching marks apart', () => {
		const marks: [number, number][] = [
			[0, 4],
			[4, 6]
		];
		expect(shown('backup', marks)).toEqual({ whole: 'backup', marked: ['back', 'up'] });
	});

	it('counts in characters, so an emoji before a mark does not move it', () => {
		expect(shown('é 🙂 backup', [[4, 10]])).toEqual({ whole: 'é 🙂 backup', marked: ['backup'] });
	});
});
