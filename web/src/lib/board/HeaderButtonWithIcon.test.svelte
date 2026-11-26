<!-- Test-only: a header button that shows an icon and a count, as its owner would. -->
<script lang="ts">
	import HeaderButton from './HeaderButton.svelte';

	interface Props {
		expanded: boolean;
		onToggle: () => void;
	}

	let { expanded, onToggle }: Props = $props();
</script>

<HeaderButton controlsId="notes-panel" {expanded} label="Notes, 3" {onToggle}>
	<svg width="16" height="16" aria-hidden="true"></svg>
	3
</HeaderButton>
