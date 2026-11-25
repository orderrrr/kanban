<script lang="ts">
	import { tick } from 'svelte';
	import type { Snippet } from 'svelte';
	import { fly } from 'svelte/transition';
	import { durationLong, easing, motion } from '../motion';
	import type { Column, IsoDate, Ticket } from '../types';
	import type { CommentPages } from './comment-pages';
	import { isOverdue } from '../types';
	import type { ShownCard, TicketLevelState } from './level';
	import { columnCounts } from './level';
	import { stageTotal } from './stages';
	import Board from './Board.svelte';
	import Comments from './Comments.svelte';
	import DateRange from './DateRange.svelte';
	import DecisionsButton from './DecisionsButton.svelte';
	import { escapeIsFree, focusIfLost } from './sidebar-keys';
	import PageHeader from './PageHeader.svelte';
	import { MediaQuery } from 'svelte/reactivity';
	import { phoneQuery } from './layout';
	import PanelResizer from './PanelResizer.svelte';
	import ProgressBar from './ProgressBar.svelte';
	import { panelWidthMax, panelWidthMin, panelWidthWithin } from './panel-width';
	import { readPanelWidth, savePanelWidth } from './view-settings';
	import Description from './Description.svelte';
	import type { OnEdit } from './edits';
	import TicketEditor from './TicketEditor.svelte';

	interface Props {
		// The level under the ticket: its trail, the ticket and its sub-tickets.
		level: TicketLevelState;
		// The comment pages the open sidebar has loaded, or null while none are.
		comments: CommentPages | null;
		today: IsoDate;
		onEdit: OnEdit;
		// Opens a ticket, or all tickets when null.
		onOpen: (id: string | null) => void;
		// Whether the comments sidebar is open. The page keeps it, so it stays
		// open when a tagged comment's ticket is opened from it.
		commentsOpen: boolean;
		onComments: (open: boolean) => void;
		// It is true while the decisions pane shows this level.
		decisionsOpen: boolean;
		// Asks the page to open the decisions pane on this level, or close it.
		onDecisions: () => void;
		// A card's "Waiting on a decision" asks the page to open the decisions
		// pane on that card's ticket.
		onCardDecisions: (ticket: ShownCard) => void;
		// It is the page's decisions pane, shown over the board as the comments are.
		decisions: Snippet;
		// Asks for the next page of a column of the board.
		onMore: (column: Column) => void;
		// Asks for the sidebar's next older page of comments.
		onMoreComments: () => void;
	}

	let {
		level,
		comments,
		today,
		onEdit,
		onOpen,
		commentsOpen,
		onComments,
		decisionsOpen,
		onDecisions,
		onCardDecisions,
		decisions,
		onMore,
		onMoreComments
	}: Props = $props();

	// The open ticket, which the level is under.
	const ticket = $derived(level.parent);

	// The progress counts every ticket below this one, at any depth, in each
	// stage, as last read: a new sub-ticket counts from the re-read after it.
	// The sub-ticket count is only of the tickets directly under it, those its
	// level shows.
	const progress = $derived(level.parentProgress);
	const hasProgress = $derived(stageTotal(progress) > 0);
	const subTicketCount = $derived(stageTotal(columnCounts(level)));

	// This is the window's width, which bounds the details panel.
	let windowWidth = $state(window.innerWidth);
	const phone = new MediaQuery(phoneQuery);
	const narrow = $derived(phone.current);
	// This is the width the operator chose for the details panel, kept in this browser.
	let widthChosen = $state(readPanelWidth());
	const panelWidth = $derived(panelWidthWithin(widthChosen, windowWidth));

	// Whether the line under the name has anything to say.
	const hasMeta = $derived(ticket.schedule !== null || subTicketCount > 0);

	// The tickets above this one, from the top level down.
	const above = $derived(level.trail.slice(0, -1));

	let editing = $state(false);
	let toggle = $state<HTMLButtonElement | null>(null);
	let sidebar = $state<HTMLElement | null>(null);

	// The sidebar's width, which it also slides in by.
	const sidebarWidth = 360;

	// What is typed in the sidebar's box and not sent yet, kept while the
	// sidebar is closed.
	let commentDraft = $state('');

	// A press outside the open sidebar closes it and does nothing else, so a
	// click to close never changes the board: the press goes no further, and
	// the pointer click that follows it is dropped. A click from the keyboard
	// (its `detail` is 0) is never dropped, and the next press or key clears
	// the mark, as a drag gives no click.
	let dropNextClick = false;
	// This holds the header's Decisions button.
	let decisionsBox = $state<HTMLElement>();

	function closeOnPressOutside(event: PointerEvent): void {
		dropNextClick = false;
		if (!commentsOpen || !(event.target instanceof Node)) return;
		if (sidebar?.contains(event.target) || toggle?.contains(event.target)) return;
		// The Decisions button, and a card's "Waiting on a decision", close the
		// sidebar themselves, as they open the decisions pane.
		if (decisionsBox?.contains(event.target)) return;
		if (event.target instanceof Element && event.target.closest('[data-opens-pane]')) return;
		event.preventDefault();
		event.stopPropagation();
		dropNextClick = true;
		void closeComments();
	}

	function dropClickAfterClose(event: MouseEvent): void {
		if (!dropNextClick || event.detail === 0) return;
		dropNextClick = false;
		event.preventDefault();
		event.stopPropagation();
	}

	// The comments on this ticket and on every ticket below it, as the level
	// counts them.
	const commentCount = $derived(level.parentCommentCount);

	// Closing puts focus on the toggle, so a keyboard user carries on from
	// there instead of the top of the page; but focus in an editor outside the
	// sidebar stays, as leaving the editor would save and close it.
	async function closeComments(): Promise<void> {
		const focus = document.activeElement;
		const inEditor =
			focus !== null &&
			!(sidebar?.contains(focus) ?? false) &&
			focus.closest('input, textarea, select, form') !== null;
		const toToggle = !inEditor;
		onComments(false);
		await tick();
		if (toToggle) toggle?.focus();
	}

	// Escape closes the sidebar only when nothing else uses it: not in a field
	// (where it gives up what was typed), and not when a carry or a box used it
	// (they hear it first and mark it so).
	function closeOnEscape(event: KeyboardEvent): void {
		if (commentsOpen && escapeIsFree(event)) void closeComments();
	}

	// When the view opens with focus nowhere (the link or button that opened
	// it went with the old view), focus goes to the ticket's name, so a
	// keyboard or screen reader user carries on from the top of the ticket.
	function focusHeadingIfLost(heading: HTMLElement): void {
		if (document.activeElement !== document.body) return;
		heading.focus();
	}
</script>

<svelte:window
	onkeydown={(event) => {
		dropNextClick = false;
		closeOnEscape(event);
	}}
	onpointerdowncapture={closeOnPressOutside}
	onclickcapture={dropClickAfterClose}
	bind:innerWidth={windowWidth}
/>

<section class="ticket-view" aria-label={ticket.id}>
	<!-- The Comments button sits in the header with its word. On a phone it sits
	     beside the name as an icon and the count, and its label names it in
	     full for a screen reader. -->
	{#snippet commentsToggle()}
		<button
			type="button"
			class="comments-toggle"
			class:narrow
			aria-label={narrow ? `Comments, ${commentCount}` : undefined}
			aria-expanded={commentsOpen}
			aria-controls="comments-panel"
			bind:this={toggle}
			onclick={() => (commentsOpen ? closeComments() : onComments(true))}
		>
			<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
				<path
					d="M2.5 3.5h11v7h-6l-3 2.5v-2.5h-2z"
					fill="none"
					stroke="currentColor"
					stroke-width="1.5"
					stroke-linejoin="round"
				/>
			</svg>
			{#if !narrow}Comments{/if}
			<span class="count">{commentCount}</span>
		</button>
	{/snippet}
	<PageHeader steps={above} current={ticket}>
		{#snippet actions()}
			{#if !narrow && hasProgress}
				<!-- Named for its ticket, as the cards' bars are named by their cards. -->
				<div class="header-progress" role="group" aria-label="Progress of {ticket.name}">
					<ProgressBar {progress} />
				</div>
			{/if}
			<span class="decisions-box" bind:this={decisionsBox}>
				<DecisionsButton
					openCount={level.decisions.open}
					expanded={decisionsOpen}
					onToggle={onDecisions}
				/>
			</span>
			{#if !narrow}{@render commentsToggle()}{/if}
		{/snippet}
	</PageHeader>
	<div class="panes">
		<section class="details" aria-label="Ticket details" style:--panel-width="{panelWidth}px">
			<!-- On a phone the name, or its editor, shares a row with the Comments
			     button. The progress sits in the same block as the name, so the
			     button centres against both. The button is one element in both
			     states, so focus on it stays when the editor closes. -->
			<div class="name-row" class:editing>
				<div class="name-block">
					{#if editing}
						<!-- The name stays a heading while it is edited, so the page's outline doesn't change under the reader. -->
						<h1 class="visually-hidden">{ticket.name}</h1>
						<TicketEditor {ticket} {onEdit} size="view" onClose={() => (editing = false)} />
					{:else}
						<div class="name-line">
							<h1
								tabindex="-1"
								aria-describedby={hasMeta ? `meta-${ticket.id}` : undefined}
								{@attach focusHeadingIfLost}
							>
								{ticket.name}
							</h1>
							<button
								type="button"
								class="edit"
								aria-label="Edit {ticket.id}"
								title="Edit name and dates"
								onclick={() => (editing = true)}
							>
								<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true">
									<path
										d="M11.3 1.7a1 1 0 0 1 1.4 0l1.6 1.6a1 1 0 0 1 0 1.4L5.9 13.1 2 14l.9-3.9 8.4-8.4z"
										fill="currentColor"
									/>
								</svg>
							</button>
						</div>
						{#if narrow && hasProgress}
							<div class="details-progress"><ProgressBar {progress} /></div>
						{/if}
					{/if}
				</div>
				<!-- On a phone the Comments button follows the name, the pencil and the
				     progress, in reading order. -->
				{#if narrow}{@render commentsToggle()}{/if}
			</div>
			{#if !editing}
				{#if hasMeta}
					<!-- The heading points here with aria-describedby, so a screen reader reads this line with the name. -->
					<p class="meta" id="meta-{ticket.id}">
						{#if ticket.schedule !== null}
							<DateRange schedule={ticket.schedule} />
							{#if isOverdue(ticket, today)}<strong class="overdue-label">Overdue</strong>{/if}
						{/if}
						{#if ticket.schedule !== null && subTicketCount > 0}{' · '}{/if}
						{#if subTicketCount > 0}
							<span>{subTicketCount} {subTicketCount === 1 ? 'sub-ticket' : 'sub-tickets'}</span>
						{/if}
					</p>
				{/if}
			{/if}
			<Description {ticket} {onEdit} folds={narrow} />
		</section>
		{#if !narrow}
			<PanelResizer
				width={panelWidth}
				min={panelWidthMin}
				max={panelWidthMax(windowWidth)}
				onResize={(width) => (widthChosen = panelWidthWithin(width, windowWidth))}
				onDone={() => savePanelWidth(panelWidth)}
			/>
		{/if}
		<div class="board-area">
			<Board {level} {today} {onEdit} {onOpen} {onCardDecisions} {onMore} />
		</div>
		{#if commentsOpen}
			<!-- The comments open in a sidebar over the board's right side, below
			     the header, so the Comments button stays in sight. -->
			<aside
				id="comments-panel"
				class="sidebar"
				aria-labelledby="comments-{ticket.id}"
				style:--sidebar-width="{sidebarWidth}px"
				bind:this={sidebar}
				{@attach focusIfLost}
				transition:fly={{ x: sidebarWidth, duration: motion(durationLong), easing }}
			>
				<Comments
					{ticket}
					pages={comments}
					count={commentCount}
					onMore={onMoreComments}
					text={commentDraft}
					onText={(typed) => (commentDraft = typed)}
					{onEdit}
					{onOpen}
					onClose={closeComments}
				/>
			</aside>
		{/if}
		{@render decisions()}
	</div>
</section>

<style>
	/* The view fills the window: the header, then the ticket's details in a
	   panel of their own on the left and the board in the rest. Each scrolls
	   on its own, so a long description never pushes the board off the screen. */
	.ticket-view {
		flex: 1;
		min-width: 0;
		min-height: 0;
		display: flex;
		flex-direction: column;
	}

	/* The sidebar is placed against this box. */
	.panes {
		position: relative;
		/* The sidebar slides in from past its right edge without widening the page. */
		overflow: clip;
		flex: 1;
		min-height: 0;
		display: flex;
	}

	.details {
		flex: none;
		width: var(--panel-width);
		box-sizing: border-box;
		padding: 20px 24px;
		/* The resizer beside it draws the line to the board. */
		overflow-y: auto;
	}

	.board-area {
		flex: 1;
		min-width: 0;
		min-height: 0;
		display: flex;
		padding: 16px 20px;
	}

	/* On a narrow screen the details sit above the board, and the page scrolls. */
	@media (max-width: 699px) {
		.panes {
			flex-direction: column;
		}

		/* On a phone the details are the top of the page, on white, as the
		   header is. */
		.details {
			width: auto;
			border-bottom: 1px solid #d8dee4;
			overflow-y: visible;
			background: #fff;
		}

		.board-area {
			padding: 12px;
		}
	}

	/* It only marks where the Decisions button is; the button lays out as if
	   the header held it. */
	.decisions-box {
		display: contents;
	}

	.comments-toggle {
		flex: none;
		display: flex;
		align-items: center;
		gap: 6px;
		min-height: 36px;
		padding: 6px 12px;
		border: 1px solid #d0d7de;
		border-radius: 6px;
		background: #ffffff;
		font: inherit;
		font-size: 14px;
		color: inherit;
		cursor: pointer;
	}

	/* The ticket's progress sits between the trail and the Comments button. */
	/* It gives way first when the header is short of room, so the trail keeps
	   to one line. */
	.header-progress {
		flex: 0 1 240px;
		min-width: 120px;
		display: flex;
	}

	/* The name or its editor, with the progress under it, takes the row; the
	   Comments button keeps its size beside it. */
	.name-block {
		flex: 1;
		min-width: 0;
	}

	.name-line {
		display: flex;
		align-items: center;
		gap: 6px;
	}

	.details-progress {
		display: flex;
		padding: 0 8px;
	}

	/* On a phone it is a 44px icon button beside the name. */
	.comments-toggle.narrow {
		min-width: 44px;
		min-height: 44px;
		justify-content: center;
		gap: 4px;
		padding: 0 8px;
		margin-left: auto;
	}

	.comments-toggle:hover,
	.comments-toggle[aria-expanded='true'] {
		background: #eaeef2;
	}

	.count {
		color: #59636e;
	}

	/* It lies over the board's right side, under the header; the board keeps
	   its width. */
	.sidebar {
		position: absolute;
		top: 0;
		right: 0;
		bottom: 0;
		z-index: 20;
		box-sizing: border-box;
		width: min(var(--sidebar-width), 100%);
		border-left: 1px solid #d8dee4;
		background: #fff;
		box-shadow: -8px 0 24px rgb(31 35 40 / 0.12);
	}

	/* On a phone the page scrolls as a whole, so the sidebar takes the screen.
	   It comes after the rule above, which it overrides. */
	@media (max-width: 699px) {
		.sidebar {
			position: fixed;
			top: 0;
			bottom: auto;
			width: 100vw;
			/* The visible height, which on phones excludes the browser's toolbars. */
			height: 100dvh;
		}
	}

	/* The name and the meta line sit inside the padding their fields have
	   when they are edited, so nothing moves when the pencil opens them. */
	h1 {
		margin: 6px 0;
		padding: 2px 8px;
		font-size: 1.2rem;
		overflow-wrap: anywhere;
	}

	/* The name takes focus when the view opens with focus nowhere, so a
	   screen reader starts there; it is not a control, so it shows no ring. */
	h1:focus {
		outline: none;
	}

	.meta {
		display: flex;
		gap: 8px;
		align-items: baseline;
		margin: 0 0 8px;
		padding: 2px 8px;
		font-size: 0.85rem;
		color: #59636e;
	}

	.overdue-label {
		color: #cf222e;
	}

	/* The pencil shows only while the ticket is hovered or it has focus. */
	.edit {
		display: flex;
		padding: 3px;
		border: none;
		border-radius: 4px;
		background: none;
		color: #59636e;
		cursor: pointer;
		opacity: 0;
		transition:
			opacity var(--duration-short) var(--easing),
			background-color var(--duration-short) var(--easing);
	}

	/* The name block and, on a phone, the Comments button share the row. */
	.name-row {
		display: flex;
		align-items: center;
		gap: 6px;
	}

	/* The space under the progress sits outside the block, so the button
	   centres on the name and the progress alone. */
	.name-row:has(.details-progress) {
		margin-bottom: 8px;
	}

	/* The open editor is tall, so the Comments button stays at its top. */
	.name-row.editing {
		align-items: flex-start;
	}

	.details:hover .edit,
	.edit:focus-visible {
		opacity: 1;
	}

	/* A touch screen has no hover, so the pencil always shows there. */
	@media (hover: none) {
		.edit {
			opacity: 1;
		}
	}

	/* On a phone the pencil is a 44px target, like the button beside it. */
	@media (max-width: 699px) {
		.edit {
			min-width: 44px;
			min-height: 44px;
			align-items: center;
			justify-content: center;
		}
	}

	.edit:hover {
		background: #eceef1;
	}
</style>
