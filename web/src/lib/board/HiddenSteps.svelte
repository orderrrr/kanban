<!-- The trail's "…" button, which stands for the places the trail hides, and
	the list of them as links that it opens. Escape, a press outside or a
	chosen link closes the list. -->
<script lang="ts">
	import type { Snippet } from 'svelte';
	import { closeKeepingFocus, closeOnPressOutside, escapeIsFree } from './overlay-keys';
	import { keyOf, type AllLabel, type Place } from './trail';

	interface Props {
		// They are the hidden places, from the top level down.
		places: Place[];
		// It shows a place's link, as the trail shows it.
		link: Snippet<[Place, AllLabel]>;
	}

	let { places, link }: Props = $props();

	// It is the list's element ID, which "…" names in `aria-controls`.
	const listId = $props.id();
	let open = $state(false);
	let box = $state<HTMLElement | null>(null);

	function close(): void {
		open = false;
	}

	function closeOnPress(event: PointerEvent): void {
		if (open && box !== null) closeOnPressOutside(event, box, close);
	}

	// Escape closes the list before anything else hears it, such as an open
	// sidebar, and focus in the list goes back to "…".
	function closeOnEscape(event: KeyboardEvent): void {
		if (!open || !escapeIsFree(event)) return;
		event.preventDefault();
		void closeKeepingFocus(listId, close);
	}
</script>

<svelte:window onkeydowncapture={closeOnEscape} onpointerdowncapture={closeOnPress} />

<span class="hidden-steps" bind:this={box}>
	<button
		type="button"
		class="more"
		aria-label="Hidden steps"
		title="Hidden steps"
		aria-expanded={open}
		aria-controls={listId}
		onclick={() => (open = !open)}>…</button
	>
	{#if open}
		<!-- A click in the list is a chosen link, which closes it. -->
		<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
		<ul id={listId} class="hidden-list" aria-label="Hidden steps" onclick={close}>
			{#each places as place (keyOf(place))}
				<li>{@render link(place, 'All tickets')}</li>
			{/each}
		</ul>
	{/if}
</span>

<style>
	/* The list opens under "…", over the page below. */
	.hidden-steps {
		flex: none;
		position: relative;
	}

	.more {
		padding: 2px 8px;
		border: 1px solid var(--line);
		border-radius: 6px;
		background: #fff;
		font: inherit;
		color: var(--link);
		cursor: pointer;
	}

	.more:hover {
		background: #eceef1;
	}

	/* The list is as wide as its longest name, up to a limit, so it does not
	   take the width of the narrow "…" it hangs from. */
	.hidden-list {
		position: absolute;
		top: calc(100% + 6px);
		left: 0;
		/* It lies over the page's banners (`.messages`, z-index 25). */
		z-index: 30;
		box-sizing: border-box;
		width: max-content;
		max-width: min(480px, calc(100vw - 32px));
		margin: 0;
		padding: 6px 0;
		list-style: none;
		white-space: nowrap;
		border: 1px solid var(--line);
		border-radius: 8px;
		background: #fff;
		box-shadow: 0 8px 24px rgb(31 35 40 / 0.12);
	}

	.hidden-list :global(a) {
		display: block;
		padding: 6px 14px;
		overflow: hidden;
		text-overflow: ellipsis;
	}
</style>
