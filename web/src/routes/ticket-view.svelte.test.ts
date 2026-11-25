// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { createFakeApi } from '../lib/fake-api';
import PageWithApi from './PageWithApi.test.svelte';
import { viewSettingsKey } from '../lib/board/view-settings';
import { renderBoard } from './render-board';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	location.hash = '';
	vi.restoreAllMocks();
});

async function openTicket(name: string) {
	renderBoard();
	await fireEvent.click(await screen.findByRole('button', { name }));
	await screen.findByRole('link', { name: 'All tickets' });
}

function column(name: string) {
	return within(screen.getByRole('region', { name }));
}

function columnIds(name: string): (string | undefined)[] {
	return column(name)
		.queryAllByRole('article')
		.map((article) => article.getAttribute('aria-label')?.split(' ')[0]);
}

function trail() {
	return within(screen.getByRole('navigation', { name: 'Where you are' }));
}

async function reload() {
	cleanup();
	renderBoard();
	await screen.findByRole('link', { name: 'All tickets' });
}

describe('a ticket view', () => {
	it("opens from a ticket's name and shows its sub-tickets on the board by stage", async () => {
		await openTicket('Login page');
		expect(location.hash).toBe('#TL-1');
		expect(screen.getByRole('heading', { level: 1, name: 'Login page' })).toBeTruthy();
		expect(columnIds('Backlog')).toEqual(['TL-119']);
		expect(columnIds('To do')).toEqual(['TL-7']);
		expect(columnIds('In progress')).toEqual(['TL-4']);
		expect(columnIds('Done')).toEqual(['TL-2', 'TL-3']);
	});

	it('shows the next level down on each card, and opens it from there', async () => {
		await openTicket('Login page');
		const develop = within(screen.getByRole('article', { name: /^TL-4 / }));
		expect(develop.getByRole('progressbar', { name: '1 done, 1 to do' })).toBeTruthy();
		await fireEvent.click(develop.getByRole('button', { name: 'Develop with tests' }));
		expect(location.hash).toBe('#TL-4');
		await screen.findByRole('heading', { level: 1, name: 'Develop with tests' });
		expect(trail().getByRole('link', { name: /TL-1$/ })).toBeTruthy();
		expect(columnIds('Done')).toEqual(['TL-5']);
	});

	it('shows the ticket in a details panel beside its board of sub-tickets', async () => {
		await openTicket('Login page');
		const details = within(screen.getByRole('region', { name: 'Ticket details' }));
		expect(details.getByRole('heading', { level: 1, name: 'Login page' })).toBeTruthy();
		expect(details.getByText(/^Users sign in with their email/)).toBeTruthy();
		// The board's columns are not in the panel, but beside it.
		expect(details.queryByRole('region', { name: 'Backlog' })).toBeNull();
		expect(screen.getByRole('region', { name: 'Backlog' })).toBeTruthy();
	});

	it("puts focus on the ticket's heading when it opens from the trail", async () => {
		renderBoard();
		await screen.findByRole('article', { name: /^TL-1 / });
		location.hash = 'TL-4';
		window.dispatchEvent(new HashChangeEvent('hashchange'));
		await screen.findByRole('heading', { level: 1, name: 'Develop with tests' });
		// jsdom follows a link only on the element's own click.
		trail().getByRole('link', { name: /TL-1$/ }).click();
		const heading = await screen.findByRole('heading', { level: 1, name: 'Login page' });
		expect(document.activeElement).toBe(heading);
	});

	describe('the width of the details panel', () => {
		function handle() {
			return screen.getByRole('separator', { name: 'Resize the details panel' });
		}

		afterEach(() => {
			window.innerWidth = 1024;
		});

		it('starts at 400px, and moves 16px a key, to the limits with Home and End', async () => {
			await openTicket('Login page');
			expect(handle().getAttribute('aria-valuenow')).toBe('400');
			expect(handle().getAttribute('aria-valuemin')).toBe('280');
			// Half of jsdom's 1024px window.
			expect(handle().getAttribute('aria-valuemax')).toBe('512');
			await fireEvent.keyDown(handle(), { key: 'ArrowRight' });
			expect(handle().getAttribute('aria-valuenow')).toBe('416');
			await fireEvent.keyDown(handle(), { key: 'End' });
			expect(handle().getAttribute('aria-valuenow')).toBe('512');
			await fireEvent.keyDown(handle(), { key: 'ArrowRight' });
			expect(handle().getAttribute('aria-valuenow')).toBe('512');
			await fireEvent.keyDown(handle(), { key: 'Home' });
			expect(handle().getAttribute('aria-valuenow')).toBe('280');
			await fireEvent.keyDown(handle(), { key: 'ArrowLeft' });
			expect(handle().getAttribute('aria-valuenow')).toBe('280');
		});

		// A press on the handle with pointer `pointerId` at `clientX`. jsdom has
		// no pointer capture, so the test stands in for the browser and sends the
		// captured pointer's events to the handle, as a browser would.
		async function press(clientX: number, pointerId = 1): Promise<void> {
			handle().setPointerCapture = vi.fn();
			await fireEvent.pointerDown(handle(), { clientX, pointerId, button: 0, isPrimary: true });
		}

		it('follows a drag of the handle, within the limits, and keeps the width', async () => {
			await openTicket('Login page');
			await press(400);
			await fireEvent.pointerMove(handle(), { clientX: 470, pointerId: 1 });
			expect(handle().getAttribute('aria-valuenow')).toBe('470');
			await fireEvent.pointerMove(handle(), { clientX: 2000, pointerId: 1 });
			expect(handle().getAttribute('aria-valuenow')).toBe('512');
			await fireEvent.pointerUp(handle(), { clientX: 2000, pointerId: 1 });
			await fireEvent.pointerMove(handle(), { clientX: 300, pointerId: 1 });
			expect(handle().getAttribute('aria-valuenow')).toBe('512');
			cleanup();
			location.hash = '';
			await openTicket('Search index');
			expect(handle().getAttribute('aria-valuenow')).toBe('512');
		});

		it('ignores another pointer while one drags', async () => {
			await openTicket('Login page');
			await press(400);
			await fireEvent.pointerMove(handle(), { clientX: 470, pointerId: 2 });
			expect(handle().getAttribute('aria-valuenow')).toBe('400');
		});

		it.each(['pointerCancel', 'lostPointerCapture'] as const)(
			'ends the drag when the browser sends %s',
			async (ending) => {
				await openTicket('Login page');
				await press(400);
				await fireEvent[ending](handle(), { pointerId: 1 });
				await fireEvent.pointerMove(handle(), { clientX: 470, pointerId: 1 });
				expect(handle().getAttribute('aria-valuenow')).toBe('400');
			}
		);

		it('keeps the width after a reload and on another ticket', async () => {
			await openTicket('Login page');
			await fireEvent.keyDown(handle(), { key: 'ArrowRight' });
			cleanup();
			// A reload at the top level, then another ticket.
			location.hash = '';
			await openTicket('Search index');
			expect(handle().getAttribute('aria-valuenow')).toBe('416');
		});

		it('starts at 400px when the saved width is not one the page writes', async () => {
			localStorage.setItem(viewSettingsKey, '{"panelWidth":"wide"}');
			await openTicket('Login page');
			expect(handle().getAttribute('aria-valuenow')).toBe('400');
		});

		it('has no handle below 700px, where the panel sits above the board', async () => {
			window.innerWidth = 699;
			await openTicket('Login page');
			expect(screen.queryByRole('separator', { name: 'Resize the details panel' })).toBeNull();
		});

		it('has the handle from 700px', async () => {
			window.innerWidth = 700;
			await openTicket('Login page');
			expect(handle()).toBeTruthy();
		});
	});

	describe('the meta line under the name', () => {
		// The line under the name is the name's description, so a screen reader
		// reads it with the name.
		async function expectMeta(name: string, description: string): Promise<void> {
			await openTicket(name);
			expect(screen.getByRole('heading', { level: 1, name, description })).toBeTruthy();
		}

		it('gives the dates and how many sub-tickets', async () => {
			await expectMeta('Login page', '27/10/2026 to 11/11/2026 · 5 sub-tickets');
		});

		it('marks an overdue ticket, and counts one sub-ticket as one', async () => {
			await expectMeta('Export to CSV', '30/10/2026 to 02/11/2026 Overdue · 1 sub-ticket');
		});

		it('gives only the dates when the ticket has no sub-tickets', async () => {
			await openTicket('Disk space alert');
			await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-17' }));
			const editor = within(screen.getByRole('form', { name: 'Edit TL-17' }));
			await fireEvent.input(editor.getByLabelText('Start'), { target: { value: '2026-11-04' } });
			await fireEvent.input(editor.getByLabelText('Due'), { target: { value: '2026-11-06' } });
			await fireEvent.click(editor.getByRole('button', { name: 'Save' }));
			expect(
				await screen.findByRole('heading', {
					level: 1,
					name: 'Disk space alert',
					description: '04/11/2026 to 06/11/2026'
				})
			).toBeTruthy();
		});

		it('says nothing of dates when the ticket has none', async () => {
			await expectMeta('Email reminders', '2 sub-tickets');
		});

		it('is left out when there is nothing to say', async () => {
			await expectMeta('Disk space alert', '');
			expect(screen.queryByText('Not scheduled')).toBeNull();
		});
	});

	it('shows the board alone at the top, with no details panel', async () => {
		renderBoard();
		await screen.findByRole('article', { name: /^TL-1 / });
		expect(screen.queryByRole('region', { name: 'Ticket details' })).toBeNull();
	});

	it('names the browser tab after the open ticket, and the board at the top', async () => {
		renderBoard();
		await screen.findByRole('article', { name: /^TL-1 / });
		expect(document.title).toBe('Ticket Board');
		await fireEvent.click(screen.getByRole('button', { name: 'Login page' }));
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		expect(document.title).toBe('Login page · Ticket Board');
		trail().getByRole('link', { name: 'All tickets' }).click();
		await screen.findByRole('article', { name: /^TL-8 / });
		expect(document.title).toBe('Ticket Board');
	});

	it('goes back up the trail, and reopens from the address', async () => {
		renderBoard();
		await screen.findByRole('article', { name: /^TL-1 / });
		location.hash = 'TL-4';
		window.dispatchEvent(new HashChangeEvent('hashchange'));
		await screen.findByRole('link', { name: 'All tickets' });
		// jsdom follows a link only on the element's own click, not a dispatched
		// one, and changes the address a moment later.
		trail().getByRole('link', { name: /TL-1$/ }).click();
		expect(await screen.findByRole('heading', { level: 1, name: 'Login page' })).toBeTruthy();
		expect(location.hash).toBe('#TL-1');
		trail().getByRole('link', { name: 'All tickets' }).click();
		expect(await screen.findByRole('article', { name: /^TL-8 / })).toBeTruthy();
		expect(trail().queryAllByRole('link')).toHaveLength(0);
	});

	it('adds a sub-ticket here from the new line, numbered, kept after a reload', async () => {
		await openTicket('Disk space alert');
		await fireEvent.click(screen.getByRole('button', { name: '+ New ticket' }));
		const line = screen.getByLabelText('New ticket');
		await fireEvent.input(line, { target: { value: 'Write the rule' } });
		await fireEvent.keyDown(line, { key: 'Enter' });
		expect(await screen.findByRole('article', { name: 'TL-120 Write the rule' })).toBeTruthy();
		await reload();
		expect(columnIds('Backlog')).toEqual(['TL-120']);
	});

	it('adds a sub-ticket with the next ID', async () => {
		await openTicket('Disk space alert');
		await fireEvent.click(screen.getByRole('button', { name: '+ New ticket' }));
		const line = screen.getByLabelText('New ticket');
		await fireEvent.input(line, { target: { value: 'Alert copy' } });
		await fireEvent.keyDown(line, { key: 'Enter' });
		expect(await screen.findByRole('article', { name: 'TL-120 Alert copy' })).toBeTruthy();
	});

	it('moves a sub-ticket across stages with Alt and the arrow keys on its grip', async () => {
		await openTicket('Login page');
		await fireEvent.keyDown(screen.getByRole('button', { name: 'Move TL-7' }), {
			key: 'ArrowRight',
			altKey: true
		});
		await vi.waitFor(() => expect(columnIds('In progress')).toEqual(['TL-4', 'TL-7']));
		await reload();
		expect(columnIds('To do')).toEqual([]);
	});

	it('closes the editor when another ticket opens, so it never saves onto that one', async () => {
		await openTicket('Login page');
		await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-1' }));
		await fireEvent.click(screen.getByRole('button', { name: 'Develop with tests' }));
		expect(
			await screen.findByRole('heading', { level: 1, name: 'Develop with tests' })
		).toBeTruthy();
		expect(screen.queryByRole('form', { name: /^Edit / })).toBeNull();
	});

	it('keeps the name as a heading while the pencil is replaced by the fields', async () => {
		await openTicket('Login page');
		await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-1' }));
		expect(screen.getByRole('heading', { level: 1, name: 'Login page' })).toBeTruthy();
		expect(screen.queryByRole('button', { name: 'Edit TL-1' })).toBeNull();
		expect(screen.getByRole('form', { name: 'Edit TL-1' })).toBeTruthy();
	});

	it('keeps saying "Add a description" in the empty box once it is open', async () => {
		await openTicket('Disk space alert');
		await fireEvent.click(screen.getByRole('button', { name: 'Add a description' }));
		expect(screen.getByLabelText('Description').getAttribute('placeholder')).toBe(
			'Add a description'
		);
	});

	it('renames the open ticket from its pencil', async () => {
		await openTicket('Disk space alert');
		await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-17' }));
		const editor = within(screen.getByRole('form', { name: 'Edit TL-17' }));
		await fireEvent.input(editor.getByLabelText('Name'), { target: { value: 'Disk alerts' } });
		await fireEvent.click(editor.getByRole('button', { name: 'Save' }));
		expect(await screen.findByRole('heading', { level: 1, name: 'Disk alerts' })).toBeTruthy();
		expect(document.title).toBe('Disk alerts · Ticket Board');
	});

	describe('the description', () => {
		function details() {
			return within(screen.getByRole('region', { name: 'Ticket details' }));
		}

		// jsdom has no layout: the description's box reports `full` pixels of
		// text in a box `shown` pixels high, and the observer reports at once.
		function layOut(full: number, shown: number): void {
			vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockReturnValue(full);
			vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(shown);
			vi.stubGlobal(
				'ResizeObserver',
				class {
					readonly report: () => void;
					constructor(report: () => void) {
						this.report = report;
					}
					observe(): void {
						this.report();
					}
					disconnect(): void {}
				}
			);
		}

		afterEach(() => {
			vi.unstubAllGlobals();
			window.innerWidth = 1024;
		});

		it('shows the Markdown in full beside the board, with no fold', async () => {
			layOut(400, 60);
			await openTicket('Login page');
			expect(details().getByText('Users sign in with their email and password.')).toBeTruthy();
			expect(details().getByText('Needs the session store and a reset email.')).toBeTruthy();
			expect(details().queryByRole('button', { name: 'Show all' })).toBeNull();
			expect(details().getByRole('button', { name: 'Edit the description' })).toBeTruthy();
		});

		it('folds a tall description on a phone, and unfolds it', async () => {
			window.innerWidth = 699;
			layOut(400, 60);
			await openTicket('Login page');
			await fireEvent.click(details().getByRole('button', { name: 'Show all' }));
			await fireEvent.click(details().getByRole('button', { name: 'Show less' }));
			expect(details().getByRole('button', { name: 'Show all' })).toBeTruthy();
		});

		it.each([
			[61, false],
			[62, true]
		])('on a phone, folds text %ipx tall in a 60px fold: %s', async (full, folds) => {
			window.innerWidth = 699;
			layOut(full, 60);
			await openTicket('Login page');
			expect(details().queryByRole('button', { name: 'Show all' }) !== null).toBe(folds);
		});

		it('unfolds when a link in the folded text takes focus', async () => {
			window.innerWidth = 699;
			layOut(400, 60);
			await openTicket('Login page');
			await saveDescription('One.\n\nTwo.\n\nThree.\n\nSee [the notes](https://example.com).');
			const link = await details().findByRole('link', { name: 'the notes' });
			expect(details().getByRole('button', { name: 'Show all' })).toBeTruthy();
			link.focus();
			expect(await details().findByRole('button', { name: 'Show less' })).toBeTruthy();
		});

		// Saves `text` as the open ticket's description through its Edit button.
		async function saveDescription(text: string): Promise<void> {
			await fireEvent.click(details().getByRole('button', { name: 'Edit the description' }));
			const box = screen.getByLabelText('Description');
			await fireEvent.input(box, { target: { value: text } });
			await fireEvent.blur(box);
			await details().findByRole('button', { name: 'Edit the description' });
		}

		it('opens the editor on a click on the text, with the hint below it', async () => {
			await openTicket('Login page');
			expect(
				details().getByText('Click the text to edit · Cmd+Enter saves · Esc cancels')
			).toBeTruthy();
			await fireEvent.click(details().getByText('Needs the session store and a reset email.'));
			expect(document.activeElement).toBe(screen.getByLabelText('Description'));
			expect(details().queryByText(/Click the text to edit/)).toBeNull();
		});

		it('does not open the editor on a click on a link in the text', async () => {
			await openTicket('Login page');
			await saveDescription('See [the notes](https://example.com).');
			await fireEvent.click(details().getByRole('link', { name: 'the notes' }));
			expect(screen.queryByLabelText('Description')).toBeNull();
		});

		it('keeps a selection of the text instead of opening the editor', async () => {
			await openTicket('Login page');
			const text = details().getByText('Needs the session store and a reset email.');
			getSelection()?.selectAllChildren(text);
			try {
				await fireEvent.click(text);
				expect(screen.queryByLabelText('Description')).toBeNull();
				expect(getSelection()?.isCollapsed).toBe(false);
			} finally {
				getSelection()?.removeAllRanges();
			}
		});

		it('does not fold at 700px wide', async () => {
			window.innerWidth = 700;
			layOut(400, 60);
			await openTicket('Login page');
			expect(details().queryByRole('button', { name: 'Show all' })).toBeNull();
		});

		it('leaves a description that fits unfolded on a phone', async () => {
			window.innerWidth = 699;
			layOut(60, 60);
			await openTicket('Login page');
			expect(details().queryByRole('button', { name: 'Show all' })).toBeNull();
		});
	});

	it('shows the description as Markdown, edits it from its button, and saves on leaving', async () => {
		await openTicket('Login page');
		const edit = screen.getByRole('button', {
			name: 'Edit the description',
			description: /^Users sign in with their email/
		});
		await fireEvent.click(edit);
		const box = screen.getByLabelText('Description');
		expect(document.activeElement).toBe(box);
		await fireEvent.input(box, { target: { value: 'Sign in by email.\nWith a reset link.' } });
		await fireEvent.blur(box);
		expect(await screen.findByRole('button', { description: /^Sign in by email\./ })).toBeTruthy();
		await reload();
		expect(screen.getByText(/^Sign in by email\./)).toBeTruthy();
	});

	it('puts focus back on the Edit button when the description editor closes', async () => {
		await openTicket('Login page');
		await fireEvent.click(screen.getByRole('button', { name: 'Edit the description' }));
		await fireEvent.keyDown(screen.getByLabelText('Description'), { key: 'Escape' });
		await vi.waitFor(() =>
			expect(document.activeElement).toBe(
				screen.getByRole('button', { name: 'Edit the description' })
			)
		);
	});

	it('leaves focus alone when the description editor closes because a press went elsewhere', async () => {
		await openTicket('Login page');
		await fireEvent.click(screen.getByRole('button', { name: 'Edit the description' }));
		// A press on something that takes no focus leaves focus on the page.
		screen.getByLabelText('Description').blur();
		await vi.waitFor(() => expect(screen.queryByLabelText('Description')).toBeNull());
		expect(document.activeElement).toBe(document.body);
	});

	it('forgets a Cmd and Enter whose save was refused, so a later press elsewhere keeps its focus', async () => {
		await openTicket('Login page');
		await fireEvent.click(screen.getByRole('button', { name: 'Edit the description' }));
		const box = screen.getByLabelText('Description');
		await fireEvent.input(box, { target: { value: 'Refused once' } });
		const refuse = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
			throw new Error('storage full');
		});
		vi.spyOn(console, 'error').mockImplementation(() => {});
		box.focus();
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		await screen.findByRole('alert');
		refuse.mockRestore();
		// Now a press on something that takes no focus saves it.
		screen.getByLabelText('Description').blur();
		await vi.waitFor(() => expect(screen.queryByLabelText('Description')).toBeNull());
		expect(document.activeElement).toBe(document.body);
	});

	it('offers to add one when there is none, and Escape puts the saved text back', async () => {
		await openTicket('Disk space alert');
		await fireEvent.click(screen.getByRole('button', { name: 'Add a description' }));
		const box = screen.getByLabelText('Description');
		await fireEvent.input(box, { target: { value: 'Thrown away' } });
		await fireEvent.keyDown(box, { key: 'Escape' });
		expect(screen.getByRole('button', { name: 'Add a description' })).toBeTruthy();
		await reload();
		expect(screen.getByRole('button', { name: 'Add a description' })).toBeTruthy();
	});

	it('saves with Cmd or Ctrl and Enter, keeping plain Enter as a new line', async () => {
		await openTicket('Disk space alert');
		await fireEvent.click(screen.getByRole('button', { name: 'Add a description' }));
		const box = screen.getByLabelText('Description');
		await fireEvent.input(box, { target: { value: 'One line' } });
		const enter = await fireEvent.keyDown(box, { key: 'Enter' });
		expect(enter).toBe(true);
		expect(screen.getByLabelText('Description')).toBeTruthy();
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		expect(
			await screen.findByRole('button', { name: 'Edit the description', description: 'One line' })
		).toBeTruthy();
	});

	it('clears the description when it is emptied', async () => {
		await openTicket('Login page');
		await fireEvent.click(
			screen.getByRole('button', { name: 'Edit the description', description: /^Users sign in/ })
		);
		const box = screen.getByLabelText('Description');
		await fireEvent.input(box, { target: { value: '   ' } });
		await fireEvent.blur(box);
		expect(await screen.findByRole('button', { name: 'Add a description' })).toBeTruthy();
	});

	it('keeps cards free of descriptions', async () => {
		renderBoard();
		const card = await screen.findByRole('article', { name: /^TL-1 / });
		expect(card.textContent).not.toContain('Users sign in');
	});

	it('keeps the box open, focused and with what was typed when the save is refused', async () => {
		await openTicket('Disk space alert');
		await fireEvent.click(screen.getByRole('button', { name: 'Add a description' }));
		const box = screen.getByLabelText('Description');
		vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
			throw new Error('storage full');
		});
		vi.spyOn(console, 'error').mockImplementation(() => {});
		await fireEvent.input(box, { target: { value: 'Kept after a refusal' } });
		// Really moves focus away, as leaving the box does.
		box.blur();
		expect((await screen.findByRole('alert')).textContent).toContain('Something went wrong');
		const still = screen.getByLabelText('Description');
		expect(still).toBeInstanceOf(HTMLTextAreaElement);
		if (still instanceof HTMLTextAreaElement) expect(still.value).toBe('Kept after a refusal');
		expect(document.activeElement).toBe(still);
	});

	it('sends nothing when the description is left unchanged', async () => {
		await openTicket('Login page');
		await fireEvent.click(
			screen.getByRole('button', { name: 'Edit the description', description: /^Users sign in/ })
		);
		const saves = vi.spyOn(Storage.prototype, 'setItem');
		await fireEvent.blur(screen.getByLabelText('Description'));
		expect(
			screen.getByRole('button', { name: 'Edit the description', description: /^Users sign in/ })
		).toBeTruthy();
		expect(saves).not.toHaveBeenCalled();
	});

	// Opens the comments sidebar if it is closed, and gives what is in it.
	async function openComments() {
		const toggle = screen.getByRole('button', { name: /^Comments/ });
		if (toggle.getAttribute('aria-expanded') !== 'true') await fireEvent.click(toggle);
		return within(await screen.findByRole('region', { name: /^Comments/ }));
	}

	function commentsPanel() {
		return within(screen.getByRole('region', { name: /^Comments/ }));
	}

	// It gives each comment as read, oldest first: its text, after the ticket
	// it was written on when that ticket is below this one.
	function commentLines(): string[] {
		return commentsPanel()
			.getAllByRole('listitem')
			.map((item) => {
				// The comment's text is what its delete button is described by.
				const remove = within(item).getByRole('button', { name: /^Delete / });
				const described = remove.getAttribute('aria-describedby') ?? '';
				const text = document.getElementById(described)?.textContent?.trim() ?? '';
				// Its own words are "on"; the name and ID sit in elements of their own.
				const on = within(item).queryByText('on');
				return on === null ? text : `${on.textContent?.replace(/\s+/g, ' ').trim()}: ${text}`;
			});
	}

	it('opens the comments in a sidebar from the header, and closes it with its × or Escape', async () => {
		await openTicket('Login page');
		expect(screen.getByRole('button', { name: 'Comments 4' })).toBeTruthy();
		expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
		const panel = await openComments();
		await fireEvent.click(panel.getByRole('button', { name: 'Close the comments' }));
		expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
		await openComments();
		await fireEvent.keyDown(window, { key: 'Escape' });
		expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
	});

	it("shows a ticket's comments with those of every ticket below it, oldest first, tagged", async () => {
		await openTicket('Login page');
		await openComments();
		expect(commentLines()).toEqual([
			'on Write the design note TL-2: Design note written and approved.',
			'Kick-off done. Session store agreed with the platform team.',
			'on Develop with tests TL-4: Handler done; waiting on test data for the unit tests.',
			'on Unit tests TL-6: Test data arrived.Two cases still failing on rounding.'
		]);
	});

	it("shows only a sub-ticket's own comments and those below it, and opens a tagged one", async () => {
		await openTicket('Login page');
		const panel = await openComments();
		await fireEvent.click(panel.getByRole('button', { name: 'Develop with tests' }));
		await screen.findByRole('heading', { level: 1, name: 'Develop with tests' });
		// The sidebar stays open on the ticket it opened.
		expect(screen.getByRole('region', { name: /^Comments/ })).toBeTruthy();
		expect(commentLines()).toEqual([
			'Handler done; waiting on test data for the unit tests.',
			'on Unit tests TL-6: Test data arrived.Two cases still failing on rounding.'
		]);
	});

	describe("the open ticket's progress", () => {
		afterEach(() => {
			window.innerWidth = 1024;
		});

		it('shows in the header, counting every ticket below it by stage and how many are done', async () => {
			await openTicket('Login page');
			const header = within(screen.getByRole('banner'));
			const group = header.getByRole('group', { name: 'Progress of Login page' });
			const bar = within(group).getByRole('progressbar', {
				name: '3 done, 1 in progress, 2 to do, 1 in backlog'
			});
			// It comes before the Comments button.
			const toggle = header.getByRole('button', { name: /^Comments/ });
			expect(bar.compareDocumentPosition(toggle) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
			expect(bar.getAttribute('title')).toBe('3 done, 1 in progress, 2 to do, 1 in backlog');
			expect(header.getByText('3/7 done')).toBeTruthy();
		});

		it('shows for a ticket with a single sub-ticket', async () => {
			await openTicket('Export to CSV');
			expect(within(screen.getByRole('banner')).getByText('0/1 done')).toBeTruthy();
		});

		it('is left out on a ticket with no sub-tickets, and at the top level', async () => {
			await openTicket('Disk space alert');
			expect(within(screen.getByRole('banner')).queryByRole('progressbar')).toBeNull();
			cleanup();
			location.hash = '';
			renderBoard();
			await screen.findByRole('button', { name: 'Login page' });
			expect(within(screen.getByRole('banner')).queryByRole('progressbar')).toBeNull();
		});

		it('draws no empty bar while a first sub-ticket waits for the re-read to count it', async () => {
			await openTicket('Disk space alert');
			await fireEvent.click(screen.getByRole('button', { name: '+ New ticket' }));
			const line = screen.getByLabelText('New ticket');
			await fireEvent.input(line, { target: { value: 'Write the rule' } });
			await fireEvent.keyDown(line, { key: 'Enter' });
			await screen.findByRole('article', { name: 'TL-120 Write the rule' });
			expect(within(screen.getByRole('banner')).queryByRole('progressbar')).toBeNull();
			expect(screen.queryByText('0/0 done')).toBeNull();
		});

		it('sits under the name on a phone', async () => {
			window.innerWidth = 699;
			await openTicket('Login page');
			expect(within(screen.getByRole('banner')).queryByRole('progressbar')).toBeNull();
			const details = within(screen.getByRole('region', { name: 'Ticket details' }));
			const bar = details.getByRole('progressbar', {
				name: '3 done, 1 in progress, 2 to do, 1 in backlog'
			});
			// Under the name, before the line about the ticket, which counts
			// only the sub-tickets directly under it.
			const name = details.getByRole('heading', { level: 1 });
			const meta = details.getByText('5 sub-tickets');
			expect(name.compareDocumentPosition(bar) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
			expect(bar.compareDocumentPosition(meta) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
		});
	});

	describe('on a phone', () => {
		afterEach(() => {
			window.innerWidth = 1024;
		});

		it('puts the Comments button beside the name, as an icon with the count', async () => {
			window.innerWidth = 699;
			await openTicket('Login page');
			const details = within(screen.getByRole('region', { name: 'Ticket details' }));
			const toggle = details.getByRole('button', { name: 'Comments, 4' });
			const header = within(screen.getByRole('banner'));
			expect(header.queryByRole('button', { name: /^Comments/ })).toBeNull();
			await fireEvent.click(toggle);
			expect(await screen.findByRole('region', { name: /^Comments/ })).toBeTruthy();
		});

		it('keeps it while the name and dates are edited', async () => {
			window.innerWidth = 699;
			await openTicket('Login page');
			await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-1' }));
			expect(screen.getByRole('form', { name: 'Edit TL-1' })).toBeTruthy();
			expect(screen.getByRole('button', { name: 'Comments, 4' })).toBeTruthy();
		});

		it('keeps focus on it when moving there closes the name editor', async () => {
			window.innerWidth = 699;
			await openTicket('Login page');
			await fireEvent.click(screen.getByRole('button', { name: 'Edit TL-1' }));
			// The editor saves on leaving only while the window has focus.
			vi.spyOn(document, 'hasFocus').mockReturnValue(true);
			screen.getByRole('button', { name: 'Comments, 4' }).focus();
			await vi.waitFor(() => expect(screen.queryByRole('form', { name: 'Edit TL-1' })).toBeNull());
			expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Comments, 4' }));
		});

		it('keeps it in the header from 700px', async () => {
			window.innerWidth = 700;
			await openTicket('Login page');
			expect(
				within(screen.getByRole('banner')).getByRole('button', { name: 'Comments 4' })
			).toBeTruthy();
		});
	});

	it('draws a comment as Markdown', async () => {
		await openTicket('Disk space alert');
		const panel = await openComments();
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'Needs **more** disk.' } });
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		expect((await panel.findByRole('strong')).textContent).toBe('more');
	});

	it('comes after the header in the page, and leaves the Comments button free', async () => {
		await openTicket('Login page');
		await openComments();
		const headings = screen.getAllByRole('heading').map((heading) => heading.textContent?.trim());
		expect(headings.indexOf('Login page')).toBeLessThan(
			headings.findIndex((text) => text?.startsWith('Comments'))
		);
		// The header with the button comes before the sidebar, which does not hold it.
		const toggle = screen.getByRole('button', { name: /^Comments/ });
		expect(screen.getByRole('complementary').contains(toggle)).toBe(false);
	});

	describe('a press outside the sidebar', () => {
		it('closes it, gives focus to the Comments button, and does nothing else', async () => {
			await openTicket('Login page');
			await openComments();
			const card = within(screen.getByRole('article', { name: /^TL-4 / }));
			const name = card.getByRole('button', { name: 'Develop with tests' });
			const pressed = await fireEvent.pointerDown(name, { button: 0, isPrimary: true });
			await fireEvent.click(name, { detail: 1 });
			expect(pressed).toBe(false);
			expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
			expect(location.hash).toBe('#TL-1');
			expect(document.activeElement).toBe(screen.getByRole('button', { name: /^Comments/ }));
		});

		it('is not a press inside it, nor on the Comments button', async () => {
			await openTicket('Login page');
			const panel = await openComments();
			await fireEvent.pointerDown(panel.getByLabelText('Write a comment'), {
				button: 0,
				isPrimary: true
			});
			expect(screen.getByRole('region', { name: /^Comments/ })).toBeTruthy();
			const toggle = screen.getByRole('button', { name: /^Comments/ });
			await fireEvent.pointerDown(toggle, { button: 0, isPrimary: true });
			await fireEvent.click(toggle);
			// The button's own click closes it, once.
			expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
		});

		it('leaves focus, and an editor that has it, where they are', async () => {
			await openTicket('Login page');
			await openComments();
			await fireEvent.click(screen.getByRole('button', { name: 'Edit the description' }));
			const box = screen.getByLabelText('Description');
			// Real focus moves; a pointer press stopped by the page does not move it.
			box.focus();
			await fireEvent.pointerDown(screen.getByRole('heading', { level: 1 }), {
				button: 0,
				isPrimary: true
			});
			expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
			expect(document.activeElement).toBe(screen.getByLabelText('Description'));
		});

		it('drops only the click of that press, never a click from the keyboard', async () => {
			await openTicket('Login page');
			await openComments();
			const heading = screen.getByRole('heading', { level: 1 });
			// A press and a release with no click, as at the end of a drag.
			await fireEvent.pointerDown(heading, { button: 0, isPrimary: true });
			await fireEvent.pointerUp(heading, { button: 0, isPrimary: true });
			const card = within(screen.getByRole('article', { name: /^TL-4 / }));
			// A click from the keyboard has no pointer behind it: `detail` is 0.
			await fireEvent.click(card.getByRole('button', { name: 'Develop with tests' }), {
				detail: 0
			});
			expect(location.hash).toBe('#TL-4');
		});

		it('keeps an unsent comment for when the sidebar opens again', async () => {
			await openTicket('Login page');
			const panel = await openComments();
			await fireEvent.input(panel.getByLabelText('Write a comment'), {
				target: { value: 'Half written' }
			});
			await fireEvent.pointerDown(screen.getByRole('heading', { level: 1 }), {
				button: 0,
				isPrimary: true
			});
			expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
			const again = await openComments();
			expect(again.getByLabelText('Write a comment')).toHaveProperty('value', 'Half written');
		});
	});

	it('adds a comment with Cmd or Ctrl and Enter, not plain Enter, kept after a reload', async () => {
		await openTicket('Disk space alert');
		const panel = await openComments();
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'First thoughts' } });
		await fireEvent.keyDown(box, { key: 'Enter' });
		expect(panel.queryAllByRole('listitem')).toHaveLength(0);
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		await vi.waitFor(() => expect(commentLines()).toEqual(['First thoughts']));
		await fireEvent.input(box, { target: { value: 'Second thoughts' } });
		await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		await vi.waitFor(() => expect(commentLines()).toEqual(['First thoughts', 'Second thoughts']));
		await vi.waitFor(() =>
			expect(panel.getByLabelText('Write a comment')).toHaveProperty('value', '')
		);
		await reload();
		await openComments();
		expect(commentLines()).toEqual(['First thoughts', 'Second thoughts']);
	});

	interface Scroll {
		element: HTMLElement;
		comments: number;
		top: number;
	}

	// jsdom lays nothing out, so this gives every element a full height of
	// 900, and records each scroll with how many comments it showed then.
	function watchScroll(): Scroll[] {
		const scrolls: Scroll[] = [];
		vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockReturnValue(900);
		vi.spyOn(HTMLElement.prototype, 'scrollTop', 'set').mockImplementation(function (
			this: HTMLElement,
			top: number
		) {
			scrolls.push({
				element: this,
				comments: within(this).queryAllByRole('listitem').length,
				top
			});
		});
		return scrolls;
	}

	// It gives each scroll of the comments list: how many comments it showed,
	// and where it scrolled to.
	function listScrolls(scrolls: Scroll[]): { comments: number; top: number }[] {
		const list = commentsPanel().queryByRole('list');
		return scrolls
			.filter((scroll) => scroll.element === list)
			.map(({ comments, top }) => ({ comments, top }));
	}

	// It shows the list as 900 long, 300 high and scrolled to `top`, so its
	// newest comment is in view only when `top` is 600.
	function scrolledTo(top: number): void {
		vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockReturnValue(900);
		vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(300);
		vi.spyOn(HTMLElement.prototype, 'scrollTop', 'get').mockReturnValue(top);
	}

	it('opens the comments scrolled to the newest, next to the box', async () => {
		await openTicket('Login page');
		const scrolls = watchScroll();
		await openComments();
		expect(listScrolls(scrolls)).toContainEqual({ comments: 4, top: 900 });
	});

	it('scrolls to the newest comment again after adding one', async () => {
		await openTicket('Login page');
		const panel = await openComments();
		const scrolls = watchScroll();
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'Latest' } });
		await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		await vi.waitFor(() => expect(listScrolls(scrolls)).toContainEqual({ comments: 5, top: 900 }));
		expect(commentLines().at(-1)).toBe('Latest');
	});

	it('scrolls to the first comment added on a ticket that had none', async () => {
		await openTicket('Disk space alert');
		const panel = await openComments();
		const scrolls = watchScroll();
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'First' } });
		await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		await vi.waitFor(() => expect(listScrolls(scrolls)).toContainEqual({ comments: 1, top: 900 }));
	});

	it('makes the box as tall as its text and its border', async () => {
		await openTicket('Login page');
		const panel = await openComments();
		// At its one-line height the box is 18 inside and 20 with its border,
		// and the text in it is 54 high.
		vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockReturnValue(54);
		vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(18);
		vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(20);
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'One\nTwo\nThree' } });
		expect(box.style.height).toBe('56px');
	});

	it('keeps the newest comment in view while the box grows', async () => {
		await openTicket('Login page');
		const panel = await openComments();
		const scrolls = watchScroll();
		scrolledTo(600);
		await fireEvent.input(panel.getByLabelText('Write a comment'), {
			target: { value: 'One\nTwo\nThree' }
		});
		await vi.waitFor(() => expect(listScrolls(scrolls)).toEqual([{ comments: 4, top: 900 }]));
	});

	it('counts a list less than a pixel from the end as at the newest comment', async () => {
		await openTicket('Login page');
		const panel = await openComments();
		const scrolls = watchScroll();
		scrolledTo(599.5);
		await fireEvent.input(panel.getByLabelText('Write a comment'), { target: { value: 'One' } });
		await vi.waitFor(() => expect(listScrolls(scrolls)).toEqual([{ comments: 4, top: 900 }]));
	});

	it('leaves a list scrolled up to older comments where it is while typing', async () => {
		await openTicket('Login page');
		const panel = await openComments();
		const scrolls = watchScroll();
		scrolledTo(599);
		await fireEvent.input(panel.getByLabelText('Write a comment'), { target: { value: 'One' } });
		await new Promise((resolve) => setTimeout(resolve));
		expect(listScrolls(scrolls)).toEqual([]);
	});

	it('keeps the text and does not scroll when a comment fails to save', async () => {
		vi.spyOn(console, 'error').mockImplementation(() => {});
		await openTicket('Login page');
		const panel = await openComments();
		vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
			throw new Error('storage full');
		});
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'Not saved' } });
		const scrolls = watchScroll();
		await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		await screen.findByRole('alert');
		expect(box).toHaveProperty('value', 'Not saved');
		expect(commentLines()).toHaveLength(4);
		expect(listScrolls(scrolls)).toEqual([]);
	});

	it('keeps what is typed while a comment is being added, as the next comment', async () => {
		const api = createFakeApi(localStorage, testToday, () => new Date('2026-11-03T09:00:00Z'));
		const addComment = api.addComment.bind(api);
		let release = () => {};
		vi.spyOn(api, 'addComment').mockImplementation(async (ticketId, text) => {
			await new Promise<void>((resolve) => (release = resolve));
			return addComment(ticketId, text);
		});
		location.hash = 'TL-17';
		render(PageWithApi, { api });
		await screen.findByRole('link', { name: 'All tickets' });
		const panel = await openComments();
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'Sent' } });
		await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		await fireEvent.input(box, { target: { value: 'Sent, then more' } });
		release();
		await vi.waitFor(() => expect(commentLines()).toEqual(['Sent']));
		expect(box).toHaveProperty('value', 'Sent, then more');
	});

	it('adds with an Add button that shows once there is text, for touch screens', async () => {
		await openTicket('Disk space alert');
		const panel = await openComments();
		expect(panel.queryByRole('button', { name: 'Add' })).toBeNull();
		await fireEvent.input(panel.getByLabelText('Write a comment'), {
			target: { value: 'From a phone' }
		});
		await fireEvent.click(panel.getByRole('button', { name: 'Add' }));
		await vi.waitFor(() => expect(commentLines()).toEqual(['From a phone']));
	});

	it('adds nothing and says nothing for a blank comment', async () => {
		await openTicket('Disk space alert');
		const panel = await openComments();
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: '  \n ' } });
		await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		expect(panel.queryAllByRole('listitem')).toHaveLength(0);
		expect(screen.queryByRole('alert')).toBeNull();
		expect(panel.queryByRole('button', { name: 'Add' })).toBeNull();
	});

	it('tells delete buttons apart by their comment, even in the same minute', async () => {
		await openTicket('Disk space alert');
		const panel = await openComments();
		const box = panel.getByLabelText('Write a comment');
		for (const text of ['One', 'Two']) {
			await fireEvent.input(box, { target: { value: text } });
			await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		}
		await vi.waitFor(() => expect(commentLines()).toHaveLength(2));
		expect(
			panel.getByRole('button', { name: /^Delete the comment/, description: 'Two' })
		).toBeTruthy();
		expect(
			panel.getByRole('button', { name: /^Delete the comment/, description: 'One' })
		).toBeTruthy();
	});

	it('deletes a comment with its trash icon', async () => {
		await openTicket('Login page');
		const panel = await openComments();
		const item = panel
			.getAllByRole('listitem')
			.find((each) => each.textContent?.includes('Kick-off done'));
		if (item === undefined) throw new Error('no kick-off comment');
		await fireEvent.click(within(item).getByRole('button', { name: /^Delete the comment/ }));
		await vi.waitFor(() => expect(commentLines()).toHaveLength(3));
		expect(commentLines().join()).not.toContain('Kick-off');
	});

	it('closes the sidebar on Escape only when nothing else uses it, keeping a half-written comment', async () => {
		await openTicket('Disk space alert');
		const panel = await openComments();
		const box = panel.getByLabelText('Write a comment');
		await fireEvent.input(box, { target: { value: 'Half written' } });
		await fireEvent.keyDown(box, { key: 'Escape' });
		expect(screen.getByRole('region', { name: /^Comments/ })).toBeTruthy();
		expect(screen.getByLabelText('Write a comment')).toHaveProperty('value', 'Half written');
		await fireEvent.click(screen.getByRole('button', { name: 'Add a description' }));
		await fireEvent.keyDown(screen.getByLabelText('Description'), { key: 'Escape' });
		expect(screen.getByRole('region', { name: /^Comments/ })).toBeTruthy();
	});

	it('puts focus back on the toggle when the sidebar is closed from inside it', async () => {
		await openTicket('Disk space alert');
		const panel = await openComments();
		const close = panel.getByRole('button', { name: 'Close the comments' });
		close.focus();
		await fireEvent.click(close);
		await vi.waitFor(() =>
			expect(document.activeElement).toBe(screen.getByRole('button', { name: /^Comments/ }))
		);
	});

	it('lists comments oldest first by when they were written, even at the same time or with the clock set back', async () => {
		// A clock that stands still for the first two comments, then goes back an hour.
		const times = ['2026-11-03T09:00:00Z', '2026-11-03T09:00:00Z', '2026-11-03T08:00:00Z'];
		let call = 0;
		const api = createFakeApi(
			localStorage,
			testToday,
			() => new Date(times[call++] ?? '2026-11-03T07:00:00Z')
		);
		location.hash = 'TL-17';
		render(PageWithApi, { api });
		await screen.findByRole('link', { name: 'All tickets' });
		const panel = await openComments();
		const box = panel.getByLabelText('Write a comment');
		for (const text of ['First', 'Second', 'Third']) {
			await fireEvent.input(box, { target: { value: text } });
			await fireEvent.keyDown(box, { key: 'Enter', ctrlKey: true });
		}
		await vi.waitFor(() => expect(commentLines()).toEqual(['First', 'Second', 'Third']));
	});

	it('draws no box when a press on the board closes the sidebar', async () => {
		await openTicket('Login page');
		await openComments();
		const region = screen.getByRole('region', { name: 'To do' });
		await fireEvent.pointerDown(region, { button: 0, isPrimary: true, clientX: 10, clientY: 10 });
		window.dispatchEvent(
			new PointerEvent('pointermove', { clientX: 600, clientY: 600, isPrimary: true })
		);
		window.dispatchEvent(new PointerEvent('pointerup', { isPrimary: true }));
		expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
		expect(screen.queryAllByRole('article', { name: /, selected$/ })).toHaveLength(0);
	});

	it('opens a ticket from all tickets without its comments, even after they were open', async () => {
		await openTicket('Login page');
		await openComments();
		// jsdom follows a link only on the element's own click, not a dispatched one.
		trail().getByRole('link', { name: 'All tickets' }).click();
		await fireEvent.click(await screen.findByRole('button', { name: 'Search index' }));
		await screen.findByRole('heading', { level: 1, name: 'Search index' });
		expect(screen.queryByRole('region', { name: /^Comments/ })).toBeNull();
	});
});
