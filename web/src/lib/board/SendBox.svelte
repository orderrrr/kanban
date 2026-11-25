<!-- A box to write in and send from: a comment, or an "Other" answer. It
	starts one line high and grows with its text up to a limit, then scrolls.
	Cmd or Ctrl with Enter sends, and plain Enter is a new line. A button sends
	too, so a touch screen's keyboard can; it shows once there is text. -->
<script lang="ts">
	import { trimText } from '../types';
	import { fitToText } from './text-box';
	import SmallButton from './SmallButton.svelte';

	interface Props {
		// It names the box for a screen reader; the placeholder shows it.
		label: string;
		placeholder: string;
		charsMax: number;
		// It is the button's word.
		action: string;
		// The owner keeps the text, so it hears every change and can clear it.
		text: string;
		onText: (text: string) => void;
		// It is true while a send is under way, so a second press sends nothing.
		busy: boolean;
		onSend: () => void;
	}

	let { label, placeholder, charsMax, action, text, onText, busy, onSend }: Props = $props();

	let box = $state<HTMLTextAreaElement | null>(null);

	const hasText = $derived(trimText(text) !== '');

	// The box fits its text whenever the text changes, typed or cleared by
	// the owner, so a cleared box shrinks back to one line.
	$effect(() => {
		void text;
		if (box !== null) fitToText(box);
	});

	function send(): void {
		if (busy || !hasText) return;
		onSend();
	}

	function onKey(event: KeyboardEvent): void {
		if (event.key !== 'Enter' || !(event.metaKey || event.ctrlKey)) return;
		event.preventDefault();
		send();
	}
</script>

<label class="write">
	<span class="visually-hidden">{label}</span>
	<textarea
		value={text}
		rows="1"
		maxlength={charsMax}
		{placeholder}
		title="Cmd or Ctrl and Enter sends it"
		oninput={(event) => onText(event.currentTarget.value)}
		onkeydown={onKey}
		bind:this={box}></textarea>
</label>
{#if hasText}
	<div class="send"><SmallButton disabled={busy} onclick={send}>{action}</SmallButton></div>
{/if}

<style>
	.write {
		display: block;
	}

	/* A full-width box with a dashed border that turns solid while typing. */
	textarea {
		display: block;
		box-sizing: border-box;
		width: 100%;
		max-height: 40dvh;
		padding: 6px 8px;
		border: 1px dashed #8c959f;
		border-radius: 6px;
		background: none;
		font: inherit;
		color: inherit;
		resize: none;
		overflow-y: auto;
	}

	textarea:focus {
		border-style: solid;
		border-color: #59636e;
		outline: none;
	}

	textarea::placeholder {
		color: var(--text-muted);
	}

	/* A small button leaves where it sits to its owner: here, under the box at
	   its right, where a chat's send button is. */
	.send {
		display: flex;
		justify-content: flex-end;
		margin-top: 8px;
	}
</style>
