<!-- Test-only: a send box whose text is kept here, as its owner keeps it. -->
<script lang="ts">
	import SendBox from './SendBox.svelte';

	interface Props {
		busy?: boolean;
		// It hears each send, with the text sent.
		onSend: (text: string) => void;
	}

	let { busy = false, onSend }: Props = $props();

	let text = $state('');
</script>

<SendBox
	label="Write a note"
	placeholder="Write a note"
	maxlength={20}
	action="Send"
	{text}
	onText={(typed) => (text = typed)}
	{busy}
	onSend={() => onSend(text)}
/>
<button type="button" onclick={() => (text = '')}>Clear</button>
