<!-- This test-only component holds a small button and a second button that
	gives it focus back, as an owner does. -->
<script lang="ts">
	import SmallButton from './SmallButton.svelte';

	interface Props {
		disabled?: boolean;
		onclick: () => void;
	}

	let { disabled = false, onclick }: Props = $props();

	let small = $state<{ focus: () => void } | null>(null);
</script>

<SmallButton {disabled} {onclick} aria-describedby="note" bind:this={small}>Edit</SmallButton>
<p id="note">The description</p>
<button type="button" onclick={() => small?.focus()}>Back</button>
