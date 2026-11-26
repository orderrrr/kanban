<!-- The header's Comments button: it opens and closes the comments sidebar,
	and shows how many comments are on the open ticket and every ticket below
	it. -->
<script lang="ts">
	import { commentsSidebarId } from './comment-pages';
	import HeaderButton from './HeaderButton.svelte';

	interface Props {
		count: number;
		// It is true while the comments sidebar is open.
		expanded: boolean;
		onToggle: () => void;
	}

	let { count, expanded, onToggle }: Props = $props();
</script>

<HeaderButton controlsId={commentsSidebarId} {expanded} label="Comments, {count}" {onToggle}>
	<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
		<path
			d="M2.5 3.5h11v7h-6l-3 2.5v-2.5h-2z"
			fill="none"
			stroke="currentColor"
			stroke-width="1.5"
			stroke-linejoin="round"
		/>
	</svg>
	<span class="count">{count}</span>
</HeaderButton>

<style>
	/* The count is quiet: comments wait on no one, unlike open decisions, whose
	   count is orange. */
	.count {
		color: var(--text-muted);
	}
</style>
