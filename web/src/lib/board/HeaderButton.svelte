<!-- A header button: the Search, Decisions and Comments buttons, each an icon
	with a count where there is one, all one size. It opens what it controls (a
	sidebar, or the search over the page), says whether that is open, and is marked
	(`data-opens-sidebar`), so a press on it does not count as a press outside
	an open sidebar (`overlay-keys.ts`). Its label names it for a screen
	reader and shows as a tip. -->
<script lang="ts">
	import type { Snippet } from 'svelte';

	interface Props {
		// It is the ID of what it opens and closes.
		controlsId: string;
		expanded: boolean;
		label: string;
		// It edges the button in orange, as something waits on the operator.
		waiting?: boolean;
		onToggle: () => void;
		children: Snippet;
	}

	let { controlsId, expanded, label, waiting = false, onToggle, children }: Props = $props();
</script>

<button
	type="button"
	class="header-button"
	class:waiting
	aria-label={label}
	title={label}
	aria-expanded={expanded}
	aria-controls={controlsId}
	data-opens-sidebar
	onclick={onToggle}
>
	{@render children()}
</button>

<style>
	.header-button {
		flex: none;
		display: flex;
		align-items: center;
		justify-content: center;
		gap: 4px;
		/* At least square, so a button with only its icon is as big as one with
		   a count beside it. */
		min-width: 36px;
		min-height: 36px;
		padding: 0 8px;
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
		.header-button {
			min-width: 44px;
			min-height: 44px;
		}
	}

	.header-button.waiting {
		border-color: var(--waiting);
		background: #fff8f2;
	}

	.header-button:hover,
	.header-button[aria-expanded='true'] {
		background: #eaeef2;
	}
</style>
