<!-- How far a ticket's sub-tickets have come: one part per stage that has
	sub-tickets, sized by its count, then how many are done out of all. -->
<script lang="ts">
	import type { Ticket } from '../types';
	import { countsText, stageColours, stageCounts } from './stages';

	interface Props {
		// The ticket's direct sub-tickets; the caller shows no bar when none.
		subTickets: Ticket[];
	}

	let { subTickets }: Props = $props();

	const counts = $derived(stageCounts(subTickets));
	const countsLabel = $derived(countsText(counts));
	const doneCount = $derived(subTickets.filter((subTicket) => subTicket.column === 'done').length);
</script>

<div class="progress">
	<!-- Drawn by hand rather than with <progress>, which has one fill. Its value
		stays the done count, and hovering shows the numbers. -->
	<div
		class="bar"
		role="progressbar"
		aria-label={countsLabel}
		aria-valuetext={countsLabel}
		aria-valuemin={0}
		aria-valuemax={subTickets.length}
		aria-valuenow={doneCount}
		title={countsLabel}
	>
		<div class="track">
			{#each counts as { stage, count } (stage)}
				<span class="part" style:flex-grow={count} style:background={stageColours[stage]}></span>
			{/each}
		</div>
	</div>
	<!-- The bar's name already says this, so a screen reader skips it. -->
	<span class="done" aria-hidden="true">{doneCount}/{subTickets.length} done</span>
</div>

<style>
	/* It takes the room its row gives it. */
	.progress {
		flex: 1;
		display: flex;
		align-items: center;
		gap: 8px;
		min-width: 0;
		font-size: 12px;
		color: #59636e;
	}

	/* The bar is taller than the track it holds, so it is easy to hover. */
	.bar {
		flex: 1;
		min-width: 0;
		padding: 4px 0;
	}

	/* The parts fill the whole track, so it needs no outline; every stage
	   colour reaches 3:1 against the card. The gap keeps two parts apart. */
	.track {
		display: flex;
		gap: 2px;
		height: 6px;
		border-radius: 3px;
		overflow: hidden;
	}

	.part {
		flex-basis: 0;
		transition: flex-grow var(--duration-long) var(--easing);
	}

	.done {
		flex: none;
	}
</style>
