<!-- Removes the open ticket, on a second press, as a remove cannot be undone.
	The first press turns it into a red "Remove?"; Escape, a press elsewhere
	or the end of the wait put it back. -->
<script module lang="ts">
	// It is how long "Remove?" waits for the second press.
	export const confirmMilliseconds = 4000;
</script>

<script lang="ts">
	import type { OnEdit } from './edits';
	import SmallButton from './SmallButton.svelte';

	interface Props {
		ticketId: string;
		onEdit: OnEdit;
	}

	let { ticketId, onEdit }: Props = $props();

	// It is what the button is doing: waiting for a first press, asking for
	// the second, or waiting on the remove it sent.
	let stage = $state<'ready' | 'asking' | 'removing'>('ready');
	let box = $state<HTMLElement | null>(null);

	async function press(): Promise<void> {
		if (stage === 'ready') {
			stage = 'asking';
			return;
		}
		stage = 'removing';
		await onEdit({ kind: 'removeTicket', ticketId });
		// A remove that worked takes the page to another level, and this
		// button with it; a refused one asks from the start again.
		stage = 'ready';
	}

	// The wait for the second press.
	$effect(() => {
		if (stage !== 'asking') return;
		const wait = setTimeout(() => (stage = 'ready'), confirmMilliseconds);
		return () => clearTimeout(wait);
	});

	// Escape puts the button back before anything else hears it, such as an
	// open sidebar.
	function backOnEscape(event: KeyboardEvent): void {
		if (stage !== 'asking' || event.key !== 'Escape') return;
		event.preventDefault();
		stage = 'ready';
	}

	// A press anywhere else puts the button back, and goes on to do what it
	// does.
	function backOnPressElsewhere(event: PointerEvent): void {
		if (stage !== 'asking') return;
		if (event.target instanceof Node && box?.contains(event.target)) return;
		stage = 'ready';
	}
</script>

<svelte:window onkeydowncapture={backOnEscape} onpointerdowncapture={backOnPressElsewhere} />

<span class="remove" bind:this={box}>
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
