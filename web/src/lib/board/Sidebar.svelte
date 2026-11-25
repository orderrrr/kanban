<!-- A sidebar over the board's right side, below the header: the comments
	and the decisions pane are each one. It holds the header (the title, an
	optional count and the close button) and closes in one way for both: on
	its close button, on Escape, and on a press outside it, which does nothing
	else. Closing gives focus back to the button that opened it. Only one
	sidebar is open at a time: the controls that open one are marked
	`data-opens-sidebar`, and a press on one is left to that control. -->
<script lang="ts">
	import type { Snippet } from 'svelte';
	import { tick } from 'svelte';
	import { fly } from 'svelte/transition';
	import { durationLong, easing, motion } from '../motion';
	import {
		dropNextPointerClick,
		escapeIsFree,
		focusIfLost,
		focusOpener,
		sidebarOpeners
	} from './sidebar-keys';

	interface Props {
		// It is the element ID, which the opening button names in `aria-controls`.
		id: string;
		title: string;
		// It is shown beside the title, when there is one.
		count?: number | null;
		// It names the close button for a screen reader.
		closeLabel: string;
		// It is the sidebar's width, which it also slides in by.
		width: number;
		// The owner closes the sidebar; focus is handled here.
		onClose: () => void;
		// It goes under the title, inside the header (the decisions pane's tabs).
		below?: Snippet;
		children: Snippet;
	}

	let { id, title, count = null, closeLabel, width, onClose, below, children }: Props = $props();

	let aside = $state<HTMLElement | null>(null);

	// It is true once the sidebar is closing: while it slides out it still
	// lies over the board, but no longer hears presses or keys, so the next
	// click goes where it was meant. Opened again while it slides out, the same
	// sidebar slides back in and hears them again.
	let leaving = false;

	// Closing gives focus to the opening button, so a keyboard user carries on
	// from there instead of the top of the page; but focus in a field outside
	// the sidebar stays, as leaving the field would save and close its editor.
	async function close(): Promise<void> {
		leaving = true;
		const focus = document.activeElement;
		const inField =
			focus !== null &&
			!(aside?.contains(focus) ?? false) &&
			focus.closest('input, textarea, select, form') !== null;
		onClose();
		await tick();
		if (!inField) focusOpener(id);
	}

	// A press outside closes the sidebar and does nothing else, so a press to
	// close never changes the board: the press goes no further, and the
	// pointer click that follows it is dropped.
	function closeOnPressOutside(event: PointerEvent): void {
		if (leaving || !(event.target instanceof Element) || aside === null) return;
		if (aside.contains(event.target)) return;
		// A control that opens a sidebar, this one included, does its own job.
		if (event.target.closest(sidebarOpeners) !== null) return;
		event.preventDefault();
		event.stopPropagation();
		dropNextPointerClick();
		void close();
	}

	// Escape closes the sidebar only when nothing else uses it.
	function closeOnEscape(event: KeyboardEvent): void {
		if (!leaving && escapeIsFree(event)) void close();
	}
</script>

<svelte:window onkeydown={closeOnEscape} onpointerdowncapture={closeOnPressOutside} />

<aside
	{id}
	class="sidebar"
	aria-labelledby="{id}-title"
	style:--sidebar-width="{width}px"
	bind:this={aside}
	{@attach focusIfLost}
	transition:fly={{ x: width, duration: motion(durationLong), easing }}
	onoutrostart={() => (leaving = true)}
	onintrostart={() => (leaving = false)}
>
	<div class="top" class:with-below={below !== undefined}>
		<div class="title-row">
			<h2 id="{id}-title">
				{title}
				{#if count !== null}<span class="count">{count}</span>{/if}
			</h2>
			<button
				type="button"
				class="close"
				aria-label={closeLabel}
				title="Close"
				onclick={() => void close()}>×</button
			>
		</div>
		{@render below?.()}
	</div>
	<div class="body">{@render children()}</div>
</aside>

<style>
	/* It lies over the board's right side, below the header, so the button
	   that opened it stays in sight. The header sits at its top and the body
	   below takes the rest, scrolling its own parts. */
	.sidebar {
		position: absolute;
		top: 0;
		right: 0;
		bottom: 0;
		z-index: 20;
		box-sizing: border-box;
		display: flex;
		flex-direction: column;
		width: min(var(--sidebar-width), 100%);
		border-left: 1px solid var(--line);
		background: #fff;
		box-shadow: -8px 0 24px rgb(31 35 40 / 0.12);
	}

	/* On a phone the page scrolls as a whole, so the sidebar takes the screen.
	   It comes after the rule above, which it overrides. */
	@media (max-width: 699px) {
		.sidebar {
			position: fixed;
			top: 0;
			bottom: auto;
			width: 100vw;
			/* The visible height, which on phones excludes the browser's toolbars. */
			height: 100dvh;
		}
	}

	/* The body takes the height under the header; what it holds scrolls its
	   own parts. */
	.body {
		flex: 1;
		min-height: 0;
		display: flex;
		flex-direction: column;
	}

	.top {
		flex: none;
		padding: 14px 16px;
		border-bottom: 1px solid var(--line);
	}

	/* What goes under the title (tabs) meets the header's bottom line. */
	.top.with-below {
		padding-bottom: 0;
	}

	.title-row {
		display: flex;
		align-items: center;
	}

	h2 {
		flex: 1;
		display: flex;
		gap: 6px;
		align-items: baseline;
		margin: 0;
		font-size: 15px;
	}

	.count {
		font-weight: normal;
		color: var(--text-muted);
	}

	.close {
		width: 36px;
		height: 36px;
		padding: 0;
		border: none;
		border-radius: 6px;
		background: none;
		font: inherit;
		font-size: 18px;
		color: var(--text-muted);
		cursor: pointer;
	}

	.close:hover {
		background: #eceef1;
	}
</style>
