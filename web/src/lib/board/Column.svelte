<script lang="ts">
	import { untrack } from 'svelte';
	import { whenShown } from './when-shown';
	import { flip } from 'svelte/animate';
	import { fade } from 'svelte/transition';
	import type { Column as ColumnName, IsoDate } from '../types';
	import type { ShownCard } from './level';
	import type { OnEdit } from './edits';
	import { durationLong, easing, motion } from '../motion';
	import { grabbable } from './lift';
	import NewTicketLine from './NewTicketLine.svelte';
	import StatusBox from './StatusBox.svelte';
	import TicketCard from './TicketCard.svelte';

	interface Props {
		column: ColumnName;
		title: string;
		// The cards shown here: every loaded card except one being carried.
		tickets: ShownCard[];
		// How many tickets the column holds, loaded or not, and whether some
		// are still to load.
		count: number;
		more: boolean;
		// Asks for the column's next page, when it has more to load.
		onMore: () => void;
		// The ticket this board is under, or null at the top level.
		parent: string | null;
		// Where a gap opens for the carried ticket, and how tall, or null when
		// nothing is carried here.
		gap: { index: number; height: number } | null;
		// The cards just dropped and glided into place: they appear at once, so
		// they don't fade in under the card that glided there.
		landed: string[];
		// The selected tickets' IDs, and a way to add a card or take it out.
		selected: string[];
		onToggle: (ticket: ShownCard) => void;
		today: IsoDate;
		onEdit: OnEdit;
		onPress: (event: PointerEvent, ticket: ShownCard) => void;
		onMoveKey: (event: KeyboardEvent, ticket: ShownCard) => void;
		onOpen: (id: string) => void;
		// A card's "Waiting on a decision" asks the page to open the decisions
		// pane on that card's ticket.
		onCardDecisions: (ticket: ShownCard) => void;
		// On a narrow screen the stage tab names the column, so its own heading
		// is kept for a screen reader only.
		headingHidden: boolean;
		// Whether the column ends with the line that adds a ticket to Backlog.
		newTicketLine: boolean;
		// Whether the page scrolls as a whole, so the list does not scroll on
		// its own and a card shows only when the window reaches it.
		pageScrolls: boolean;
	}

	let {
		column,
		title,
		tickets,
		count,
		more,
		onMore,
		parent,
		gap,
		landed,
		selected,
		onToggle,
		today,
		onEdit,
		onPress,
		onMoveKey,
		onOpen,
		onCardDecisions,
		headingHidden,
		newTicketLine,
		pageScrolls
	}: Props = $props();

	// The gap where the carried card would land, as a row of the list. Its key
	// can't be a ticket's, since IDs are TL- and a number.
	interface Gap {
		gapHeight: number;
	}
	const gapKey = 'gap';

	// The cards, with the gap. Card rows are the tickets themselves, so a card
	// only renders again when its ticket changes, not on every pointer move.
	const rows = $derived.by((): (ShownCard | Gap)[] => {
		if (gap === null) return tickets;
		return [...tickets.slice(0, gap.index), { gapHeight: gap.height }, ...tickets.slice(gap.index)];
	});

	function isGap(row: ShownCard | Gap): row is Gap {
		return 'gapHeight' in row;
	}

	let list = $state<HTMLUListElement | null>(null);

	// When the tenth card from the end scrolls into view, the column asks for
	// its next page; with each new page it watches the new tenth from the end.
	// Into view means within the column's own list, or within the window
	// where the page scrolls, as the list then shows every card.
	$effect(() => {
		if (!more || list === null) return;
		// Found by ID, so a card still fading out of the list never counts.
		const card = tickets.at(-10) ?? tickets[0];
		if (card === undefined) return;
		const watched = list.querySelector(`:scope > [data-ticket="${card.id}"]:not([inert])`);
		if (watched === null) return;
		return whenShown(watched, pageScrolls ? null : list, onMore);
	});

	// When a card or the gap leaves the list, the list takes its new, shorter
	// height at once, but the cards below glide up from where they were; the
	// list scrolls, so it cut the lowest card off until they settled. So while
	// they glide, the list keeps at least the height it had before the change.
	// The glides start a frame or two after the change, so the hold lasts
	// `glideStartMargin` longer than a glide. This runs before the list is drawn
	// again, to measure the old height. `rows` is a new array on every pointer
	// move of a carry, so it follows `shape`, which changes only when a row
	// comes, goes or moves.
	const glideStartMargin = 50;
	const shape = $derived(
		rows.map((row) => (isGap(row) ? `gap ${row.gapHeight}` : row.id)).join(' ')
	);
	$effect.pre(() => {
		void shape; // Runs again on each change of the rows' shape.
		const element = untrack(() => list);
		if (element === null) return;
		const glide = motion(durationLong);
		// With motion turned off mid-hold, the hold ends at once.
		if (glide === 0) {
			element.style.removeProperty('min-height');
			return;
		}
		element.style.minHeight = `${element.offsetHeight}px`;
		const timer = setTimeout(
			() => element.style.removeProperty('min-height'),
			glide + glideStartMargin
		);
		return () => clearTimeout(timer);
	});

	function grabbableFor(ticket: ShownCard): (element: HTMLElement) => () => void {
		return grabbable((event) => onPress(event, ticket));
	}
</script>

<section class="column" aria-label={title} data-column={column}>
	<div class="header" class:visually-hidden={headingHidden}>
		<h2><StatusBox status={column} />{title}</h2>
		<!-- Seen as a bare number; read out with its noun. -->
		<p class="count">
			<span aria-hidden="true">{count}</span>
			<span class="visually-hidden">{count} {count === 1 ? 'ticket' : 'tickets'}</span>
		</p>
	</div>
	<!-- A column with no cards to show and none to load says so; a carried
	     card's gap counts as one. -->
	{#if rows.length === 0 && !more}
		<p class="empty" in:fade={{ duration: motion(durationLong), easing }}>No tickets</p>
	{/if}
	<ul bind:this={list}>
		{#each rows as row (isGap(row) ? gapKey : row.id)}
			{@const ticket = isGap(row) ? null : row}
			<!-- One kind of row, so every card and the gap glide (`flip`) and fade
			     in and out as one list. Rows fade rather than fold: a row arrives at
			     full height, and a leaving one is taken out of the flow at once, so
			     the carried card and the gap swap places without the column
			     changing height. The gap goes at once, so it never shows over the
			     card that takes its place. -->
			<li
				class:gap={ticket === null}
				style:height={isGap(row) ? `${row.gapHeight}px` : null}
				data-ticket={ticket?.id}
				data-gap={ticket === null ? '' : undefined}
				{@attach ticket !== null && grabbableFor(ticket)}
				onclickcapture={(event) => {
					// Cmd- or Ctrl-click adds the card to the selection or takes it out,
					// instead of whatever the click would have done.
					if (ticket === null || !(event.metaKey || event.ctrlKey)) return;
					// Clicks inside the open name and dates editor are the editor's.
					if (event.target instanceof Element && event.target.closest('form') !== null) return;
					event.preventDefault();
					event.stopPropagation();
					onToggle(ticket);
				}}
				animate:flip={{ duration: motion(durationLong), easing }}
				in:fade={{
					duration: ticket !== null && landed.includes(ticket.id) ? 0 : motion(durationLong),
					easing
				}}
				out:fade={{ duration: ticket === null ? 0 : motion(durationLong), easing }}
			>
				{#if ticket === null}
					<span class="visually-hidden">Drop here</span>
				{:else}
					<TicketCard
						{ticket}
						selected={selected.includes(ticket.id)}
						{today}
						{onEdit}
						onMoveKey={(event) => onMoveKey(event, ticket)}
						{onOpen}
						{onCardDecisions}
					/>
				{/if}
			</li>
		{/each}
	</ul>
	{#if newTicketLine}
		<NewTicketLine {parent} {onEdit} />
	{/if}
</section>

<style>
	/* Its fade-in matches the cards', so it never shows over a card still
	   fading out. */
	.empty {
		margin: 0;
		padding: 8px 2px 0;
		font-size: 13px;
		color: var(--text-muted);
	}

	/* A column is as high as the board, and its cards scroll inside it, so the
	   header and the new-ticket line stay in sight. */
	.column {
		display: flex;
		flex-direction: column;
		min-height: 200px;
		background: #eceef1;
		padding: 12px;
		box-sizing: border-box;
	}

	/* The heading reads: the stage's box, its name, and how many are in it. */
	.header {
		display: flex;
		align-items: center;
		gap: 8px;
		margin-bottom: 12px;
	}

	h2 {
		display: flex;
		align-items: center;
		gap: 8px;
		font-size: 1rem;
		margin: 0;
	}

	.count {
		margin: 0 0 0 auto;
		color: var(--text-muted);
		font-size: 0.85rem;
	}

	/* The list takes only the room its cards need, so the new-ticket line
	   follows the last card; when the cards need more than the column has,
	   the list scrolls. */
	/* The cards are spaced by the list's gap rather than their own margins:
	   a card fading out is taken out of the flow, so nothing jumps when it
	   goes. The list keeps 8px clear below it, so a card cut off as the list
	   scrolls ends clearly above the new-ticket line rather than seeming to
	   go under it. */
	ul {
		/* The list is positioned, so the visually hidden text in its rows lies
		   inside the list and scrolls with it. Without this, a row far down
		   the list would make the board scroll up and down. */
		position: relative;
		flex: 0 1 auto;
		min-height: 0;
		overflow-y: auto;
		/* Cards glide up and down only; a glide cut short can lean a card
		   sideways for a moment, which must not bring a sideways scroll bar. */
		overflow-x: hidden;
		display: flex;
		flex-direction: column;
		gap: 10px;
		list-style: none;
		margin: 0 0 8px;
		padding: 0;
	}

	li {
		/* A card may shrink below its content's width, so it never spills out
		   of its column. */
		min-width: 0;
		/* Each row keeps its own height; only the list scrolls. */
		flex: none;
		/* A row out of sight is not laid out or painted, so a read of a deep
		   column draws only the rows in sight. Until a row is first drawn it
		   takes the height of a card with a one-line name (64px in Chromium,
		   66px in Zen); after that, the height it last had. It also clips
		   whatever a row draws past its edges, so a card's outlines, focus
		   rings and shadows must stay inside the card. */
		content-visibility: auto;
		contain-intrinsic-block-size: auto 64px;
	}

	/* The border is inside the carried card's height, so the gap is exactly
	   as tall as the card and nothing below moves when it opens. */
	.gap {
		box-sizing: border-box;
		border: 1px dashed #59636e;
		border-radius: 6px;
	}
</style>
