<script lang="ts">
	import type { IsoDate } from '../types';
	import { isOverdue } from '../types';
	import { stageTotal, ticketTints } from './stages';
	import type { ShownCard } from './level';
	import ColourPicker from './ColourPicker.svelte';
	import DateRange from './DateRange.svelte';
	import type { OnEdit } from './edits';
	import ProgressBar from './ProgressBar.svelte';
	import TicketEditor from './TicketEditor.svelte';

	interface Props {
		// The card, with the tickets below it by stage and the comments on it and
		// on every ticket below it.
		ticket: ShownCard;
		// Whether the card is selected, to move with the others.
		selected: boolean;
		today: IsoDate;
		onEdit: OnEdit;
		// Alt and an arrow key on the grip asks to move the card.
		onMoveKey: (event: KeyboardEvent) => void;
		// Clicking the name opens the ticket's own board of sub-tickets.
		onOpen: (id: string) => void;
		// "Waiting on a decision" asks the page to open the decisions pane on
		// this card's ticket.
		onCardDecisions: (ticket: ShownCard) => void;
	}

	let { ticket, selected, today, onEdit, onMoveKey, onOpen, onCardDecisions }: Props = $props();

	const subTicketCount = $derived(stageTotal(ticket.progress));

	const overdue = $derived(isOverdue(ticket, today));
	const shades = $derived(ticket.colour === null ? null : ticketTints[ticket.colour]);
	const commentWord = $derived(ticket.commentCount === 1 ? 'comment' : 'comments');

	let editing = $state(false);
</script>

<article
	class="ticket"
	class:overdue
	class:selected
	aria-label="{ticket.id} {ticket.name}{selected ? ', selected' : ''}"
	style:--card-tint={shades?.tint}
	style:--card-border={shades?.border}
>
	<!-- The name and the ID share a row; while the name and dates are edited
	     the row keeps the ID alone. The ID is one element in both, so focus on
	     it stays when the editor closes. -->
	<div class="heading">
		{#if !editing}
			<h3>
				<button type="button" class="name" onclick={() => onOpen(ticket.id)}>{ticket.name}</button>
			</h3>
		{/if}
		<!-- The ID is the keyboard grip: focus it and press Alt with the arrow keys. The card drags from anywhere that isn't a control. -->
		<button
			type="button"
			class="id"
			data-move-handle
			onkeydown={onMoveKey}
			aria-label="Move {ticket.id}"
			title="Drag to move, Alt and the arrow keys to move, Space to select">{ticket.id}</button
		>
		<!-- The pencil comes after the ID, in a room of its own, so it never
		     covers the ID. A press on it never lifts the card. -->
		{#if !editing}
			<button
				type="button"
				class="edit"
				data-no-lift
				aria-label="Edit {ticket.id}"
				title="Edit name, dates and colour"
				onclick={() => (editing = true)}
			>
				<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true">
					<path
						d="M11.3 1.7a1 1 0 0 1 1.4 0l1.6 1.6a1 1 0 0 1 0 1.4L5.9 13.1 2 14l.9-3.9 8.4-8.4z"
						fill="currentColor"
					/>
				</svg>
			</button>
		{/if}
	</div>
	{#if editing}
		<!-- A card has no details to hold the colour row, so its edit has it. A
		     colour is sent as it is picked, so Escape undoes only the name and
		     dates. -->
		<TicketEditor {ticket} {onEdit} size="card" onClose={() => (editing = false)}>
			{#snippet belowDates()}
				<ColourPicker {ticket} {onEdit} />
			{/snippet}
		</TicketEditor>
	{:else}
		<!-- A card shows only what it has: dates once scheduled, progress once it
		     has sub-tickets. -->
		{#if ticket.schedule !== null}
			<p class="schedule">
				<DateRange schedule={ticket.schedule} />
				{#if overdue}<strong class="overdue-label">Overdue</strong>{/if}
			</p>
		{/if}
	{/if}
	<!-- It shows while an open decision waits on this ticket or any ticket below it. -->
	{#if ticket.openDecisions > 0}
		<!-- Its name starts with what it shows and adds the ticket, so each card's
		     line is told apart by a screen reader. -->
		<button
			type="button"
			class="waiting"
			aria-label="Waiting on a decision: {ticket.id}"
			data-no-lift
			data-opens-sidebar
			onclick={() => onCardDecisions(ticket)}>Waiting on a decision</button
		>
	{/if}
	{#if subTicketCount > 0 || ticket.commentCount > 0}
		<div class="meta">
			{#if subTicketCount > 0}
				<ProgressBar progress={ticket.progress} />
			{/if}
			{#if ticket.commentCount > 0}
				<span class="comment-count" title="{ticket.commentCount} {commentWord}">
					<svg viewBox="0 0 16 16" width="13" height="13" aria-hidden="true">
						<path
							d="M2.5 3.5h11v7h-6l-3 2.5v-2.5h-2z"
							fill="none"
							stroke="currentColor"
							stroke-width="1.5"
							stroke-linejoin="round"
						/>
					</svg>
					{ticket.commentCount}<span class="visually-hidden">{` ${commentWord}`}</span>
				</span>
			{/if}
		</div>
	{/if}
</article>

<style>
	/* The decision line's border is the orange of the header's open count, so
	   the two read as the same signal; the tint tests check it on every tint. */
	.waiting {
		display: inline-flex;
		align-items: center;
		margin-top: 6px;
		padding: 2px 8px;
		border: 1px solid var(--waiting);
		border-radius: 10px;
		background: #fff1e5;
		font: inherit;
		font-size: 12px;
		color: #8a3a00;
		cursor: pointer;
	}

	.waiting:hover {
		background: #ffe2cc;
	}

	/* A coloured ticket's card takes its tint, and a border one shade darker
	   so it stands apart from the grey column; an overdue card's red border
	   goes over that. Any other card is white, with a border only when
	   overdue. */
	.ticket {
		background: var(--card-tint, #fff);
		border: 1px solid var(--card-border, transparent);
		border-radius: 6px;
		padding: 10px 12px;
		transition: border-color var(--duration-long) var(--easing);
	}

	.ticket.overdue {
		border-color: var(--danger);
	}

	/* A selected card is outlined, so it can be told apart from an overdue one.
	   The outline is drawn inside the card, just within its border: the card's
	   row and the column, which scrolls on its own, clip what reaches past a
	   card, and the next card would cover the outline's bottom. An overdue
	   card's red border stays. */
	.ticket.selected {
		outline: 2px solid var(--link);
		outline-offset: -3px;
	}

	.id {
		flex: none;
		margin: 0;
		padding: 0;
		background: none;
		border: none;
		font: inherit;
		font-size: 0.8rem;
		color: var(--text-muted);
		cursor: grab;
	}

	/* The ID sits beside the name, at its first line. */
	.heading {
		display: flex;
		align-items: first baseline;
		gap: 8px;
		margin: 0 0 6px;
	}

	h3 {
		flex: 1;
		min-width: 0;
		margin: 0;
		font-size: 0.95rem;
		overflow-wrap: anywhere;
	}

	/* A block, so its baseline is its first line, not its last as an inline
	   button's is, and a long name keeps the ID beside its first line. */
	.name {
		display: block;
		padding: 0;
		background: none;
		border: none;
		font: inherit;
		color: inherit;
		text-align: left;
		cursor: pointer;
	}

	.name:hover {
		text-decoration: underline;
	}

	.schedule {
		margin: 0 0 6px;
		font-size: 0.85rem;
		color: var(--text-muted);
	}

	.meta {
		display: flex;
		align-items: center;
		gap: 10px;
		font-size: 12px;
		color: var(--text-muted);
	}

	.comment-count {
		display: flex;
		align-items: center;
		gap: 4px;
		flex: none;
	}

	.overdue-label {
		color: var(--danger);
		margin-left: 6px;
	}

	/* The pencil shows only while the card is hovered or it has focus. Its
	   room is kept while it is hidden, so nothing moves when it shows. It is a
	   square 32px target whose top and bottom reach into the card's padding,
	   so the row is no taller for it. It stays square, as a browser leaves a
	   rounded corner out of what the pointer can reach; the rounded
	   background is drawn behind the icon instead, within the button's own
	   layer. It keeps clear of the card's right edge, where a scrolling
	   column's scrollbar lies over the card and takes the pointer. */
	.edit {
		position: relative;
		isolation: isolate;
		flex: none;
		align-self: flex-start;
		display: flex;
		align-items: center;
		justify-content: center;
		width: 32px;
		height: 32px;
		margin: -7px 2px -7px -4px;
		padding: 0;
		border: none;
		background: none;
		color: var(--text-muted);
		cursor: pointer;
		opacity: 0;
		transition: opacity var(--duration-short) var(--easing);
	}

	.edit::before {
		content: '';
		position: absolute;
		inset: 0;
		z-index: -1;
		border-radius: 6px;
		transition: background-color var(--duration-short) var(--easing);
	}

	.ticket:hover .edit,
	.edit:focus-visible {
		opacity: 1;
	}

	.edit:is(:hover, :focus-visible)::before {
		background: #eceef1;
	}

	/* A touch screen has no hover, so the pencil always shows there, as a
	   44px target. */
	@media (hover: none) {
		.edit {
			width: 44px;
			height: 44px;
			margin: -10px 2px 0 -4px;
			opacity: 1;
		}

		/* It is a finger's target, as the card's other buttons are. */
		.waiting {
			min-height: 44px;
		}
	}
</style>
