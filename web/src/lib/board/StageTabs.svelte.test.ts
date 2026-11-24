// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import type { Column } from '../types';
import StageTabs from './StageTabs.svelte';

const counts: Record<Column, number> = { backlog: 3, todo: 2, in_progress: 1, done: 0 };

function tabs() {
	return screen.getAllByRole('tab');
}

describe('StageTabs', () => {
	it('lists the four stages with their counts, the chosen one selected', () => {
		render(StageTabs, { counts, chosen: 'in_progress', dropStage: null, onChoose: () => {} });
		expect(screen.getByRole('tablist', { name: 'Stages' })).toBeTruthy();
		expect(tabs().map((tab) => tab.textContent?.replace(/\s+/g, ' ').trim())).toEqual([
			'Backlog 3',
			'To do 2',
			'In progress 1',
			'Done 0'
		]);
		expect(tabs().map((tab) => tab.getAttribute('aria-selected'))).toEqual([
			'false',
			'false',
			'true',
			'false'
		]);
		// Only the chosen tab is in the Tab order; the arrow keys reach the rest.
		expect(tabs().map((tab) => tab.getAttribute('tabindex'))).toEqual(['-1', '-1', '0', '-1']);
	});

	it('marks the stage a carried card would go to, and only that one', () => {
		render(StageTabs, { counts, chosen: 'in_progress', dropStage: 'done', onChoose: () => {} });
		expect(tabs().map((tab) => tab.hasAttribute('data-drop'))).toEqual([false, false, false, true]);
	});

	it('chooses a stage on a click', async () => {
		const onChoose = vi.fn();
		render(StageTabs, { counts, chosen: 'in_progress', dropStage: null, onChoose });
		await fireEvent.click(screen.getByRole('tab', { name: /^To do/ }));
		expect(onChoose).toHaveBeenCalledWith('todo');
	});

	it('leaves any other key alone', async () => {
		const onChoose = vi.fn();
		render(StageTabs, { counts, chosen: 'todo', dropStage: null, onChoose });
		const pressed = await fireEvent.keyDown(screen.getByRole('tab', { selected: true }), {
			key: 'Enter'
		});
		expect(onChoose).not.toHaveBeenCalled();
		expect(pressed).toBe(true);
	});

	it.each([
		['ArrowRight', 'in_progress', 'done'],
		['ArrowRight', 'done', 'backlog'],
		['ArrowLeft', 'backlog', 'done'],
		['ArrowLeft', 'in_progress', 'todo'],
		['Home', 'done', 'backlog'],
		['End', 'todo', 'done']
	] as const)('%s from %s chooses %s, and moves focus there', async (key, from, to) => {
		const onChoose = vi.fn();
		const { rerender } = render(StageTabs, { counts, chosen: from, dropStage: null, onChoose });
		const start = tabs().find((tab) => tab.getAttribute('aria-selected') === 'true');
		start?.focus();
		await fireEvent.keyDown(start ?? document.body, { key });
		expect(onChoose).toHaveBeenCalledWith(to);
		await rerender({ counts, chosen: to, dropStage: null, onChoose });
		expect(document.activeElement?.getAttribute('aria-selected')).toBe('true');
	});
});
