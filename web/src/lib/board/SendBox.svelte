<!-- A box to write in and send from: a comment, or an "Other" answer. It
	starts one line high and grows with its text up to a limit, then scrolls.
	Cmd or Ctrl with Enter sends, and plain Enter is a new line. A button sends
	too, so a touch screen's keyboard can; it shows once there is text. -->
<script lang="ts">
	import { trimText } from '../types';
	import { fitToText } from './text-box';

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
	<button type="button" class="send" disabled={busy} onclick={send}>{action}</button>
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

	.send {
		display: block;
		margin: 8px 0 0 auto;
		padding: 2px 10px;
		border: 1px solid #8c959f;
		border-radius: 6px;
		background: #fff;
		font: inherit;
		font-size: 0.85rem;
		color: inherit;
		cursor: pointer;
	}

	.send:hover {
		background: #eceef1;
	}

	.send:disabled {
		cursor: wait;
	}

	/* On a touch screen it is a finger's target. */
	@media (hover: none) {
		.send {
			min-height: 44px;
		}
	}
</style>
