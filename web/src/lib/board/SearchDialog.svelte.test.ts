// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';
import type { SearchPage, SearchResult } from '../types';
import { ApiError, searchQueryCharsMax } from '../types';
import SearchDialog from './SearchDialog.svelte';

const byName: SearchResult = {
	ticketId: 'TL-7',
	ticketName: 'Nightly backup script',
	column: 'in_progress',
	match: { in: 'name', marks: [[8, 14]] }
};
const byComment: SearchResult = {
	ticketId: 'TL-3',
	ticketName: 'Weekly report',
	column: 'done',
	match: {
		in: 'comment',
		text: 'The backup ran',
		marks: [[4, 10]],
		commentId: 'C-9',
		at: '2026-11-25T08:00:00.000Z'
	}
};
const byDescription: SearchResult = {
	ticketId: 'TL-4',
	ticketName: 'Disk alerts',
	column: 'todo',
	match: { in: 'description', text: 'Check the backup disk', marks: [[10, 16]] }
};

// A search the test answers by hand: each call waits until the test settles it.
function heldSearch() {
	const calls: {
		query: string;
		answer: (page: SearchPage) => void;
		fail: (error: unknown) => void;
	}[] = [];
	const search = vi.fn(
		(query: string) =>
			new Promise<SearchPage>((answer, fail) => {
				calls.push({ query, answer, fail });
			})
	);
	return { search, calls };
}

function renderDialog(search: (query: string) => Promise<SearchPage>) {
	const onOpen = vi.fn();
	const onClose = vi.fn();
	const onFault = vi.fn();
	render(SearchDialog, { search, onOpen, onClose, onFault });
	const box = screen.getByRole('combobox', { name: 'Search the board' });
	return { box, onOpen, onClose, onFault };
}

// Lets the promises the test settled run their `then`s, and Svelte update.
async function settle(): Promise<void> {
	for (let turn = 0; turn < 5; turn++) await Promise.resolve();
}

async function type(box: HTMLElement, text: string): Promise<void> {
	await fireEvent.input(box, { target: { value: text } });
}

describe('the search dialog', () => {
	it('opens as a modal dialog with focus in its box', () => {
		const { box } = renderDialog(heldSearch().search);
		expect(screen.getByRole('dialog', { name: 'Search' })).toBeTruthy();
		expect(document.activeElement).toBe(box);
		expect(box.getAttribute('maxlength')).toBe(String(searchQueryCharsMax));
	});

	it('shows nothing, and sends nothing, before 3 characters', async () => {
		const { search } = heldSearch();
		const { box } = renderDialog(search);
		expect(screen.getByRole('status').textContent).toBe('');
		await type(box, ' ab ');
		expect(search).not.toHaveBeenCalled();
		expect(screen.getByRole('status').textContent).toBe('');
		expect(screen.queryAllByRole('option')).toEqual([]);
	});

	it('shows each result with its name, ID, stage and where it matched', async () => {
		const { search, calls } = heldSearch();
		const { box } = renderDialog(search);
		await type(box, 'backup');
		expect(calls.map((call) => call.query)).toEqual(['backup']);
		calls[0]?.answer({ results: [byName, byComment, byDescription], capped: false });
		await settle();
		const options = screen.getAllByRole('option');
		expect(options).toHaveLength(3);
		expect(screen.getByRole('status').textContent).toBe('3 results');
		const [first, second, third] = options;
		if (first === undefined || second === undefined || third === undefined) return;
		expect(first.textContent).toContain('Nightly backup script');
		expect(first.textContent).toContain('TL-7');
		expect(first.textContent).toContain('In progress');
		expect(within(first).getByRole('mark').textContent).toBe('backup');
		expect(second.textContent).toContain('Comment');
		expect(second.textContent).toContain('The backup ran');
		expect(within(second).getByRole('time').getAttribute('datetime')).toBe(
			'2026-11-25T08:00:00.000Z'
		);
		expect(third.textContent).toContain('Description');
		expect(third.textContent).toContain('Check the backup disk');
	});

	it('says when nothing is found', async () => {
		const { search, calls } = heldSearch();
		const { box } = renderDialog(search);
		await type(box, 'zzz');
		calls[0]?.answer({ results: [], capped: false });
		await settle();
		expect(screen.getByRole('status').textContent).toBe('Nothing found');
		expect(screen.queryAllByRole('option')).toEqual([]);
	});

	it('says under the results when the search stopped at its cap', async () => {
		const { search, calls } = heldSearch();
		const { box } = renderDialog(search);
		await type(box, 'backup');
		calls[0]?.answer({ results: [byName], capped: true });
		await settle();
		expect(screen.getByText('Showing the newest matches only')).toBeTruthy();
		expect(screen.getByRole('status').textContent?.trim()).toBe(
			'1 result. Showing the newest matches only'
		);
		await type(box, 'backups');
		calls[1]?.answer({ results: [byName], capped: false });
		await settle();
		expect(screen.queryByText('Showing the newest matches only')).toBeNull();
		expect(screen.getByRole('status').textContent?.trim()).toBe('1 result');
	});

	it('says the search stopped at its cap when it found nothing', async () => {
		const { search, calls } = heldSearch();
		const { box } = renderDialog(search);
		await type(box, 'zzz');
		calls[0]?.answer({ results: [], capped: true });
		await settle();
		expect(screen.getByRole('status').textContent?.trim()).toBe(
			'Nothing found. Showing the newest matches only'
		);
	});

	it('reads one search at a time, and then only the last one typed', async () => {
		const { search, calls } = heldSearch();
		const { box } = renderDialog(search);
		await type(box, 'bac');
		await type(box, 'back');
		await type(box, 'backu');
		expect(calls.map((call) => call.query)).toEqual(['bac']);
		calls[0]?.answer({ results: [byDescription], capped: false });
		await settle();
		expect(calls.map((call) => call.query)).toEqual(['bac', 'backu']);
		calls[1]?.answer({ results: [byName], capped: false });
		await settle();
		const options = screen.getAllByRole('option');
		expect(options.map((option) => option.textContent?.includes('TL-7'))).toEqual([true]);
	});

	it('chooses with Up and Down, and opens with Enter', async () => {
		const { search, calls } = heldSearch();
		const { box, onOpen } = renderDialog(search);
		await type(box, 'backup');
		calls[0]?.answer({ results: [byName, byComment], capped: false });
		await settle();
		const [first, second] = screen.getAllByRole('option');
		expect(box.getAttribute('aria-activedescendant')).toBe(first?.id);
		expect(first?.getAttribute('aria-selected')).toBe('true');
		await fireEvent.keyDown(box, { key: 'ArrowDown' });
		expect(box.getAttribute('aria-activedescendant')).toBe(second?.id);
		await fireEvent.keyDown(box, { key: 'ArrowDown' });
		expect(box.getAttribute('aria-activedescendant')).toBe(second?.id);
		await fireEvent.keyDown(box, { key: 'ArrowUp' });
		await fireEvent.keyDown(box, { key: 'ArrowUp' });
		expect(box.getAttribute('aria-activedescendant')).toBe(first?.id);
		await fireEvent.keyDown(box, { key: 'ArrowDown' });
		await fireEvent.keyDown(box, { key: 'Enter' });
		expect(onOpen).toHaveBeenCalledWith(byComment);
	});

	it('opens a result on a click', async () => {
		const { search, calls } = heldSearch();
		const { box, onOpen } = renderDialog(search);
		await type(box, 'backup');
		calls[0]?.answer({ results: [byName, byComment], capped: false });
		await settle();
		const option = screen.getByText('Weekly report');
		// A press on a result keeps focus in the box.
		expect(await fireEvent.mouseDown(option)).toBe(false);
		await fireEvent.click(option);
		expect(onOpen).toHaveBeenCalledWith(byComment);
	});

	it('stays open and says why when a result cannot open', async () => {
		const { search, calls } = heldSearch();
		const onOpen = vi.fn(() => Promise.reject(new ApiError('not_found')));
		const onFault = vi.fn();
		render(SearchDialog, { search, onOpen, onClose: vi.fn(), onFault });
		const box = screen.getByRole('combobox', { name: 'Search the board' });
		await type(box, 'backup');
		calls[0]?.answer({ results: [byName], capped: false });
		await settle();
		await fireEvent.keyDown(box, { key: 'Enter' });
		await settle();
		expect(screen.getByRole('alert').textContent).toContain('no longer on the board');
		expect(screen.getAllByRole('option')).toHaveLength(1);
		expect(onFault).not.toHaveBeenCalled();
		// Typing again takes the message away.
		await type(box, 'backups');
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('opens nothing on Enter with no results', async () => {
		const { search } = heldSearch();
		const { box, onOpen } = renderDialog(search);
		await fireEvent.keyDown(box, { key: 'Enter' });
		expect(onOpen).not.toHaveBeenCalled();
	});

	it('closes on Escape and on a press outside it', async () => {
		const { onClose } = renderDialog(heldSearch().search);
		const dialog = screen.getByRole('dialog', { name: 'Search' });
		await fireEvent(dialog, new Event('cancel', { cancelable: true }));
		expect(onClose).toHaveBeenCalledTimes(1);
		// A press on the backdrop lands on the dialog itself.
		await fireEvent.mouseDown(dialog);
		await fireEvent.click(dialog);
		expect(onClose).toHaveBeenCalledTimes(2);
		await fireEvent.mouseDown(screen.getByRole('combobox'));
		await fireEvent.click(screen.getByRole('combobox'));
		expect(onClose).toHaveBeenCalledTimes(2);
		// A text selection begun in the box and let go outside is not a press outside.
		await fireEvent.mouseDown(screen.getByRole('combobox'));
		await fireEvent.click(dialog);
		expect(onClose).toHaveBeenCalledTimes(2);
		// A close by the browser reaches the owner too.
		await fireEvent(dialog, new Event('close'));
		expect(onClose).toHaveBeenCalledTimes(3);
	});

	it('closes with its Close button, which a phone shows', async () => {
		const { onClose } = renderDialog(heldSearch().search);
		await fireEvent.click(screen.getByRole('button', { name: 'Close the search' }));
		expect(onClose).toHaveBeenCalledTimes(1);
	});

	it('shows a refusal in plain words', async () => {
		const { search, calls } = heldSearch();
		const { box, onFault } = renderDialog(search);
		await type(box, 'backup');
		calls[0]?.fail(new ApiError('too_long'));
		await settle();
		expect(screen.getByRole('alert').textContent).toContain('too long');
		expect(onFault).not.toHaveBeenCalled();
	});

	it('reports a failure even when a newer search hides it', async () => {
		const { search, calls } = heldSearch();
		const { box, onFault } = renderDialog(search);
		await type(box, 'backup');
		await type(box, 'backups');
		const lost = new Error('lost');
		calls[0]?.fail(lost);
		await settle();
		expect(onFault).toHaveBeenCalledWith(lost);
		calls[1]?.answer({ results: [byName], capped: false });
		await settle();
		expect(screen.queryByRole('alert')).toBeNull();
		expect(screen.getAllByRole('option')).toHaveLength(1);
	});

	it('shows any other failure as something that went wrong, and reports it', async () => {
		const { search, calls } = heldSearch();
		const { box, onFault } = renderDialog(search);
		await type(box, 'backup');
		const lost = new Error('lost');
		calls[0]?.fail(lost);
		await settle();
		expect(screen.getByRole('alert').textContent).toContain('Something went wrong');
		expect(onFault).toHaveBeenCalledWith(lost);
	});
});
