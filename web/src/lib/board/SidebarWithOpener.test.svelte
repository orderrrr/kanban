<!-- Test-only: a sidebar with the button that opens it, another button outside
	it, and a field outside it, as a page holds them. -->
<script lang="ts">
	import Sidebar from './Sidebar.svelte';

	interface Props {
		count?: number | null;
		withBelow?: boolean;
		// It hears each click on the button outside the sidebar.
		onOutside?: () => void;
	}

	let { count = null, withBelow = false, onOutside = () => {} }: Props = $props();

	let open = $state(false);

	function close(): void {
		open = false;
	}
</script>

<button type="button" aria-controls="test-sidebar" data-opens-sidebar onclick={() => (open = !open)}
	>Notes</button
>
<button type="button" onclick={onOutside}>Outside</button>
<label>Outside field <input /></label>
{#if open && withBelow}
	<Sidebar
		id="test-sidebar"
		title="Notes"
		{count}
		closeLabel="Close the notes"
		width={300}
		onClose={close}
		{below}
	>
		{@render inside()}
	</Sidebar>
{:else if open}
	<Sidebar
		id="test-sidebar"
		title="Notes"
		{count}
		closeLabel="Close the notes"
		width={300}
		onClose={close}
	>
		{@render inside()}
	</Sidebar>
{/if}

{#snippet below()}<p>Under the title</p>{/snippet}
{#snippet inside()}<label>Inside field <input /></label>{/snippet}
