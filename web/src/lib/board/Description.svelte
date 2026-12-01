<script lang="ts">
	import { tick } from 'svelte';
	import SmallButton from './SmallButton.svelte';
	import type { Ticket } from '../types';
	import { descriptionCharsMax } from '../types';
	import type { OnEdit } from './edits';
	import Markdown from './Markdown.svelte';

	interface Props {
		ticket: Ticket;
		onEdit: OnEdit;
		// Whether a long description folds, as it does where the details sit
		// above the board (below 1000px) and would push it down.
		folds: boolean;
	}

	let { ticket, onEdit, folds }: Props = $props();

	// Whether the operator unfolded the description.
	let unfolded = $state(false);
	// Whether the text is taller than the fold, so there is something to unfold.
	let tooTall = $state(false);
	const folded = $derived(folds && !unfolded);

	// What is being typed while the description is open for editing, or null
	// while it is only shown.
	let draft = $state<string | null>(null);
	let saving = $state(false);
	let box: HTMLTextAreaElement | null = null;
	// This is the button that opens the editor again: "Edit", or "Add a description".
	// Focus goes back to it once the editor closes.
	let reopen = $state<{ focus: () => void } | null>(null);

	// Whether the editor is closing from the keyboard (Escape, or Cmd or Ctrl
	// with Enter), so focus goes back to the button that opens it again. A
	// press elsewhere closes it too, and then focus stays where the press put
	// it, so the page does not scroll back to the button.
	let closingByKey = false;

	async function close(): Promise<void> {
		draft = null;
		const byKey = closingByKey;
		closingByKey = false;
		await tick();
		if (byKey && document.activeElement === document.body) reopen?.focus();
	}

	function open(): void {
		draft = ticket.description;
	}

	// Leaving the box saves; an unchanged description sends nothing. A refused
	// save keeps the box open with what was typed.
	async function save(): Promise<void> {
		if (draft === null || saving) return;
		if (draft === ticket.description) {
			await close();
			return;
		}
		saving = true;
		const saved = await onEdit({
			kind: 'setDescription',
			ticketId: ticket.id,
			description: draft
		});
		saving = false;
		if (saved) {
			await close();
			return;
		}
		// Focus left to save; bring it back so the typed text isn't left behind,
		// once the box is enabled again. The key that asked for this save is
		// spent, so a later close by a press elsewhere keeps its own focus.
		closingByKey = false;
		await tick();
		box?.focus();
	}

	// Escape gives up; Cmd or Ctrl with Enter saves (plain Enter is a new line).
	function onBoxKey(event: KeyboardEvent & { currentTarget: HTMLTextAreaElement }): void {
		if (event.key === 'Escape') {
			event.preventDefault();
			closingByKey = true;
			void close();
		}
		if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) {
			event.preventDefault();
			closingByKey = true;
			event.currentTarget.blur();
		}
	}

	// The box grows with the text, up to its height limit (see the styles).
	function fit(box: HTMLTextAreaElement): void {
		box.style.height = 'auto';
		box.style.height = `${box.scrollHeight}px`;
	}

	// A click on the text opens the editor, for a mouse; the Edit button is the
	// way for a keyboard. A click on a link follows the link, and a click that
	// ends a drag selection keeps the selection. A double-click opens the editor
	// on its first click, so a word is selected by a drag, not a double-click.
	function openFromText(event: MouseEvent): void {
		if (event.target instanceof Element && event.target.closest('a') !== null) return;
		if (getSelection()?.isCollapsed === false) return;
		open();
	}

	// Measures the folded box whenever its size or its text's size changes. It
	// measures only while folded: an unfolded box shows all, so it cannot say
	// whether the text would fit the fold.
	function measureFold(box: HTMLElement): (() => void) | undefined {
		if (!folded) return;
		const observer = new ResizeObserver(() => {
			tooTall = box.scrollHeight > box.clientHeight + 1;
		});
		observer.observe(box);
		if (box.firstElementChild !== null) observer.observe(box.firstElementChild);
		return () => observer.disconnect();
	}

	// It opens focused, at the height of what is already written.
	function openBox(opened: HTMLTextAreaElement): () => void {
		box = opened;
		fit(opened);
		opened.focus();
		return () => {
			box = null;
		};
	}
</script>

{#if draft === null && ticket.description === ''}
	<button type="button" class="add" bind:this={reopen} onclick={open}>Add a description</button>
{:else if draft === null}
	<!-- Not a button: the text can hold links, which may not sit in a button
		(Web 5.1). The Edit button below is the keyboard way (Web 5.2). -->
	<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
	<div
		class="description"
		class:folded
		class:faded={folded && tooTall}
		id="description-{ticket.id}"
		onfocusin={() => (unfolded = folds)}
		onclick={openFromText}
		{@attach measureFold}
	>
		<div><Markdown text={ticket.description} topHeading={2} /></div>
	</div>
	<div class="actions">
		{#if folds && tooTall}
			<SmallButton aria-controls="description-{ticket.id}" onclick={() => (unfolded = !unfolded)}>
				{unfolded ? 'Show less' : 'Show all'}
			</SmallButton>
		{/if}
		<!-- Named for what it does; the text is read out after the name. -->
		<SmallButton
			aria-label="Edit the description"
			bind:this={reopen}
			aria-describedby="description-{ticket.id}"
			onclick={open}
		>
			Edit
		</SmallButton>
	</div>
{:else}
	<label class="editing">
		<span class="visually-hidden">Description</span>
		<textarea
			bind:value={draft}
			maxlength={descriptionCharsMax}
			rows="1"
			placeholder="Add a description"
			disabled={saving}
			onkeydown={onBoxKey}
			oninput={(event) => fit(event.currentTarget)}
			onblur={save}
			aria-describedby="description-hint-{ticket.id}"
			{@attach openBox}></textarea>
	</label>
	<!-- The styles show one of the two: keys for a pointer that can hover, a
		tap for a touch screen, which has no Cmd or Esc key. -->
	<p class="hint" id="description-hint-{ticket.id}">
		<span class="keys">Cmd+Enter saves · Esc cancels</span>
		<span class="touch">Tap outside to save</span>
	</p>
{/if}

<style>
	/* The Markdown's own text size and line height, so the fold below is
	   three of its lines. */
	.description {
		max-width: 70ch;
		cursor: text;
		padding: 0 8px;
		font-size: 14px;
		line-height: 1.55;
		overflow-wrap: anywhere;
	}

	/* Folded, a long description shows its first three lines. A link below
	   the fold that takes focus unfolds it, so the box never scrolls itself
	   to show the link. */
	.folded {
		max-height: 3lh;
		overflow: hidden;
	}

	/* The last line fades out, so the cut reads as more to come. */
	.faded {
		mask-image: linear-gradient(to bottom, #000 40%, transparent);
	}

	.actions {
		display: flex;
		gap: 8px;
		margin: 8px 0 16px;
		padding: 0 8px;
	}

	.hint {
		margin: 6px 0 16px;
		padding: 0 8px;
		font-size: 12px;
		color: var(--text-muted);
	}

	.touch {
		display: none;
	}

	@media (hover: none) {
		.keys {
			display: none;
		}

		.touch {
			display: inline;
		}
	}

	/* Reads as a quiet line until it is clicked. */
	.add {
		display: block;
		box-sizing: border-box;
		width: 100%;
		max-width: 70ch;
		margin: 0 0 16px;
		padding: 6px 8px;
		border: none;
		border-radius: 6px;
		outline: 1px dashed transparent;
		outline-offset: -1px;
		background: none;
		font: inherit;
		font-size: 0.9rem;
		color: var(--text-muted);
		text-align: left;
		cursor: text;
		transition: outline-color var(--duration-short) var(--easing);
	}

	.add:hover,
	.add:focus-visible {
		outline-color: #8c959f;
	}

	/* The box starts at the same edge as the name, never past it. */
	.editing {
		display: block;
		max-width: 70ch;
		/* The raw text is edited a little smaller than the drawn Markdown, so
		   more of it fits in the box. */
		font-size: 0.9rem;
	}

	/* The box starts where the text it replaces starts; the solid outline
	   shows it is being edited. */
	textarea {
		display: block;
		box-sizing: border-box;
		width: 100%;
		padding: 6px 8px;
		border: none;
		border-radius: 6px;
		background: none;
		font: inherit;
		color: inherit;
		resize: none;
		/* It grows with the text up to about 60% of the window, then scrolls. */
		max-height: 60vh;
		overflow-y: auto;
		outline: 1px solid #59636e;
		outline-offset: -1px;
	}

	textarea::placeholder {
		color: var(--text-muted);
	}
</style>
