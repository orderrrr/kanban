<!-- The header's Decisions button: it opens and closes the decisions pane, and
	shows in orange how many decisions are open on the open level. With none
	open it is plain, its icon only. -->
<script lang="ts">
	import { decisionsPaneId } from './decisions';
	import HeaderButton from './HeaderButton.svelte';
	interface Props {
		// This is how many decisions are open on the open level's ticket and every
		// ticket below it, or on the whole board at the top.
		openCount: number;
		// It is true while the decisions pane shows the open level.
		expanded: boolean;
		onToggle: () => void;
	}

	let { openCount, expanded, onToggle }: Props = $props();
</script>

<HeaderButton
	controlsId={decisionsPaneId}
	{expanded}
	label={openCount > 0 ? `Decisions, ${openCount} open` : 'Decisions'}
	waiting={openCount > 0}
	{onToggle}
>
	<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
		<path
			d="M8 2v4M8 6l-4 4M8 6l4 4M4 10v4M12 10v4"
			fill="none"
			stroke="currentColor"
			stroke-width="1.5"
			stroke-linecap="round"
			stroke-linejoin="round"
		/>
	</svg>
	{#if openCount > 0}<span class="count">{openCount}</span>{/if}
</HeaderButton>

<style>
	/* The count is orange, as it waits on the operator. */
	.count {
		min-width: 20px;
		padding: 0 6px;
		box-sizing: border-box;
		border-radius: 10px;
		background: var(--waiting);
		color: #ffffff;
		font-size: 12px;
		font-weight: 600;
		line-height: 20px;
		text-align: center;
	}
</style>
