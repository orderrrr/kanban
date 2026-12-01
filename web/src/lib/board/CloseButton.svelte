<!-- The × that closes what it sits in: a sidebar, or the search on a phone.
	Its label names what it closes for a screen reader. -->
<script lang="ts">
	interface Props {
		// It names what the button closes ("Close the comments").
		label: string;
		onclick: () => void;
	}

	let { label, onclick }: Props = $props();
</script>

<button type="button" class="close" aria-label={label} title="Close" {onclick}>×</button>

<style>
	.close {
		flex: none;
		width: var(--close-button-size);
		height: var(--close-button-size);
		padding: 0;
		border: none;
		border-radius: 6px;
		background: none;
		font: inherit;
		font-size: 18px;
		color: var(--text-muted);
		cursor: pointer;
	}

	.close:hover {
		background: #eceef1;
	}
</style>
