<!-- A header button that opens and closes a sidebar: the Comments button and
	the Decisions button. It says whether its sidebar is open and which one it
	controls, and is marked as a control that opens a sidebar. What it shows
	(an icon, a word, a count) is its owner's. -->
<script lang="ts">
	import type { Snippet } from 'svelte';

	interface Props {
		// It is the ID of the sidebar it opens.
		sidebarId: string;
		expanded: boolean;
		// It names the button for a screen reader when what it shows does not.
		label?: string | null;
		// It edges the button in orange, as something waits on the operator.
		waiting?: boolean;
		// It draws the button tight around an icon and a count, with no word.
		compact?: boolean;
		onToggle: () => void;
		children: Snippet;
	}

	let {
		sidebarId,
		expanded,
		label = null,
		waiting = false,
		compact = false,
		onToggle,
		children
	}: Props = $props();
</script>

<button
	type="button"
	class="toggle"
	class:waiting
	class:compact
	aria-label={label}
	aria-expanded={expanded}
	aria-controls={sidebarId}
	data-opens-sidebar
	onclick={onToggle}
>
	{@render children()}
</button>

<style>
	.toggle {
		flex: none;
		display: flex;
		align-items: center;
		justify-content: center;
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
		.toggle {
			min-width: 44px;
			min-height: 44px;
		}
	}

	.toggle.compact {
		gap: 4px;
		padding: 0 8px;
	}

	.toggle.waiting {
		border-color: #c25100;
		background: #fff8f2;
	}

	.toggle:hover,
	.toggle[aria-expanded='true'] {
		background: #eaeef2;
	}
</style>
