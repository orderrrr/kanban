<script lang="ts">
	import type { Snippet } from 'svelte';
	import type { Column, IsoDate, Ticket } from '../types';
	import type { CommentPages } from './comment-pages';
	import { commentsSidebarId } from './comment-pages';
	import { closeKeepingFocus } from './overlay-keys';
	import { isOverdue } from '../types';
	import type { ShownCard, TicketLevelState } from './level';
	import { columnCounts } from './level';
	import { stageTotal } from './stages';
	import Board from './Board.svelte';
	import Comments from './Comments.svelte';
	import DateRange from './DateRange.svelte';
	import DecisionsButton from './DecisionsButton.svelte';
	import ColourPicker from './ColourPicker.svelte';
	import CommentsButton from './CommentsButton.svelte';
	import PageHeader from './PageHeader.svelte';
	import { MediaQuery } from 'svelte/reactivity';
	import { phoneQuery, stackedQuery } from './layout';
	import PanelResizer from './PanelResizer.svelte';
	import ProgressBar from './ProgressBar.svelte';
	import RemoveButton from './RemoveButton.svelte';
	import { panelWidthMax, panelWidthMin, panelWidthWithin } from './panel-width';
	import { readPanelWidth, savePanelWidth } from './view-settings';
	import Description from './Description.svelte';
	import type { OnEdit } from './edits';
	import TicketEditor from './TicketEditor.svelte';

	interface Props {
		// The level under the ticket: its trail, the ticket and its sub-tickets.
		level: TicketLevelState;
		// Whether the board is live, for the header.
		live: boolean;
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
		// It is the page's Search button, which every view's header shows.
		search: Snippet;
		// It is the comment a search opened, for the sidebar to show, or null;
		// the sidebar reports once it has shown it.
		markedComment: string | null;
		onMarkDone: () => void;
	}

	let {
		level,
		live,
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
		onMoreComments,
		search,
		markedComment,
		onMarkDone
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
	// Below 1000px the details sit above the board, and the page scrolls.
	const stacked = new MediaQuery(stackedQuery);
	// This is the width the operator chose for the details panel, kept in this browser.
	let widthChosen = $state(readPanelWidth());
	const panelWidth = $derived(panelWidthWithin(widthChosen, windowWidth));

	// Whether the line under the name has anything to say.
	const hasMeta = $derived(ticket.schedule !== null || subTicketCount > 0);

	// The tickets above this one, from the top level down.
	const above = $derived(level.trail.slice(0, -1));

	let editing = $state(false);
	// What is typed in the sidebar's box and not sent yet, kept while the
	// sidebar is closed.
	let commentDraft = $state('');

	// The comments on this ticket and on every ticket below it, as the level
	// counts them.
	const commentCount = $derived(level.parentCommentCount);

	// When the view opens with focus nowhere (the link or button that opened
	// it went with the old view), focus goes to the ticket's name, so a
	// keyboard or screen reader user carries on from the top of the ticket.
	function focusHeadingIfLost(heading: HTMLElement): void {
		if (document.activeElement !== document.body) return;
		heading.focus();
	}
</script>

<svelte:window bind:innerWidth={windowWidth} />

<section class="ticket-view" aria-label={ticket.id}>
	<PageHeader steps={above} current={ticket} {live}>
		{#snippet actions()}
			{#if !narrow && hasProgress}
				<!-- Named for its ticket, as the cards' bars are named by their cards. -->
				<div class="header-progress" role="group" aria-label="Progress of {ticket.name}">
					<ProgressBar {progress} />
				</div>
			{/if}
			{@render search()}
			<span class="decisions-box">
				<DecisionsButton
					openCount={level.decisions.open}
					expanded={decisionsOpen}
					onToggle={onDecisions}
				/>
			</span>
			<CommentsButton
				count={commentCount}
				expanded={commentsOpen}
				onToggle={() =>
					commentsOpen
						? void closeKeepingFocus(commentsSidebarId, () => onComments(false))
						: onComments(true)}
			/>
		{/snippet}
	</PageHeader>
	<div class="panes">
		<section class="details" aria-label="Ticket details" style:--panel-width="{panelWidth}px">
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
			<!-- The colour sits under the name, as the mockup has it, inset to line
			     up with the boxes of the description and the open editor. -->
			<div class="colour-row"><ColourPicker {ticket} {onEdit} /></div>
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
			<Description {ticket} {onEdit} folds={stacked.current} />
			<!-- The Remove button sits at the end of the details, away from the controls used most. -->
			<p class="remove-line"><RemoveButton ticketId={ticket.id} {onEdit} /></p>
		</section>
		{#if !stacked.current}
			<PanelResizer
				width={panelWidth}
				min={panelWidthMin}
				max={panelWidthMax(windowWidth)}
				onResize={(width) => (widthChosen = panelWidthWithin(width, windowWidth))}
				onDone={() => savePanelWidth(panelWidth)}
			/>
		{/if}
		<div class="board-area">
			<Board
				{level}
				{today}
				{onEdit}
				{onOpen}
				{onCardDecisions}
				{onMore}
				pageScrolls={stacked.current}
			/>
		</div>
		{#if commentsOpen}
			<Comments
				{ticket}
				pages={comments}
				count={commentCount}
				onMore={onMoreComments}
				marked={markedComment}
				{onMarkDone}
				text={commentDraft}
				onText={(typed) => (commentDraft = typed)}
				{onEdit}
				onClose={() => onComments(false)}
			/>
		{/if}
		{@render decisions()}
	</div>
</section>

<style>
	.colour-row {
		padding: 0 8px;
	}

	/* From 1000px the view fills the window: the header, then the ticket's
	   details in a panel of their own on the left and the board in the rest.
	   Each scrolls on its own, so a long description never pushes the board
	   off the screen. */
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

	/* Below 1000px (`stackedQuery`) the details sit above the board, and the
	   page scrolls as a whole (`+page.svelte`). The details are the top of the
	   page, on white, as the header is. The sidebars hold to the window, as
	   the box they lie in is as tall as the page. */
	@media (max-width: 999px) {
		.panes {
			flex-direction: column;
			--sidebar-position: fixed;
		}

		.details {
			width: auto;
			border-bottom: 1px solid var(--line);
			overflow-y: visible;
			background: #fff;
		}
	}

	@media (max-width: 699px) {
		.board-area {
			padding: 12px;
		}
	}

	/* It only marks where the Decisions button is; the button lays out as if
	   the header held it. */
	.decisions-box {
		display: contents;
	}

	/* The ticket's progress sits between the trail and the header buttons. */
	/* It gives way first when the header is short of room, so the trail keeps
	   to one line. */
	.header-progress {
		flex: 0 1 240px;
		min-width: 120px;
		display: flex;
	}

	.name-line {
		display: flex;
		align-items: center;
		gap: 6px;
	}

	/* The progress under the name keeps a space below it. */
	.details-progress {
		display: flex;
		margin-bottom: 8px;
		padding: 0 8px;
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
		color: var(--text-muted);
	}

	.overdue-label {
		color: var(--danger);
	}

	/* It lines up with the description's Edit button above it. */
	.remove-line {
		margin: 24px 0 0;
		padding: 0 8px;
	}

	/* The pencil shows only while the ticket is hovered or it has focus. */
	.edit {
		display: flex;
		padding: 3px;
		border: none;
		border-radius: 4px;
		background: none;
		color: var(--text-muted);
		cursor: pointer;
		opacity: 0;
		transition:
			opacity var(--duration-short) var(--easing),
			background-color var(--duration-short) var(--easing);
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
