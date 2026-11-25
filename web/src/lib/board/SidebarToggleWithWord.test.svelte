<!-- Test-only: a sidebar toggle that shows a word, as its owner would. -->
<script lang="ts">
	import SidebarToggle from './SidebarToggle.svelte';

	interface Props {
		expanded: boolean;
		label?: string | null;
		onToggle: () => void;
	}

	let { expanded, label = null, onToggle }: Props = $props();
</script>

<SidebarToggle sidebarId="notes-panel" {expanded} {label} {onToggle}>Notes 3</SidebarToggle>
