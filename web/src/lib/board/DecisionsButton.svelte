<!-- The header's Decisions button: it opens and closes the decisions pane, and
	shows in orange how many decisions are open on the open level. With none
	open it is plain. -->
<script lang="ts">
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
	onclick={onToggle}
>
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
		background: #bc4c00;
		color: #ffffff;
		font-size: 12px;
		font-weight: 600;
		line-height: 20px;
		text-align: center;
	}
</style>
