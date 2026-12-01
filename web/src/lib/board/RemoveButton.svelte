<!-- Removes the open ticket, on a second press, as a remove cannot be undone.
	The first press turns it into a red "Remove?"; Escape, a press elsewhere,
	focus that leaves it or the end of the wait put it back. -->
<script module lang="ts">
	// It is how long "Remove?" waits for the second press.
	export const confirmMilliseconds = 4000;
</script>

<script lang="ts">
	import { tick } from 'svelte';
	import type { OnEdit } from './edits';
	import { escapeIsFree, focusIfLost } from './overlay-keys';
	import SmallButton from './SmallButton.svelte';

	interface Props {
		ticketId: string;
		onEdit: OnEdit;
	}

	let { ticketId, onEdit }: Props = $props();

	// It is what the button is doing: waiting for a first press, asking for
	// the second, or waiting on the remove it sent.
	let stage = $state<'ready' | 'asking' | 'removing'>('ready');
	// It holds the button, so a press on it is told from a press elsewhere.
	let container = $state<HTMLElement | null>(null);

	async function press(event: MouseEvent): Promise<void> {
		if (stage === 'ready') {
			stage = 'asking';
			return;
		}
		// The second click of a double-click is not a second press, so one
		// double-click never removes. A quick deliberate second click counts
		// as part of a double-click too, and the user presses again after a
		// pause. A key's click has no count (0).
		if (event.detail > 1) return;
		stage = 'removing';
		const removed = await onEdit({ kind: 'removeTicket', ticketId });
		// A remove that worked takes the page to another level, and this
		// button with it, so it stays disabled until then.
		if (removed) return;
		// A refused one asks from the start again. Disabled, the button lost
		// focus, so a keyboard user gets it back, unless focus went on to
		// something else meanwhile.
		stage = 'ready';
		await tick();
		if (container !== null) focusIfLost(container);
	}

	// It puts the button back when the wait for the second press ends.
	$effect(() => {
		if (stage !== 'asking') return;
		const wait = setTimeout(() => (stage = 'ready'), confirmMilliseconds);
		return () => clearTimeout(wait);
	});

	// Escape puts the button back and is marked as used, so an open sidebar
	// does not take it as well. Escape typed in a field is the field's.
	function backOnEscape(event: KeyboardEvent): void {
		if (stage !== 'asking' || !escapeIsFree(event)) return;
		event.preventDefault();
		stage = 'ready';
	}

	// A press anywhere else puts the button back, and goes on to do what it
	// does.
	function backOnPressElsewhere(event: PointerEvent): void {
		if (stage !== 'asking') return;
		if (event.target instanceof Node && container?.contains(event.target)) return;
		stage = 'ready';
	}

	// Enter presses a button on keydown, and a held Enter repeats, so each
	// repeat would press it again. A repeated Enter on the button presses
	// nothing, so holding Enter never removes. Other held keys, such as an
	// arrow that scrolls, are left alone.
	function ignoreRepeatedEnter(event: KeyboardEvent): void {
		if (!event.repeat || event.key !== 'Enter') return;
		if (event.target instanceof Node && container?.contains(event.target)) event.preventDefault();
	}

	// The window takes one keydown handler, so it runs both key rules:
	// `backOnEscape` and `ignoreRepeatedEnter`. They act on different keys.
	function hearKey(event: KeyboardEvent): void {
		backOnEscape(event);
		ignoreRepeatedEnter(event);
	}

	// Focus that leaves the button puts it back, as a press elsewhere does.
	// The button is all the container holds, so focus never moves within it.
	function backOnFocusOut(): void {
		if (stage === 'asking') stage = 'ready';
	}
</script>

<svelte:window onkeydowncapture={hearKey} onpointerdowncapture={backOnPressElsewhere} />

<span bind:this={container} onfocusout={backOnFocusOut}>
	<SmallButton
		danger={stage !== 'ready'}
		disabled={stage === 'removing'}
		aria-label={stage === 'ready'
			? `Remove ${ticketId}`
			: `Remove ${ticketId}? Press again to remove it`}
		onclick={press}
	>
		{stage === 'ready' ? 'Remove' : 'Remove?'}
	</SmallButton>
</span>
