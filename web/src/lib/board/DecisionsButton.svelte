<!-- The header's Decisions button: it opens and closes the decisions pane, and
	shows in orange how many decisions are open on the open level. With none
	open it is plain. -->
<script lang="ts">
	import { decisionsPaneId } from './decisions';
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

<button
	type="button"
	class="decisions-toggle"
	aria-label={openCount > 0 ? `Decisions, ${openCount} open` : 'Decisions'}
	aria-expanded={expanded}
	aria-controls={decisionsPaneId}
	data-opens-sidebar
	class:waiting={openCount > 0}
	onclick={onToggle}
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
	Decisions
	{#if openCount > 0}<span class="count">{openCount}</span>{/if}
</button>

<style>
	.decisions-toggle {
		flex: none;
		display: flex;
		align-items: center;
		gap: 6px;
		min-height: 36px;
		padding: 6px 12px;
		border: 1px solid #d0d7de;
		border-radius: 6px;
		background: #ffffff;
		font: inherit;
		font-size: 14px;
		color: inherit;
		cursor: pointer;
	}

	/* On a phone it is a 44px target, like the other buttons there. */
	@media (max-width: 699px) {
		.decisions-toggle {
			min-height: 44px;
		}
	}

	/* With a decision open, it is edged in orange, as it waits on the operator. */
	.decisions-toggle.waiting {
		border-color: #c25100;
		background: #fff8f2;
	}

	.decisions-toggle:hover,
	.decisions-toggle[aria-expanded='true'] {
		background: #eaeef2;
	}

	/* The count is orange, as it waits on the operator. */
	.count {
		min-width: 20px;
		padding: 0 6px;
		box-sizing: border-box;
		border-radius: 10px;
		background: #c25100;
		color: #ffffff;
		font-size: 12px;
		font-weight: 600;
		line-height: 20px;
		text-align: center;
	}
</style>
