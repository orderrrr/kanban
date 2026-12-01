<!-- The ticket's colour, chosen in its details or a card's edit: None or one of the six, each
	a swatch in its tint. A choice is sent at once; once no later choice
	waits, the ticket the board answers with says which is checked, so a
	refused change shows the colour it still has. -->
<script lang="ts">
	import type { Ticket, TicketColour } from '../types';
	import { ticketColours } from '../types';
	import type { OnEdit } from './edits';
	import { ticketTints } from './stages';

	interface Props {
		ticket: Pick<Ticket, 'id' | 'colour'>;
		onEdit: OnEdit;
	}

	let { ticket, onEdit }: Props = $props();

	// None comes first, as the way back from a colour.
	const choices: (TicketColour | null)[] = [null, ...ticketColours];

	// It is the checked choice: the ticket's colour, which a click moves at
	// once and a refused change puts back.
	let chosen = $derived(ticket.colour);

	function nameOf(colour: TicketColour | null): string {
		if (colour === null) return 'None';
		return colour.charAt(0).toUpperCase() + colour.slice(1);
	}

	// At most one change is under way. The arrow keys move the check one
	// colour at a time, so a choice made meanwhile waits, and only the last
	// one is sent after it: the answers then come in the order asked.
	let sending = false;
	let waiting: { colour: TicketColour | null } | null = null;

	// Sends the choice. While a later choice waits, the check stays on it,
	// not on the colour an earlier answer gave. After the last answer the
	// check is the ticket's own colour, so a refused one is put back (the
	// page says why).
	async function choose(colour: TicketColour | null): Promise<void> {
		if (sending) {
			waiting = { colour };
			return;
		}
		sending = true;
		let next: { colour: TicketColour | null } | null = { colour };
		while (next !== null) {
			await onEdit({ kind: 'setColour', ticketId: ticket.id, colour: next.colour });
			next = waiting;
			waiting = null;
			if (next !== null) chosen = next.colour;
		}
		chosen = ticket.colour;
		sending = false;
	}
</script>

<fieldset class="colours">
	<legend>Colour</legend>
	<div class="swatches">
		{#each choices as colour (colour ?? 'none')}
			{@const shades = colour === null ? null : ticketTints[colour]}
			<label
				class="swatch"
				class:none={colour === null}
				title={nameOf(colour)}
				style:--swatch-tint={shades?.tint}
				style:--swatch-border={shades?.border}
			>
				<input
					type="radio"
					name="colour-{ticket.id}"
					value={colour}
					aria-label={nameOf(colour)}
					bind:group={chosen}
					onchange={() => void choose(colour)}
				/>
			</label>
		{/each}
	</div>
</fieldset>

<style>
	.colours {
		margin: 0 0 8px;
		padding: 2px 0;
		border: 0;
	}

	legend {
		padding: 0;
		margin-bottom: 6px;
		font-size: 0.8rem;
		font-weight: 600;
		color: var(--text-muted);
	}

	.swatches {
		display: flex;
		flex-wrap: wrap;
		gap: 6px;
	}

	/* Each choice is a round swatch in its tint; the radio inside is hidden
	   from sight but keeps the keyboard (arrow keys) and the screen reader. */
	.swatch {
		position: relative;
		width: 28px;
		height: 28px;
		box-sizing: border-box;
		border: 1px solid var(--swatch-border, var(--line));
		border-radius: 50%;
		background: var(--swatch-tint, #fff);
		cursor: pointer;
	}

	/* None is white, crossed by a grey line. The line lets a press through to
	   the radio under it. */
	.swatch.none::after {
		content: '';
		pointer-events: none;
		position: absolute;
		left: 4px;
		right: 4px;
		top: calc(50% - 1px);
		height: 2px;
		background: var(--text-muted);
		transform: rotate(-45deg);
	}

	input {
		position: absolute;
		inset: 0;
		margin: 0;
		opacity: 0;
		cursor: pointer;
	}

	/* The checked choice has a dark ring; the focused one the focus ring. */
	.swatch:has(input:checked) {
		box-shadow: 0 0 0 2px var(--text);
	}

	.swatch:has(input:focus-visible) {
		outline: 2px solid var(--link);
		outline-offset: 3px;
	}

	/* With forced colours (high contrast) the browser drops the ring and the
	   tints, so the checked swatch gets a thick border, and None's line the
	   text colour. */
	@media (forced-colors: active) {
		.swatch:has(input:checked) {
			border: 3px solid CanvasText;
		}

		.swatch.none::after {
			background: CanvasText;
		}
	}

	/* On a touch screen each swatch is a finger's target. */
	@media (hover: none) {
		.swatch {
			width: 44px;
			height: 44px;
		}
	}
</style>
