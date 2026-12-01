<!-- How far the tickets below a ticket, at any depth, have come: one part per
	stage that has any, sized by its count, then how many are done out of all. -->
<script lang="ts">
	import type { Progress } from '../types';
	import { countsText, stageColours, stageCounts, stageTotal } from './stages';

	interface Props {
		// How many tickets below the ticket, at any depth, are in each stage;
		// the caller shows no bar when there are none.
		progress: Progress;
		// Whether the bar says it counts the tickets at every level below. The
		// open ticket's bar does, as the line under its name counts only the
		// direct sub-tickets, and a reader sees both numbers at once.
		allLevels?: boolean;
	}

	let { progress, allLevels = false }: Props = $props();

	const counts = $derived(stageCounts(progress));
	const levelsText = $derived(allLevels ? ', all levels' : '');
	const countsLabel = $derived(countsText(counts) + levelsText);
	const total = $derived(stageTotal(progress));
	const doneCount = $derived(progress.done);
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
		aria-valuemax={total}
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
	<span class="done" aria-hidden="true">{doneCount}/{total} done{levelsText}</span>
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
		color: var(--text-muted);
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
