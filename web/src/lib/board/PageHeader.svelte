<!-- The bar across the top of every view: where you are, as a trail of the
	tickets above the open one by name, and the view's own controls at its end. -->
<script lang="ts">
	import type { Snippet } from 'svelte';
	import type { Ticket } from '../types';

	// The trail needs only a ticket's ID and name.
	type Step = Pick<Ticket, 'id' | 'name'>;

	interface Props {
		// The tickets above the open one, from the top level down.
		steps: Step[];
		// The open ticket, or null at the top level.
		current: Step | null;
		// The view's own controls at the bar's end, or null when it has none.
		actions: Snippet | null;
	}

	let { steps, current, actions }: Props = $props();
</script>

<header class="page-header">
	{#if current === null}
		<!-- The top level has no ticket heading, so the page's one heading is here. -->
		<h1 class="visually-hidden">All tickets</h1>
	{/if}
	<nav class="trail" aria-label="Where you are">
		{#if current === null}
			<span class="here" aria-current="page">All tickets</span>
		{:else}
			<!-- An empty address after the `#` is the board's top level, so `#` is the
				right link here, not a placeholder. -->
			<!-- svelte-ignore a11y_invalid_attribute -->
			<a href="#">All{' '}<span class="visually-hidden-on-phone">tickets</span></a>
			{#each steps as step (step.id)}
				<span class="between" aria-hidden="true">›</span>
				<a href="#{step.id}"
					>{step.name} <span class="id visually-hidden-on-phone">{step.id}</span></a
				>
			{/each}
			<span class="between" aria-hidden="true">›</span>
			<span class="here" aria-current="page"
				><span class="visually-hidden-on-phone">{current.name}</span>{' '}<span class="id"
					>{current.id}</span
				></span
			>
		{/if}
	</nav>
	{#if actions !== null}
		{@render actions()}
	{/if}
</header>

<style>
	.page-header {
		display: flex;
		align-items: center;
		gap: 12px;
		min-height: 52px;
		box-sizing: border-box;
		padding: 0 20px;
		background: #ffffff;
		border-bottom: 1px solid var(--line);
	}

	.trail {
		flex: 1;
		min-width: 0;
		display: flex;
		align-items: center;
		flex-wrap: wrap;
		gap: 8px;
		font-size: 14px;
	}

	.trail a {
		color: var(--link);
		text-decoration: none;
	}

	.trail a:hover {
		color: #0550ae;
		text-decoration: underline;
	}

	.between {
		color: #8c959f;
	}

	.here {
		font-weight: 600;
	}

	/* The ID is a quiet second label after the name. */
	.id {
		color: var(--text-muted);
		font-weight: 400;
	}

	/* On a phone the trail is short: the steps above by name, the open ticket
	   by ID, and "All" for all tickets. The words it leaves out are hidden only
	   from sight, so every link keeps its full name for a screen reader. */
	@media (max-width: 699px) {
		.page-header {
			padding: 12px 16px 10px;
			min-height: auto;
		}

		.trail {
			font-size: 13px;
			gap: 6px;
		}
	}
</style>
