<!-- A line under a form or a decision that says why what was asked did not
	happen, in red, and is read out as soon as it shows. -->
<script lang="ts">
	import type { Snippet } from 'svelte';

	interface Props {
		children: Snippet;
	}

	let { children }: Props = $props();
</script>

<p class="problem" role="alert">{@render children()}</p>

<style>
	.problem {
		margin: 0;
		font-size: 0.85rem;
		color: var(--danger);
	}
</style>
