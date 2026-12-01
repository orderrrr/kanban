// @vitest-environment jsdom
import { fireEvent, isInaccessible, render, screen, within } from '@testing-library/svelte';
import { tick } from 'svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { seedComments, seedTickets } from '../seed';
import { columns, columnTitles, levelPageCards } from '../types';
import { levelOf } from '../tickets';
import type { Column, Ticket, TicketComment } from '../types';
import Board from './Board.svelte';
import type { OnEdit } from './edits';
import { levelFrom, type LevelState } from './level';
import { stubObservers } from '../stub-observer';

const today = '2026-11-03';

afterEach(() => {
	vi.restoreAllMocks();
	vi.unstubAllGlobals();
});

function renderBoard() {
	render(Board, {
		level: levelUnder(seedTickets(today), seedComments(today), null),
		today,
		onEdit: async () => true,
		onOpen: () => {},
		onCardDecisions: () => {},
		onMore: () => {},
		pageScrolls: false
	});
}

// The level under `parent` (null for the top level), as the page gives it.
function levelUnder(
	tickets: Ticket[],
	comments: TicketComment[],
	parent: string | null
): LevelState {
	const ticket = parent === null ? null : (tickets.find((each) => each.id === parent) ?? null);
	return levelFrom(levelOf(tickets, comments, [], ticket));
}

// Matches the innermost element whose whole text is `text`, read as a screen
// reader reads it, though its words sit in more than one element.
function wholeText(text: string) {
	const read = (element: Element) => element.textContent?.replace(/\s+/g, ' ').trim();
	return (_content: string, element: Element | null) =>
		element !== null &&
		read(element) === text &&
		!Array.from(element.children).some((child) => read(child) === text);
}

function card(name: RegExp) {
	return within(screen.getByRole('article', { name }));
}

describe('Board', () => {
	it('shows the four columns in order, each with its ticket count', () => {
		renderBoard();
		const headings = screen
			.getAllByRole('heading', { level: 2 })
			.map((heading) => heading.textContent);
		expect(headings).toEqual(['Backlog', 'To do', 'In progress', 'Done']);
		expect(
			within(screen.getByRole('region', { name: 'Backlog' })).getByText('1 ticket')
		).toBeTruthy();
		expect(
			within(screen.getByRole('region', { name: 'To do' })).getByText('4 tickets')
		).toBeTruthy();
		expect(
			within(screen.getByRole('region', { name: 'In progress' })).getByText('2 tickets')
		).toBeTruthy();
		expect(within(screen.getByRole('region', { name: 'Done' })).getByText('1 ticket')).toBeTruthy();
	});

	it('puts each top-level ticket in its own column, in seed order, and no sub-tickets', () => {
		renderBoard();
		const names = (column: string) =>
			within(screen.getByRole('region', { name: column }))
				.getAllByRole('article')
				.map((article) => article.getAttribute('aria-label'));
		expect(names('To do')).toEqual([
			'TL-8 Search index',
			'TL-11 Export to CSV',
			'TL-17 Disk space alert',
			`TL-24 ${'é'.repeat(32)}`
		]);
		expect(names('In progress')).toEqual(['TL-1 Login page', 'TL-13 Fix session timeout']);
		expect(names('Done')).toEqual(['TL-18 Monthly usage report']);
		expect(names('Backlog')).toEqual(['TL-21 Email reminders']);
	});

	it("shows a ticket's sub-tickets when the board is under it", () => {
		render(Board, {
			level: levelUnder(seedTickets(today), [], 'TL-4'),
			today,
			onEdit: async () => true,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		expect(
			screen.getAllByRole('article').map((article) => article.getAttribute('aria-label'))
		).toEqual(['TL-6 Unit tests', 'TL-5 Write the handler']);
	});

	it('shows dates as DD/MM/YYYY', () => {
		renderBoard();
		expect(card(/^TL-1 /).getByText('27/10/2026 to 11/11/2026')).toBeTruthy();
	});

	it('marks only the overdue ticket, not the one due today or the one in Done', () => {
		renderBoard();
		expect(card(/^TL-11 /).getByText('Overdue')).toBeTruthy();
		expect(card(/^TL-13 /).queryByText('Overdue')).toBeNull();
		expect(card(/^TL-18 /).queryByText('Overdue')).toBeNull();
		expect(screen.getAllByText('Overdue')).toHaveLength(1);
	});

	it('shows only the ID and name of a ticket with no schedule and no sub-tickets', () => {
		renderBoard();
		const unscheduled = card(/^TL-17 /);
		expect(unscheduled.queryByText(/scheduled|to /)).toBeNull();
		expect(unscheduled.queryByRole('progressbar')).toBeNull();
		expect(unscheduled.getByRole('button', { name: 'Disk space alert' })).toBeTruthy();
	});

	it('shows progress for a ticket with every sub-ticket done', () => {
		renderBoard();
		const progress = card(/^TL-18 /).getByRole('progressbar', { name: '2 done' });
		expect(progress.getAttribute('title')).toBe('2 done');
		expect(progress.getAttribute('aria-valuetext')).toBe('2 done');
		expect(progress.getAttribute('aria-valuenow')).toBe('2');
		expect(progress.getAttribute('aria-valuemax')).toBe('2');
	});

	it('counts the tickets below in each stage, at any depth, Done first, leaving out stages with none', () => {
		renderBoard();
		// TL-1's 5 sub-tickets and the 2 below TL-4 (one done, one to do).
		const counts = '3 done, 1 in progress, 2 to do, 1 in backlog';
		const progress = card(/^TL-1 /).getByRole('progressbar', { name: counts });
		expect(progress.getAttribute('title')).toBe(counts);
		expect(progress.getAttribute('aria-valuetext')).toBe(counts);
		expect(progress.getAttribute('aria-valuenow')).toBe('3');
		expect(progress.getAttribute('aria-valuemax')).toBe('7');
		const reminders = card(/^TL-21 /).getByRole('progressbar', { name: '1 to do, 1 in backlog' });
		expect(reminders.getAttribute('aria-valuenow')).toBe('0');
	});

	it('says beside the bar how many tickets below are done out of all', () => {
		renderBoard();
		// The bar's name gives the counts, so a screen reader skips this text.
		expect(isInaccessible(card(/^TL-1 /).getByText('3/7 done'))).toBe(true);
		expect(card(/^TL-18 /).getByText('2/2 done')).toBeTruthy();
		expect(card(/^TL-21 /).getByText('0/2 done')).toBeTruthy();
		expect(card(/^TL-17 /).queryByText(/done$/)).toBeNull();
	});

	it('counts the comments on a ticket and every ticket below it, and shows nothing for none', () => {
		renderBoard();
		// TL-1 has one comment of its own and three on the tickets below it.
		const count = card(/^TL-1 /).getByText(wholeText('4 comments'));
		expect(count.getAttribute('title')).toBe('4 comments');
		expect(card(/^TL-17 /).queryByText(/comment/)).toBeNull();
	});

	it("keeps the card's ID, its keyboard grip, while its name and dates are edited", async () => {
		renderBoard();
		await fireEvent.click(card(/^TL-17 /).getByRole('button', { name: 'Edit TL-17' }));
		expect(card(/^TL-17 /).getByRole('form', { name: 'Edit TL-17' })).toBeTruthy();
		expect(card(/^TL-17 /).getByRole('button', { name: 'Move TL-17' })).toBeTruthy();
	});

	it("names each card's pencil for its ticket, and opens one editor, sending nothing", async () => {
		const onEdit = vi.fn(async () => true);
		render(Board, {
			level: levelUnder(seedTickets(today), [], null),
			today,
			onEdit,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		await fireEvent.click(card(/^TL-17 /).getByRole('button', { name: 'Edit TL-17' }));
		expect(card(/^TL-17 /).getAllByRole('form', { name: 'Edit TL-17' })).toHaveLength(1);
		expect(onEdit).not.toHaveBeenCalled();
	});

	it("keeps focus on the card's ID when moving there closes its editor", async () => {
		renderBoard();
		await fireEvent.click(card(/^TL-17 /).getByRole('button', { name: 'Edit TL-17' }));
		const grip = card(/^TL-17 /).getByRole('button', { name: 'Move TL-17' });
		// The editor saves on leaving only while the window has focus.
		vi.spyOn(document, 'hasFocus').mockReturnValue(true);
		grip.focus();
		await vi.waitFor(() => expect(card(/^TL-17 /).queryByRole('form')).toBeNull());
		expect(document.activeElement).toBe(
			card(/^TL-17 /).getByRole('button', { name: 'Move TL-17' })
		);
	});

	it('counts more than one comment in the plural', () => {
		const comment = (id: string) => ({
			id,
			ticketId: 'TL-17',
			text: 'Noted.',
			at: `${today}T09:00:00.000Z`
		});
		render(Board, {
			level: levelUnder(seedTickets(today), [comment('C-1'), comment('C-2')], null),
			today,
			onEdit: async () => true,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		expect(card(/^TL-17 /).getByText(wholeText('2 comments'))).toBeTruthy();
	});

	it('says "No tickets" in an empty column, and only there', () => {
		// Under TL-4, one sub-ticket is to do and one done: Backlog and In
		// progress are empty.
		render(Board, {
			level: levelUnder(seedTickets(today), [], 'TL-4'),
			today,
			onEdit: async () => true,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		const noTickets = (name: string) =>
			within(screen.getByRole('region', { name })).queryByText('No tickets') !== null;
		expect(noTickets('Backlog')).toBe(true);
		expect(noTickets('To do')).toBe(false);
		expect(noTickets('In progress')).toBe(true);
		expect(noTickets('Done')).toBe(false);
	});

	describe('on a narrow screen', () => {
		// jsdom has no layout: the column fills the top, the tabs sit in a row
		// below it, 100px each, in board order, and every card at one place.
		function useNarrowLayout(): void {
			vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (
				this: Element
			) {
				const tab = this.closest('[role="tab"]');
				if (tab !== null) {
					const at = columns.findIndex((column) =>
						tab.textContent?.trim().startsWith(columnTitles[column])
					);
					return DOMRect.fromRect({ x: at * 100, y: 2100, width: 100, height: 48 });
				}
				if (this.matches('[data-column], [data-column] > ul')) {
					return DOMRect.fromRect({ x: 0, y: 0, width: 290, height: 2000 });
				}
				if (this.closest('[data-ticket]') !== null) {
					return DOMRect.fromRect({ x: 10, y: 100, width: 270, height: 200 });
				}
				return DOMRect.fromRect({ x: 0, y: 0, width: 0, height: 0 });
			});
		}

		afterEach(() => {
			window.innerWidth = 1024;
		});

		function columnNames(): (string | null)[] {
			return screen.queryAllByRole('region').map((region) => region.getAttribute('aria-label'));
		}

		it('shows the stage tabs and only the chosen stage, In progress first', async () => {
			window.innerWidth = 699;
			renderBoard();
			expect(screen.getByRole('tablist', { name: 'Stages' })).toBeTruthy();
			expect(columnNames()).toEqual(['In progress']);
			await fireEvent.click(screen.getByRole('tab', { name: /^To do/ }));
			expect(columnNames()).toEqual(['To do']);
			// The chosen stage's column is the tab's panel.
			const tab = screen.getByRole('tab', { selected: true });
			expect(screen.getByRole('tabpanel').getAttribute('aria-labelledby')).toBe(tab.id);
		});

		it('counts the tickets of the level shown in each tab', () => {
			window.innerWidth = 699;
			render(Board, {
				level: levelUnder(seedTickets(today), [], 'TL-4'),
				today,
				onEdit: async () => true,
				onOpen: () => {},
				onCardDecisions: () => {},
				onMore: () => {},
				pageScrolls: false
			});
			expect(
				screen.getAllByRole('tab').map((tab) => tab.textContent?.replace(/\s+/g, ' ').trim())
			).toEqual(['Backlog 0', 'To do 1', 'In progress 0', 'Done 1']);
		});

		it('keeps the tab, and focus on the card, when a move to the next stage is refused', async () => {
			window.innerWidth = 699;
			render(Board, {
				level: levelUnder(seedTickets(today), [], null),
				today,
				onEdit: async () => false,
				onOpen: () => {},
				onCardDecisions: () => {},
				onMore: () => {},
				pageScrolls: false
			});
			const grip = screen.getByRole('button', { name: 'Move TL-1' });
			grip.focus();
			await fireEvent.keyDown(grip, { key: 'ArrowRight', altKey: true });
			expect(columnNames()).toEqual(['In progress']);
			expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Move TL-1' }));
		});

		it('clears the selection when another stage is chosen', async () => {
			window.innerWidth = 699;
			renderBoard();
			const grip = screen.getByRole('button', { name: 'Move TL-1' });
			await fireEvent.keyDown(grip, { key: ' ' });
			expect(screen.getByRole('article', { name: /, selected$/ })).toBeTruthy();
			await fireEvent.click(screen.getByRole('tab', { name: /^Done/ }));
			await fireEvent.click(screen.getByRole('tab', { name: /^In progress/ }));
			expect(screen.queryByRole('article', { name: /, selected$/ })).toBeNull();
		});

		it('switches to one stage when the window narrows', async () => {
			renderBoard();
			expect(columnNames()).toHaveLength(4);
			window.innerWidth = 699;
			await fireEvent(window, new Event('resize'));
			expect(columnNames()).toEqual(['In progress']);
		});

		it('drops on a tab at the very bottom, though a card joined that stage during the carry', async () => {
			window.innerWidth = 699;
			useNarrowLayout();
			const onEdit = vi.fn(async () => true);
			let tickets = seedTickets(today);
			const { rerender } = render(Board, {
				level: levelUnder(tickets, [], null),
				today,
				onEdit,
				onOpen: () => {},
				onCardDecisions: () => {},
				onMore: () => {},
				pageScrolls: false
			});
			const card = screen.getByRole('heading', { name: 'Login page' });
			await fireEvent.pointerDown(card, { button: 0, isPrimary: true, clientX: 150, clientY: 150 });
			window.dispatchEvent(
				new PointerEvent('pointermove', { clientX: 150, clientY: 170, isPrimary: true })
			);
			window.dispatchEvent(
				new PointerEvent('pointermove', { clientX: 350, clientY: 2120, isPrimary: true })
			);
			// Done gains a card from elsewhere while the carried card waits over its tab.
			tickets = [
				...tickets,
				{
					...tickets.find((ticket) => ticket.column === 'done' && ticket.parent === null)!,
					id: 'TL-500'
				}
			];
			await rerender({ level: levelUnder(tickets, [], null) });
			window.dispatchEvent(new PointerEvent('pointerup', { isPrimary: true }));
			await vi.waitFor(() => expect(onEdit).toHaveBeenCalled());
			const doneCount = tickets.filter(
				(ticket) => ticket.parent === null && ticket.column === 'done'
			).length;
			expect(onEdit).toHaveBeenCalledWith({
				kind: 'moveTicket',
				ticketId: 'TL-1',
				column: 'done',
				index: doneCount
			});
		});

		it('opens the gap last when a card joins the shown stage while a card waits over its tab', async () => {
			window.innerWidth = 699;
			useNarrowLayout();
			let tickets = seedTickets(today);
			const { rerender } = render(Board, {
				level: levelUnder(tickets, [], null),
				today,
				onEdit: async () => true,
				onOpen: () => {},
				onCardDecisions: () => {},
				onMore: () => {},
				pageScrolls: false
			});
			// TL-13 is carried over the tab of In progress, the stage shown.
			const card = screen.getByRole('heading', { name: 'Fix session timeout' });
			await fireEvent.pointerDown(card, { button: 0, isPrimary: true, clientX: 150, clientY: 150 });
			window.dispatchEvent(
				new PointerEvent('pointermove', { clientX: 150, clientY: 170, isPrimary: true })
			);
			window.dispatchEvent(
				new PointerEvent('pointermove', { clientX: 250, clientY: 2120, isPrimary: true })
			);
			tickets = [
				...tickets,
				{ ...tickets.find((ticket) => ticket.id === 'TL-1')!, id: 'TL-500', name: 'Joined' }
			];
			await rerender({ level: levelUnder(tickets, [], null) });
			const rows = within(screen.getByRole('region', { name: 'In progress' })).getAllByRole(
				'listitem'
			);
			expect(rows.at(-1)?.textContent).toContain('Drop here');
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('offers one new-ticket line under the tabs on every stage, adding to Backlog', async () => {
			window.innerWidth = 699;
			const onEdit = vi.fn(async () => true);
			render(Board, {
				level: levelUnder(seedTickets(today), [], null),
				today,
				onEdit,
				onOpen: () => {},
				onCardDecisions: () => {},
				onMore: () => {},
				pageScrolls: false
			});
			for (const column of columns) {
				await fireEvent.click(
					screen.getByRole('tab', { name: new RegExp(`^${columnTitles[column]}`) })
				);
				expect(screen.getAllByRole('button', { name: '+ New ticket' })).toHaveLength(1);
				const panel = within(screen.getByRole('tabpanel'));
				expect(panel.queryByRole('button', { name: '+ New ticket' })).toBeNull();
			}
			await fireEvent.click(screen.getByRole('tab', { name: /^In progress/ }));
			await fireEvent.click(screen.getByRole('button', { name: '+ New ticket' }));
			const field = screen.getByLabelText('New ticket');
			await fireEvent.input(field, { target: { value: 'Added on In progress' } });
			await fireEvent.keyDown(field, { key: 'Enter' });
			expect(onEdit).toHaveBeenCalledWith({
				kind: 'createTicket',
				name: 'Added on In progress',
				schedule: null,
				parent: null
			});
		});

		it('adds under the ticket the board is under, from the line under the tabs', async () => {
			window.innerWidth = 699;
			const onEdit = vi.fn(async () => true);
			render(Board, {
				level: levelUnder(seedTickets(today), [], 'TL-4'),
				today,
				onEdit,
				onOpen: () => {},
				onCardDecisions: () => {},
				onMore: () => {},
				pageScrolls: false
			});
			await fireEvent.click(screen.getByRole('button', { name: '+ New ticket' }));
			const field = screen.getByLabelText('New ticket');
			await fireEvent.input(field, { target: { value: 'Sub-ticket' } });
			await fireEvent.keyDown(field, { key: 'Enter' });
			expect(onEdit).toHaveBeenCalledWith({
				kind: 'createTicket',
				name: 'Sub-ticket',
				schedule: null,
				parent: 'TL-4'
			});
		});

		it('offers the new-ticket line only at the end of Backlog from 700px', () => {
			window.innerWidth = 700;
			renderBoard();
			expect(screen.getAllByRole('button', { name: '+ New ticket' })).toHaveLength(1);
			const backlog = within(screen.getByRole('region', { name: 'Backlog' }));
			expect(backlog.getByRole('button', { name: '+ New ticket' })).toBeTruthy();
		});

		it('shows all four columns and no tabs from 700px', () => {
			window.innerWidth = 700;
			renderBoard();
			expect(screen.queryByRole('tablist')).toBeNull();
			expect(columnNames()).toEqual(['Backlog', 'To do', 'In progress', 'Done']);
		});
	});

	it('shows the ticket at every limit in full', () => {
		renderBoard();
		const limit = card(/^TL-24 /);
		expect(limit.getByRole('heading', { level: 3 }).textContent).toBe('é'.repeat(32));
		// Its 64 sub-tickets and the chain of 30 below the first, to the depth limit.
		expect(limit.getByRole('progressbar', { name: '94 to do' })).toBeTruthy();
	});
});

// TL-1 in In progress and TL-2 in Done at the top, and 120 tickets in To
// do, of which the level loads the first page.
function wideLevel(): LevelState {
	const inProgress: Ticket = {
		id: 'TL-1',
		name: 'Moving',
		column: 'in_progress',
		schedule: null,
		parent: null,
		description: '',
		colour: null
	};
	const wide = Array.from({ length: 120 }, (_unused, index): Ticket => ({
		...inProgress,
		id: `TL-${index + 10}`,
		name: `Wide ${index + 1}`,
		column: 'todo'
	}));
	const done: Ticket = { ...inProgress, id: 'TL-2', name: 'Finished', column: 'done' };
	return levelUnder([inProgress, done, ...wide], [], null);
}

describe('a level with more tickets than it has loaded', () => {
	afterEach(() => {
		window.innerWidth = 1024;
	});

	it("counts every ticket in a column's header, and shows the cards loaded", () => {
		render(Board, {
			level: wideLevel(),
			today,
			onEdit: async () => true,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		const todo = within(screen.getByRole('region', { name: 'To do' }));
		expect(todo.getByText('120 tickets')).toBeTruthy();
		expect(todo.getAllByRole('article')).toHaveLength(levelPageCards);
		expect(todo.queryByText('No tickets')).toBeNull();
	});

	it('moves a card with Alt and an arrow to the true bottom of the next column', async () => {
		const onEdit = vi.fn(async () => true);
		render(Board, {
			level: wideLevel(),
			today,
			onEdit,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		const grip = screen.getByRole('button', { name: 'Move TL-1' });
		grip.focus();
		await fireEvent.keyDown(grip, { key: 'ArrowLeft', altKey: true });
		expect(onEdit).toHaveBeenCalledWith({
			kind: 'moveTicket',
			ticketId: 'TL-1',
			column: 'todo',
			index: 120
		});
	});

	// jsdom has no layout: each column is 300px wide, side by side, its cards
	// all at one place near its top; on a narrow screen the tabs sit in a row
	// below, 100px each.
	function useLayout(): void {
		vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (
			this: Element
		) {
			const tab = this.closest('[role="tab"]');
			if (tab !== null) {
				const at = columns.findIndex((column) =>
					tab.textContent?.trim().startsWith(columnTitles[column])
				);
				return DOMRect.fromRect({ x: at * 100, y: 2100, width: 100, height: 48 });
			}
			const area = this.closest('[data-column]');
			const at = columns.findIndex((column) => area?.getAttribute('data-column') === column);
			if (this.closest('[data-ticket]') !== null) {
				return DOMRect.fromRect({ x: at * 300 + 10, y: 100, width: 270, height: 200 });
			}
			if (area !== null) return DOMRect.fromRect({ x: at * 300, y: 0, width: 290, height: 2000 });
			return DOMRect.fromRect({ x: 0, y: 0, width: 0, height: 0 });
		});
	}

	// Presses the card named `name` at height `pressY`, 700px across, in the
	// In progress column, then moves the pointer through `moves`, letting the
	// board draw after each.
	async function press(name: string, pressY: number, moves: [number, number][]): Promise<void> {
		const card = screen.getByRole('heading', { name });
		await fireEvent.pointerDown(card, {
			button: 0,
			isPrimary: true,
			clientX: 700,
			clientY: pressY
		});
		for (const [x, y] of moves) await moveTo(x, y);
	}

	// Moves the pointer to (x, y) and lets the board draw.
	async function moveTo(x: number, y: number): Promise<void> {
		window.dispatchEvent(
			new PointerEvent('pointermove', { clientX: x, clientY: y, isPrimary: true })
		);
		await tick();
	}

	// Lifts the card named `name`, pressed 150px down, and holds it at (toX, toY).
	async function hold(name: string, toX: number, toY: number): Promise<void> {
		await press(name, 150, [
			[700, 170],
			[toX, toY]
		]);
	}

	async function carry(name: string, toX: number, toY: number): Promise<void> {
		await hold(name, toX, toY);
		window.dispatchEvent(new PointerEvent('pointerup', { isPrimary: true }));
	}

	// Renders the level with more tickets than it has loaded. Its lists
	// scroll unless `pageScrolls` says the page does.
	function renderWideLevel({
		onEdit = vi.fn(async () => true),
		pageScrolls = false
	}: { onEdit?: OnEdit; pageScrolls?: boolean } = {}) {
		return render(Board, {
			level: wideLevel(),
			today,
			onEdit,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls
		});
	}

	// Gives how far down a row's inline `transform`, a 2D matrix as a browser
	// computes it, draws the row. It reads the matrix itself, not with `glideDown`,
	// so a test never depends on the code it checks.
	function drawnLower(row: HTMLElement): number {
		const transform = row.style.transform;
		if (transform === '') return 0;
		return Number(transform.slice(transform.indexOf('(') + 1, -1).split(',')[5]);
	}

	// jsdom has no layout: as `useLayout`, but the board is `boardWidth`
	// wide and 2000px high, its columns moved left by how far it is
	// scrolled, and each row of a list is 100px high, one under the other,
	// moved up by how far its list is scrolled, and drawn lower by the glide
	// its inline `transform` matrix gives it.
	function useScrollingLayout(boardWidth = 1200): void {
		vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (
			this: Element
		) {
			const tab = this.closest('[role="tab"]');
			if (tab !== null) {
				const at = columns.findIndex((column) =>
					tab.textContent?.trim().startsWith(columnTitles[column])
				);
				return DOMRect.fromRect({ x: at * 100, y: 2100, width: 100, height: 48 });
			}
			// The board is the element whose children are the columns. Only
			// the children are checked: `middlesOf` measures each row and its
			// list on every frame, and a search of all under each list made
			// the frame tests take seconds.
			if ([...this.children].some((child) => child.hasAttribute('data-column'))) {
				return DOMRect.fromRect({ x: 0, y: 0, width: boardWidth, height: 2000 });
			}
			const area = this.closest('[data-column]');
			const at = columns.findIndex((column) => area?.getAttribute('data-column') === column);
			const left = at * 300 - (area?.parentElement?.scrollLeft ?? 0);
			const row = this.closest('li');
			const list = row?.parentElement;
			if (row !== null && list !== null && list !== undefined) {
				const top = [...list.children].indexOf(row) * 100 - list.scrollTop + drawnLower(row);
				return DOMRect.fromRect({ x: left + 10, y: top, width: 270, height: 100 });
			}
			if (area !== null) return DOMRect.fromRect({ x: left, y: 0, width: 290, height: 2000 });
			return DOMRect.fromRect({ x: 0, y: 0, width: 0, height: 0 });
		});
	}

	function toDoList(): HTMLElement {
		return within(screen.getByRole('region', { name: 'To do' })).getByRole('list');
	}

	// Gives the gap's place among To do's rows, or null when To do has no gap.
	function gapPlace(): number | null {
		const place = within(toDoList())
			.getAllByRole('listitem')
			.findIndex((row) => within(row).queryByText('Drop here') !== null);
		return place === -1 ? null : place;
	}

	it('lands a card by where the cards rest, not where a glide draws them', async () => {
		useScrollingLayout();
		const onEdit = vi.fn(async () => true);
		renderWideLevel({ onEdit });
		// Wide 2 rests at 100 to 200, but its glide draws it 100px lower. The
		// carried card, pressed 150px below its top, is at 170 to 270: its
		// top, 170, is past where Wide 2 rests (middle 150), short of where it
		// is drawn (middle 250).
		const wideTwo = within(toDoList()).getAllByRole('listitem')[1];
		if (wideTwo === undefined) throw new Error('To do has no second card');
		wideTwo.style.transform = 'matrix(1, 0, 0, 1, 0, 100)';
		await carry('Moving', 450, 320);
		await vi.waitFor(() =>
			expect(onEdit).toHaveBeenCalledWith({
				kind: 'moveTicket',
				ticketId: 'TL-1',
				column: 'todo',
				index: 2
			})
		);
	});

	it('lands a card as if a card leaving its list were not there', async () => {
		useScrollingLayout();
		const onEdit = vi.fn(async () => true);
		renderWideLevel({ onEdit });
		// Wide 2 is leaving: inert, and held where it was drawn by a translate
		// of 100px. Without it, Wide 3 is the second card, resting at 200 to
		// 300; the carried card, pressed 150px below its top, is at 170 to
		// 270. Its top, 170, is past where Wide 2 would rest (middle 150) but
		// short of Wide 3's middle (250), so it lands at 1.
		const wideTwo = within(toDoList()).getAllByRole('listitem')[1];
		if (wideTwo === undefined) throw new Error('To do has no second card');
		wideTwo.setAttribute('inert', '');
		wideTwo.style.transform = 'matrix(1, 0, 0, 1, 0, 100)';
		await carry('Moving', 450, 320);
		await vi.waitFor(() =>
			expect(onEdit).toHaveBeenCalledWith({
				kind: 'moveTicket',
				ticketId: 'TL-1',
				column: 'todo',
				index: 1
			})
		);
	});

	// Does what `press` does, then drops the card where the last move left it.
	async function carryGrabbed(
		name: string,
		pressY: number,
		moves: [number, number][]
	): Promise<void> {
		await press(name, pressY, moves);
		window.dispatchEvent(new PointerEvent('pointerup', { isPrimary: true }));
	}

	it.each([
		['its top', 10],
		['its bottom', 90]
	])(
		'lands a card by where it is carried, wherever it was grabbed: here by %s',
		async (_where, grabY) => {
			useScrollingLayout();
			const onEdit = vi.fn(async () => true);
			renderWideLevel({ onEdit });
			// Moving rests at 0 to 100 in In progress. Carried to 120 to 220, its
			// top, 120, is past Wide 1's middle (50) and short of Wide 2's (150).
			await carryGrabbed('Moving', grabY, [
				[700, grabY + 20],
				[450, 120 + grabY]
			]);
			await vi.waitFor(() =>
				expect(onEdit).toHaveBeenCalledWith({
					kind: 'moveTicket',
					ticketId: 'TL-1',
					column: 'todo',
					index: 1
				})
			);
		}
	);

	it('opens the gap in a column just entered where the next move keeps it', async () => {
		useScrollingLayout();
		renderWideLevel();
		// Entered at 120 to 220: the gap opens after Wide 1, and a 1px move
		// keeps it there.
		await press('Moving', 10, [
			[700, 30],
			[450, 130]
		]);
		expect(gapPlace()).toBe(1);
		await moveTo(450, 131);
		expect(gapPlace()).toBe(1);
		window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
	});

	it.each([
		['stays above it while its bottom is on that middle', 150, 1],
		['moves below it once its bottom passes that middle', 151, 2]
	])(
		"moves the gap by the carried card's leading edge against the next card's middle: it %s",
		async (_what, topCarried, index) => {
			useScrollingLayout();
			const onEdit = vi.fn(async () => true);
			renderWideLevel({ onEdit });
			// Grabbed 10px below its top. Carried to 90 to 190 the gap opens
			// at 1, after Wide 1; Wide 2 then rests at 200 to 300 (middle 250).
			await carryGrabbed('Moving', 10, [
				[700, 30],
				[450, 100],
				[450, topCarried + 10]
			]);
			await vi.waitFor(() =>
				expect(onEdit).toHaveBeenCalledWith({
					kind: 'moveTicket',
					ticketId: 'TL-1',
					column: 'todo',
					index
				})
			);
		}
	);

	it("does not start the cards' glides afresh on a move that keeps the gap where it is", async () => {
		useScrollingLayout();
		renderWideLevel();
		await press('Moving', 10, [
			[700, 30],
			[450, 100]
		]);
		const place = gapPlace();
		if (place === null) throw new Error('no gap opened in To do');
		const gap = within(toDoList()).getAllByRole('listitem')[place];
		// A list starts its cards' glides by measuring every row, the gap
		// among them; nothing else measures the gap while it holds still.
		const measure = vi.mocked(Element.prototype.getBoundingClientRect);
		measure.mockClear();
		await moveTo(450, 101);
		expect(measure.mock.contexts).not.toContain(gap);
		window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
	});

	it('lands a card dropped in the space between two columns in the nearer one', async () => {
		useScrollingLayout();
		const onEdit = vi.fn(async () => true);
		renderWideLevel({ onEdit });
		// To do is 300 to 590 and In progress 600 to 890: 593 is nearer To
		// do. The carried card is at 170 to 270, its top past Wide 2's middle
		// (150).
		await carry('Moving', 593, 320);
		await vi.waitFor(() =>
			expect(onEdit).toHaveBeenCalledWith({
				kind: 'moveTicket',
				ticketId: 'TL-1',
				column: 'todo',
				index: 2
			})
		);
	});

	describe('held at an edge', () => {
		afterEach(() => {
			document.documentElement.scrollTop = 0;
		});

		// Animation frames run only when the test runs them, each
		// `milliseconds` after the one before: 60 a second unless a test says.
		// The first frame of a carry only starts the clock, so it scrolls nothing.
		function stubFrames(): { run: (count: number, milliseconds?: number) => void } {
			const waiting = new Map<number, FrameRequestCallback>();
			let made = 0;
			let now = 0;
			vi.stubGlobal('requestAnimationFrame', (callback: FrameRequestCallback) => {
				made++;
				waiting.set(made, callback);
				return made;
			});
			vi.stubGlobal('cancelAnimationFrame', (id: number) => waiting.delete(id));
			return {
				run(count, milliseconds = 1000 / 60) {
					for (let frame = 0; frame < count; frame++) {
						now += milliseconds;
						const due = [...waiting.values()];
						waiting.clear();
						for (const callback of due) callback(now);
					}
				}
			};
		}

		// 10px above the To do list's bottom edge, where it scrolls 900px a
		// second: 15px a frame at 60 frames a second.
		const nearToDoBottom = [450, 1990] as const;

		it('scrolls the column under the card each frame', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel();
			await hold('Moving', ...nearToDoBottom);
			frames.run(4);
			expect(toDoList().scrollTop).toBeCloseTo(45);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('scrolls as far in the same time at 60 and at 120 frames a second', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel();
			await hold('Moving', ...nearToDoBottom);
			frames.run(1);
			// 100 ms at 900px a second is 90px, in 6 frames or in 12.
			frames.run(6, 1000 / 60);
			expect(toDoList().scrollTop).toBeCloseTo(90);
			frames.run(12, 1000 / 120);
			expect(toDoList().scrollTop).toBeCloseTo(180);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('scrolls no further after a long frame, as after a switch to another tab, than after 50 ms', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel();
			await hold('Moving', ...nearToDoBottom);
			frames.run(1);
			frames.run(1, 5000);
			expect(toDoList().scrollTop).toBeCloseTo(45);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('does not scroll a column while the card is away from its edges', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel();
			await hold('Moving', 450, 1000);
			frames.run(3);
			expect(toDoList().scrollTop).toBe(0);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('lands the card where the scroll brought it, though the pointer stayed still', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			const onEdit = vi.fn(async () => true);
			renderWideLevel({ onEdit });
			// The carried card is at 1840 to 1940, as it was pressed 150px
			// below its top. Before the scroll it would land at 18, after every
			// middle its top has passed; the 180px scroll brings two more rows
			// up past its bottom.
			await hold('Moving', ...nearToDoBottom);
			frames.run(13);
			window.dispatchEvent(new PointerEvent('pointerup', { isPrimary: true }));
			await vi.waitFor(() =>
				expect(onEdit).toHaveBeenCalledWith({
					kind: 'moveTicket',
					ticketId: 'TL-1',
					column: 'todo',
					index: 20
				})
			);
		});

		it.each([
			['the lists scroll', false],
			['the page scrolls', true]
		])(
			'scrolls the board sideways under a card held at its right edge, to land in the column brought there, where %s',
			async (_scroller, pageScrolls) => {
				// The board ends 10px right of the pointer, which is in the space
				// between In progress (600 to 890) and Done (900 to 1190).
				useScrollingLayout(905);
				const frames = stubFrames();
				const onEdit = vi.fn(async () => true);
				renderWideLevel({ onEdit, pageScrolls });
				await hold('Moving', 895, 300);
				frames.run(2);
				window.dispatchEvent(new PointerEvent('pointerup', { isPrimary: true }));
				await vi.waitFor(() =>
					expect(onEdit).toHaveBeenCalledWith({
						kind: 'moveTicket',
						ticketId: 'TL-1',
						column: 'done',
						index: 1
					})
				);
			}
		);

		it('scrolls the page on a narrow screen, where the page holds the column', async () => {
			window.innerWidth = 699;
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel({ pageScrolls: true });
			await hold('Moving', 700, window.innerHeight - 10);
			frames.run(4);
			expect(document.documentElement.scrollTop).toBeCloseTo(45);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('starts each carry without a scroll, however long since the last one', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel();
			await hold('Moving', ...nearToDoBottom);
			frames.run(2);
			// Waits for the board to put the card back, so it can be lifted again.
			await fireEvent(window, new PointerEvent('pointercancel', { isPrimary: true }));
			frames.run(1, 30);
			await hold('Moving', ...nearToDoBottom);
			frames.run(1);
			expect(toDoList().scrollTop).toBeCloseTo(15);
			frames.run(1);
			expect(toDoList().scrollTop).toBeCloseTo(30);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('scrolls the page, not the column, with four columns where the page scrolls as a whole', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel({ pageScrolls: true });
			await hold('Moving', 450, window.innerHeight - 10);
			frames.run(4);
			expect(document.documentElement.scrollTop).toBeCloseTo(45);
			expect(toDoList().scrollTop).toBe(0);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('scrolls the column, not the page, with four columns where the lists scroll', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel();
			await hold('Moving', ...nearToDoBottom);
			frames.run(4);
			expect(toDoList().scrollTop).toBeCloseTo(45);
			expect(document.documentElement.scrollTop).toBe(0);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
		});

		it('stops scrolling at the drop', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			const onEdit = vi.fn(async () => true);
			renderWideLevel({ onEdit });
			await hold('Moving', ...nearToDoBottom);
			frames.run(2);
			window.dispatchEvent(new PointerEvent('pointerup', { isPrimary: true }));
			await vi.waitFor(() => expect(onEdit).toHaveBeenCalled());
			frames.run(3);
			expect(toDoList().scrollTop).toBeCloseTo(15);
		});

		it('stops scrolling when the carry is given up', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			renderWideLevel();
			await hold('Moving', ...nearToDoBottom);
			frames.run(2);
			window.dispatchEvent(new PointerEvent('pointercancel', { isPrimary: true }));
			frames.run(3);
			expect(toDoList().scrollTop).toBeCloseTo(15);
		});

		it('stops scrolling when the board is taken off the page', async () => {
			useScrollingLayout();
			const frames = stubFrames();
			const { unmount } = renderWideLevel();
			await hold('Moving', ...nearToDoBottom);
			const list = toDoList();
			frames.run(2);
			unmount();
			frames.run(3);
			expect(list.scrollTop).toBeCloseTo(15);
		});
	});

	it('drops a card below the last loaded card just after it, in sight', async () => {
		useLayout();
		const onEdit = vi.fn(async () => true);
		render(Board, {
			level: wideLevel(),
			today,
			onEdit,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		await carry('Moving', 450, 1500);
		await vi.waitFor(() =>
			expect(onEdit).toHaveBeenCalledWith({
				kind: 'moveTicket',
				ticketId: 'TL-1',
				column: 'todo',
				index: levelPageCards
			})
		);
	});

	it('drops a card on a stage tab at the true bottom, without itself in its own stage', async () => {
		window.innerWidth = 699;
		useLayout();
		const onEdit = vi.fn(async () => true);
		render(Board, {
			level: wideLevel(),
			today,
			onEdit,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		await fireEvent.click(screen.getByRole('tab', { name: /^To do/ }));
		await carry('Wide 1', 150, 2120);
		await vi.waitFor(() =>
			expect(onEdit).toHaveBeenCalledWith({
				kind: 'moveTicket',
				ticketId: 'TL-10',
				column: 'todo',
				index: 119
			})
		);
	});

	it('says nothing of "No tickets" in a column with none loaded but some to load', () => {
		const level = wideLevel();
		const unloaded = { ...level.columns.todo, cards: [], next: '0' };
		render(Board, {
			level: { ...level, columns: { ...level.columns, todo: unloaded } },
			today,
			onEdit: async () => true,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		const todo = within(screen.getByRole('region', { name: 'To do' }));
		expect(todo.queryByText('No tickets')).toBeNull();
		expect(
			within(screen.getByRole('region', { name: 'Backlog' })).getByText('No tickets')
		).toBeTruthy();
	});

	it('counts every ticket of each stage on its tab', () => {
		window.innerWidth = 699;
		render(Board, {
			level: wideLevel(),
			today,
			onEdit: async () => true,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore: () => {},
			pageScrolls: false
		});
		expect(
			screen.getAllByRole('tab').map((tab) => tab.textContent?.replace(/\s+/g, ' ').trim())
		).toEqual(['Backlog 0', 'To do 120', 'In progress 1', 'Done 1']);
	});
});

describe('loading a column on scroll', () => {
	afterEach(() => {
		vi.unstubAllGlobals();
	});

	let observers = stubObservers();

	function renderWide({
		level = wideLevel(),
		pageScrolls = false,
		onMore
	}: {
		level?: LevelState;
		pageScrolls?: boolean;
		onMore: (column: Column) => void;
	}) {
		observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		render(Board, {
			level,
			today,
			onEdit: async () => true,
			onOpen: () => {},
			onCardDecisions: () => {},
			onMore,
			pageScrolls
		});
	}

	it('watches the tenth card from the end, within its own list, and asks for more when it shows', () => {
		const onMore = vi.fn();
		renderWide({ onMore });
		const found = observers.watching();
		expect(found).not.toBeNull();
		const cards = within(screen.getByRole('region', { name: 'To do' })).getAllByRole('article');
		expect(found?.element.contains(cards.at(-10)!)).toBe(true);
		const list = within(screen.getByRole('region', { name: 'To do' })).getByRole('list');
		expect(found?.observer.root).toBe(list);
		found?.observer.show(found.element);
		expect(onMore).toHaveBeenCalledExactlyOnceWith('todo');
	});

	// Where the page scrolls, the lists do not clip, so a watch within a list
	// would see every card at once and load every page on open.
	it('watches the tenth card from the end within the window where the page scrolls', () => {
		const onMore = vi.fn();
		renderWide({ pageScrolls: true, onMore });
		const found = observers.watching();
		const cards = within(screen.getByRole('region', { name: 'To do' })).getAllByRole('article');
		expect(found?.element.contains(cards.at(-10)!)).toBe(true);
		expect(found?.observer.root).toBeNull();
		expect(onMore).not.toHaveBeenCalled();
		found?.observer.show(found.element);
		expect(onMore).toHaveBeenCalledExactlyOnceWith('todo');
	});

	it('watches the first card of a column with more to load but fewer than ten loaded', () => {
		const level = wideLevel();
		const few = { ...level.columns.todo, cards: level.columns.todo.cards.slice(0, 3) };
		renderWide({ level: { ...level, columns: { ...level.columns, todo: few } }, onMore: vi.fn() });
		const cards = within(screen.getByRole('region', { name: 'To do' })).getAllByRole('article');
		expect(observers.watching()?.element.contains(cards[0]!)).toBe(true);
	});

	it('watches nothing in a column with no more to load', () => {
		const onMore = vi.fn();
		renderWide({ level: levelUnder(seedTickets(today), [], null), onMore });
		expect(observers.watching()).toBeNull();
	});
});
