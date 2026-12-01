<!-- A small bordered button for an action beside text: Edit, Show all, Reopen,
	Add, Use this answer, Reload, Dismiss, Remove. They all look and behave the
	same: one padding, hover, focus ring, busy look and red confirm look, and a
	finger's size on a touch screen. Where it sits is its owner's. -->
<script lang="ts">
	import type { Snippet } from 'svelte';

	interface Props {
		onclick: (event: MouseEvent) => void;
		// It is true while what the button asks for is under way.
		disabled?: boolean;
		// It is true while the button asks to confirm what cannot be undone.
		danger?: boolean;
		// These name the button, what it controls and what describes it, when
		// its words alone do not say.
		'aria-label'?: string | null;
		'aria-controls'?: string | null;
		'aria-describedby'?: string | null;
		children: Snippet;
	}

	let {
		onclick,
		disabled = false,
		danger = false,
		'aria-label': label = null,
		'aria-controls': controls = null,
		'aria-describedby': describedBy = null,
		children
	}: Props = $props();

	let button = $state<HTMLButtonElement | null>(null);

	// Gives the button focus, so an owner can put focus back on it.
	export function focus(): void {
		button?.focus();
	}
</script>

<button
	type="button"
	class="small"
	class:danger
	{disabled}
	aria-label={label}
	aria-controls={controls}
	aria-describedby={describedBy}
	{onclick}
	bind:this={button}
>
	{@render children()}
</button>

<style>
	.small {
		min-height: 28px;
		padding: 2px 10px;
		border: 1px solid #d0d7de;
		border-radius: 6px;
		background: #ffffff;
		font: inherit;
		font-size: 13px;
		color: #1f2328;
		cursor: pointer;
	}

	.small:hover:not(:disabled) {
		background: #eceef1;
	}

	.small:focus-visible {
		outline: 2px solid #0969da;
		outline-offset: 1px;
	}

	/* A red one asks to confirm what cannot be undone. */
	.small.danger {
		border-color: var(--danger);
		background: var(--danger);
		color: #ffffff;
	}

	.small.danger:hover:not(:disabled) {
		background: #a40e26;
	}

	/* A disabled one waits on what it asked for. */
	.small:disabled {
		opacity: 0.6;
		cursor: wait;
	}

	/* On a touch screen it is a finger's target. */
	@media (hover: none) {
		.small {
			min-height: 44px;
		}
	}
</style>
