<!-- The header's Search button: an icon, as the other header buttons are. It
	opens the search over the page; its tip names the keys that open it from
	anywhere. -->
<script lang="ts">
	import HeaderButton from './HeaderButton.svelte';
	import { searchDialogId, searchKeysHint } from './search-keys';

	interface Props {
		// It is true while the search is open.
		expanded: boolean;
		onOpen: () => void;
	}

	let { expanded, onOpen }: Props = $props();
</script>

<HeaderButton
	controlsId={searchDialogId}
	{expanded}
	label="Search ({searchKeysHint()})"
	onToggle={onOpen}
>
	<svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
		<circle cx="7" cy="7" r="4.5" fill="none" stroke="currentColor" stroke-width="1.5" />
		<path d="M10.5 10.5L14 14" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
	</svg>
</HeaderButton>
