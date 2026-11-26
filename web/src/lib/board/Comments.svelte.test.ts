// @vitest-environment jsdom
import { render } from '@testing-library/svelte';
import { tick } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Ticket } from '../types';
import Comments from './Comments.svelte';

afterEach(() => {
	vi.useRealTimers();
	vi.restoreAllMocks();
});

const ticket: Ticket = {
	id: 'TL-1',
	name: 'Login page',
	column: 'todo',
	schedule: null,
	parent: null,
	description: '',
	colour: null
};

const pages = {
	ticketId: 'TL-1',
	comments: [
		{
			id: 'C-2',
			ticketId: 'TL-1',
			ticketName: 'Login page',
			text: 'Newer',
			at: '2026-11-25T09:00:00.000Z'
		},
		{
			id: 'C-1',
			ticketId: 'TL-1',
			ticketName: 'Login page',
			text: 'Older',
			at: '2026-11-24T09:00:00.000Z'
		}
	],
	next: null
};

function renderComments(marked: string | null) {
	const onMarkDone = vi.fn();
	const scrolled = vi.spyOn(Element.prototype, 'scrollIntoView');
	render(Comments, {
		ticket,
		pages,
		count: 2,
		onMore: () => {},
		marked,
		onMarkDone,
		text: '',
		onText: () => {},
		onEdit: async () => true,
		onClose: () => {}
	});
	return { onMarkDone, scrolled };
}

describe('a marked comment', () => {
	it('comes into sight, and reports after two seconds that it was shown', async () => {
		vi.useFakeTimers();
		const { onMarkDone, scrolled } = renderComments('C-1');
		await tick();
		const shown = scrolled.mock.contexts.map((element) =>
			element instanceof Element ? element.textContent : null
		);
		expect(shown).toEqual([expect.stringContaining('Older')]);
		vi.advanceTimersByTime(1999);
		expect(onMarkDone).not.toHaveBeenCalled();
		vi.advanceTimersByTime(1);
		expect(onMarkDone).toHaveBeenCalledTimes(1);
	});

	it('is not sought when none is marked', async () => {
		vi.useFakeTimers();
		const { onMarkDone, scrolled } = renderComments(null);
		await tick();
		vi.advanceTimersByTime(2000);
		expect(scrolled).not.toHaveBeenCalled();
		expect(onMarkDone).not.toHaveBeenCalled();
	});
});
