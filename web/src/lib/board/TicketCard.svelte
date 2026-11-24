<script lang="ts">
	import type { IsoDate, Ticket } from '../types';
	import { isOverdue } from '../types';
	import { childrenOf } from '../tickets';
	import DateRange from './DateRange.svelte';
	import type { OnEdit } from './edits';
	import ProgressBar from './ProgressBar.svelte';
	import TicketEditor from './TicketEditor.svelte';

	interface Props {
		ticket: Ticket;
		// Whether the card is selected, to move with the others.
		selected: boolean;
		// The whole board, at every level, to count the sub-tickets.
		board: Ticket[];
		// How many comments the ticket has of its own, not counting its sub-tickets'.
		commentCount: number;
		today: IsoDate;
		onEdit: OnEdit;
		// Alt and an arrow key on the grip asks to move the card.
		onMoveKey: (event: KeyboardEvent) => void;
		// Clicking the name opens the ticket's own board of sub-tickets.
		onOpen: (id: string) => void;
	}

	let { ticket, selected, board, commentCount, today, onEdit, onMoveKey, onOpen }: Props = $props();

	const subTickets = $derived(childrenOf(board, ticket.id));

	const overdue = $derived(isOverdue(ticket, today));
	const commentWord = $derived(commentCount === 1 ? 'comment' : 'comments');

	let editing = $state(false);
</script>

<article
	class="ticket"
	class:overdue
	class:selected
	aria-label="{ticket.id} {ticket.name}{selected ? ', selected' : ''}"
>
	<!-- A press anywhere on the controls, gaps included, never lifts the card. -->
	<div class="actions" data-no-lift>
		<button
			type="button"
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
		<button
			type="button"
			class="remove"
			aria-label="Remove {ticket.id}"
			title="Remove this ticket"
			onclick={() => onEdit({ kind: 'removeTicket', ticketId: ticket.id })}
		>
			<svg viewBox="0 0 16 16" width="14" height="14" aria-hidden="true">
				<path
					d="M6 2h4l.5 1H13v1.5H3V3h2.5L6 2zm-2 3.5h8l-.6 8a1 1 0 0 1-1 .9H5.6a1 1 0 0 1-1-.9l-.6-8z"
					fill="currentColor"
				/>
			</svg>
		</button>
	</div>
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
	</div>
	{#if editing}
		<TicketEditor {ticket} {onEdit} size="card" onClose={() => (editing = false)} />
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
	{#if subTickets.length > 0 || commentCount > 0}
		<div class="meta">
			{#if subTickets.length > 0}
				<ProgressBar {subTickets} />
			{/if}
			{#if commentCount > 0}
				<span class="comment-count" title="{commentCount} {commentWord}">
					<svg viewBox="0 0 16 16" width="13" height="13" aria-hidden="true">
						<path
							d="M2.5 3.5h11v7h-6l-3 2.5v-2.5h-2z"
							fill="none"
							stroke="currentColor"
							stroke-width="1.5"
							stroke-linejoin="round"
						/>
					</svg>
					{commentCount}<span class="visually-hidden">{` ${commentWord}`}</span>
				</span>
			{/if}
		</div>
	{/if}
</article>

<style>
	.ticket {
		background: #fff;
		/* Only an overdue card shows its border. */
		border: 1px solid transparent;
		border-radius: 6px;
		padding: 10px 12px;
		transition: border-color var(--duration-long) var(--easing);
	}

	.ticket.overdue {
		border-color: #cf222e;
	}

	/* A selected card is outlined, so it can be told apart from an overdue one.
	   The outline is drawn inside the card, just within its border: the column
	   scrolls on its own and clips what reaches past a card, and the next card
	   would cover the outline's bottom. An overdue card's red border stays. */
	.ticket.selected {
		outline: 2px solid #0969da;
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
		color: #59636e;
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
		color: #59636e;
	}

	.meta {
		display: flex;
		align-items: center;
		gap: 10px;
		font-size: 12px;
		color: #59636e;
	}

	.comment-count {
		display: flex;
		align-items: center;
		gap: 4px;
		flex: none;
	}

	.overdue-label {
		color: #cf222e;
		margin-left: 6px;
	}

	.ticket {
		position: relative;
	}

	/* The pencil and the trash icon show at the top right only while the card
	   is hovered or one of them has focus. They sit where the ID is, so the ID
	   steps aside while they show (unless the ID itself has keyboard focus),
	   and their white covers what is under them; the card still drags from
	   anywhere. They sit above the ID: a faded ID is a layer of its own, which
	   would otherwise lie on top of them and take their clicks. They keep clear
	   of the card's right edge, where a scrolling column's scrollbar lies over
	   the card and takes the pointer. */
	.actions {
		position: absolute;
		z-index: 1;
		top: 0;
		right: 14px;
		display: flex;
		gap: 2px;
		padding-left: 4px;
		border-radius: 6px;
		background: #fff;
		opacity: 0;
		transition: opacity var(--duration-short) var(--easing);
	}

	.ticket:hover .actions,
	.actions:focus-within {
		opacity: 1;
	}

	@media (hover: hover) {
		.ticket:is(:hover, :has(.actions:focus-within)) .id:not(:focus-visible) {
			opacity: 0;
		}
	}

	/* Each is a square 32px target with its icon in the middle. It stays
	   square, as a browser leaves a rounded corner out of what the pointer can
	   reach; the rounded background is drawn behind the icon instead. */
	.actions button {
		position: relative;
		display: flex;
		align-items: center;
		justify-content: center;
		width: 32px;
		height: 32px;
		padding: 0;
		border: none;
		background: none;
		color: #59636e;
		cursor: pointer;
		transition: color var(--duration-short) var(--easing);
	}

	.actions button::before {
		content: '';
		position: absolute;
		inset: 0;
		z-index: -1;
		border-radius: 6px;
		transition: background-color var(--duration-short) var(--easing);
	}

	/* The one under the pointer or with focus shows it: grey for the pencil,
	   red for the trash. */
	.actions button:is(:hover, :focus-visible)::before {
		background: #eceef1;
	}

	.remove:is(:hover, :focus-visible) {
		color: #cf222e;
	}

	.remove:is(:hover, :focus-visible)::before {
		background: #ffebe9;
	}

	/* A touch screen has no hover, so the controls always show there, as 44px
	   targets, and the ID and the name make room for them. */
	@media (hover: none) {
		.actions {
			opacity: 1;
			background: none;
		}

		.actions button {
			width: 44px;
			height: 44px;
		}

		.heading {
			min-height: 40px;
			padding-right: 96px;
		}
	}
</style>
