<!-- The bar across the top of every view: where you are, as a one-line trail
	of the places above the open ticket, and the view's own controls at its
	end. The trail shows the open ticket's parent and hides the places above it
	behind "…" (`trail.ts`, `HiddenSteps.svelte`). -->
<script lang="ts">
	import type { Snippet } from 'svelte';
	import { MediaQuery } from 'svelte/reactivity';
	import { phoneQuery } from './layout';
	import HiddenSteps from './HiddenSteps.svelte';
	import { keyOf, trailParts, type AllLabel, type Place, type Step } from './trail';

	interface Props {
		// The tickets above the open one, from the top level down.
		steps: Step[];
		// The open ticket, or null at the top level.
		current: Step | null;
		// The view's own controls at the bar's end, or null when it has none.
		actions: Snippet | null;
		// Whether the board is live: false while the page hears of no
		// changes as they happen.
		live: boolean;
	}

	let { steps, current, actions, live }: Props = $props();

	const phone = new MediaQuery(phoneQuery);
	const parts = $derived(trailParts(steps, phone.current));
</script>

<!-- A link to a place, with all tickets called `allLabel`. -->
{#snippet placeLink(place: Place, allLabel: AllLabel)}
	{#if place.kind === 'all'}
		<!-- An empty address after the `#` is the board's top level, so `#` is
			the right link here, not a placeholder. -->
		<!-- svelte-ignore a11y_invalid_attribute -->
		<a href="#" class="all"
			>{#if allLabel === 'All'}All{' '}<span class="visually-hidden-on-phone">tickets</span
				>{:else}All tickets{/if}</a
		>
	{:else}
		<a href="#{place.step.id}" class="step"
			>{place.step.name} <span class="id visually-hidden-on-phone">{place.step.id}</span></a
		>
	{/if}
{/snippet}

<header class="page-header">
	{#if current === null}
		<!-- The top level has no ticket heading, so the page's one heading is here. -->
		<h1 class="visually-hidden">All tickets</h1>
	{/if}
	<nav class="trail" aria-label="Where you are">
		{#if current === null}
			<span class="here" aria-current="page">All tickets</span>
		{:else}
			{#each parts.shown as item, index (keyOf(item))}
				{#if index > 0}<span class="between" aria-hidden="true">›</span>{/if}
				{#if item.kind === 'more'}
					<HiddenSteps places={parts.hidden} link={placeLink} />
				{:else}
					{@render placeLink(item, 'All')}
				{/if}
			{/each}
			<span class="between" aria-hidden="true">›</span>
			<span class="here" aria-current="page"
				><span class="visually-hidden-on-phone">{current.name}</span>{' '}<span class="id"
					>{current.id}</span
				></span
			>
		{/if}
	</nav>
	<!-- Always in the page, so a screen reader hears the words when they come.
		On a phone only "Not live" shows, so the trail keeps its room. -->
	<span class="not-live" role="status"
		>{#if !live}Not live<span class="visually-hidden-on-phone">: reconnecting…</span>{/if}</span
	>
	{#if actions !== null}
		{@render actions()}
	{/if}
</header>

<style>
	.page-header {
		display: flex;
		align-items: center;
		gap: 12px;
		height: var(--header-height);
		box-sizing: border-box;
		padding: 0 20px;
		background: #ffffff;
		border-bottom: 1px solid var(--line);
	}

	/* The trail stays on one line. A long name is cut with an ellipsis: the
	   parent's first, as it shrinks far faster, and the open ticket's last. */
	.trail {
		flex: 1;
		min-width: 0;
		display: flex;
		align-items: center;
		flex-wrap: nowrap;
		gap: 8px;
		font-size: 14px;
		white-space: nowrap;
	}

	.trail a {
		color: var(--link);
		text-decoration: none;
	}

	.trail a:hover {
		color: #0550ae;
		text-decoration: underline;
	}

	.between,
	.all {
		flex: none;
	}

	.step,
	.here {
		min-width: 0;
		overflow: hidden;
		text-overflow: ellipsis;
	}

	/* A parent shrinks before the open ticket, down to a few letters. */
	.trail > .step {
		flex-shrink: 1000;
		min-width: 3em;
	}

	.between {
		color: #8c959f;
	}

	/* The line is quiet, as the board still works. When it is empty, it is
	   out of the row, so it takes no room, but stays a status for a screen
	   reader. */
	.not-live {
		flex: none;
		font-size: 13px;
		color: var(--text-muted);
		white-space: nowrap;
	}

	.not-live:empty {
		position: absolute;
	}

	.here {
		font-weight: 600;
	}

	/* The ID is a quiet second label after the name. */
	.id {
		color: var(--text-muted);
		font-weight: 400;
	}

	/* On a phone the trail is short: "…", the parent by name and the open
	   ticket by ID. The words it leaves out are hidden only from sight, so
	   every link keeps its full name for a screen reader. */
	@media (max-width: 699px) {
		.page-header {
			padding: 12px 16px 10px;
			height: auto;
		}

		.trail {
			font-size: 13px;
			gap: 6px;
		}
	}
</style>
