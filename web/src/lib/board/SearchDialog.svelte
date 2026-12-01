<!-- The search: a dialog over the page with a box, which finds tickets by
	their names, IDs, descriptions and comments as the operator types, and
	opens the one chosen. It closes on Escape and on a press outside it; its
	owner puts focus back where the search was opened from. -->
<script lang="ts">
	import type { SearchPage, SearchResult } from '../types';
	import {
		charCount,
		columnTitles,
		searchQueryCharsMax,
		searchQueryCharsMin,
		trimText
	} from '../types';
	import { failureMessage, isPageFault } from './edits';
	import MarkedText from './MarkedText.svelte';
	import Moment from './Moment.svelte';
	import CloseButton from './CloseButton.svelte';
	import Problem from './Problem.svelte';
	import { searchDialogId } from './search-keys';

	interface Props {
		// It runs one search on the board.
		search: (query: string) => Promise<SearchPage>;
		// It opens a result, and fails when it could not (the ticket is gone).
		onOpen: (result: SearchResult) => Promise<void>;
		onClose: () => void;
		// It hears a failure that is not a refusal, for the page to log.
		onFault: (error: unknown) => void;
	}

	let { search, onOpen, onClose, onFault }: Props = $props();

	// What the dialog shows under its box: nothing before there is enough to
	// search, the results of the last search (and whether it stopped at its
	// cap), or why it failed.
	type Shown =
		| { kind: 'short' }
		| { kind: 'results'; results: SearchResult[]; capped: boolean }
		| { kind: 'failed'; message: string };

	let query = $state('');
	let shown = $state<Shown>({ kind: 'short' });
	// It is the place of the chosen result.
	let active = $state(0);

	const results = $derived(shown.kind === 'results' ? shown.results : []);
	// A search that stopped at its cap may miss older matches.
	const cappedLine = 'Showing the newest matches only';
	// What a screen reader hears of the search as it changes: how many were
	// found, or nothing found, and whether it stopped at its cap. A failure is
	// read out as an alert.
	const status = $derived.by(() => {
		if (shown.kind === 'short' || shown.kind === 'failed') return '';
		const found = foundLine(results.length);
		return shown.capped ? `${found}. ${cappedLine}` : found;
	});

	function foundLine(count: number): string {
		if (count === 0) return 'Nothing found';
		return count === 1 ? '1 result' : `${count} results`;
	}
	// It is where the press that ends in a click began: a click that began
	// inside the panel and ended outside it (a text selection) is not a press
	// outside.
	let pressedOn: EventTarget | null = null;

	// The chosen result stays in sight as Up and Down move it.
	$effect(() => {
		document.getElementById(optionId(active))?.scrollIntoView({ block: 'nearest' });
	});
	const listId = 'search-results';

	// At most one search is under way. Typing meanwhile asks for one more
	// after it, for the text in the box then, so the results shown are always
	// those of the last text typed.
	let reading = false;
	let again = false;

	async function read(): Promise<void> {
		if (reading) {
			again = true;
			return;
		}
		reading = true;
		do {
			again = false;
			await readOnce(query);
		} while (again);
		reading = false;
	}

	// Runs the search for `text` and shows what it gives, unless the box has
	// changed since, when the next search shows instead.
	async function readOnce(text: string): Promise<void> {
		if (charCount(trimText(text)) < searchQueryCharsMin) {
			shown = { kind: 'short' };
			return;
		}
		try {
			const page = await search(text);
			if (again) return;
			shown = { kind: 'results', results: page.results, capped: page.capped };
			active = 0;
		} catch (error) {
			// A fault is reported even when a newer search hides its message.
			if (isPageFault(error)) onFault(error);
			if (again) return;
			const message = failureMessage(error, 'Something went wrong, and the search did not run.');
			shown = { kind: 'failed', message };
		}
	}

	// It says why the last result chosen did not open, or is null.
	let openFailure = $state<string | null>(null);
	// It is true while a chosen result opens, so a second choice waits.
	let opening = false;

	// Opens a result; when it cannot, the dialog stays and says why.
	async function open(result: SearchResult): Promise<void> {
		if (opening) return;
		opening = true;
		openFailure = null;
		try {
			await onOpen(result);
		} catch (error) {
			if (isPageFault(error)) onFault(error);
			openFailure = failureMessage(error, 'Something went wrong, and the ticket did not open.');
		} finally {
			opening = false;
		}
	}

	function onInput(event: Event): void {
		if (!(event.currentTarget instanceof HTMLInputElement)) return;
		query = event.currentTarget.value;
		openFailure = null;
		void read();
	}

	// Up and Down choose a result, and Enter opens the chosen one.
	function onKeyDown(event: KeyboardEvent): void {
		if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
			event.preventDefault();
			const step = event.key === 'ArrowDown' ? 1 : -1;
			active = Math.min(Math.max(active + step, 0), Math.max(results.length - 1, 0));
			return;
		}
		if (event.key !== 'Enter') return;
		event.preventDefault();
		const chosen = results[active];
		if (chosen !== undefined) void open(chosen);
	}

	// A close request other than Escape (which `onEscape` takes) cancels the
	// dialog; the owner closes it.
	function onCancel(event: Event): void {
		event.preventDefault();
		onClose();
	}

	// Escape closes the search and is marked as used, so a sidebar under it,
	// or the board's selection, does not take it as well (`escapeIsFree`).
	function onEscape(event: KeyboardEvent): void {
		if (event.key !== 'Escape') return;
		event.preventDefault();
		onClose();
	}

	// A press on the backdrop lands on the dialog itself, as its panel fills
	// the rest.
	function onPress(event: MouseEvent): void {
		if (event.target === event.currentTarget && pressedOn === event.currentTarget) onClose();
	}

	// A modal dialog gives focus to its first control as it opens: the box.
	function showModal(dialog: HTMLDialogElement): void {
		dialog.showModal();
	}

	function optionId(index: number): string {
		return `${listId}-${index}`;
	}
</script>

<dialog
	id={searchDialogId}
	class="search"
	aria-label="Search"
	{@attach showModal}
	oncancel={onCancel}
	onkeydown={onEscape}
	onclose={onClose}
	onmousedown={(event) => (pressedOn = event.target)}
	onclick={onPress}
>
	<div class="panel">
		<div class="box-row">
			<label class="visually-hidden" for="search-box">Search the board</label>
			<!-- `maxlength` counts UTF-16 units, so with emoji the box stops before
			the limit (in characters), never after it. -->
			<!-- A text box, not `type="search"`: the browser's own clear button
			would sit beside the Close button and look like it. `enterkeyhint`
			keeps the phone keyboard's Search key, and `autocomplete` is off, so
			the browser's list of past entries does not cover the results. -->
			<input
				id="search-box"
				type="text"
				enterkeyhint="search"
				autocomplete="off"
				role="combobox"
				aria-expanded={results.length > 0}
				aria-controls={results.length > 0 ? listId : null}
				aria-activedescendant={results.length > 0 ? optionId(active) : null}
				aria-autocomplete="list"
				maxlength={searchQueryCharsMax}
				placeholder="Search the board"
				value={query}
				oninput={onInput}
				onkeydown={onKeyDown}
			/>
			<!-- A phone has no Escape key, and the search fills its screen, so it
			has a Close button there. -->
			<span class="close-on-phone"><CloseButton label="Close the search" onclick={onClose} /></span>
		</div>
		<!-- Mounted always, so a screen reader hears each change of it; it shows
			only when nothing is found (with the cap's line if the search stopped
			there), and is for a screen reader only otherwise. A
			press on a result keeps focus in the box, so the keys still work
			after it. -->
		<p class="note" class:visually-hidden={status === '' || results.length > 0} role="status">
			{status}
		</p>
		{#if openFailure !== null}
			<div class="note"><Problem>{openFailure}</Problem></div>
		{/if}
		{#if shown.kind === 'failed'}
			<div class="note"><Problem>{shown.message}</Problem></div>
		{:else if results.length > 0}
			<ul id={listId} role="listbox" aria-label="Results">
				{#each results as result, index (result.ticketId)}
					{@const match = result.match}
					<!-- The box above takes the keys for the list (Up, Down and
						Enter), as a combobox does, so an option needs only the click. -->
					<!-- svelte-ignore a11y_click_events_have_key_events -->
					<li
						id={optionId(index)}
						role="option"
						aria-selected={index === active}
						tabindex="-1"
						class:active={index === active}
						onmousedown={(event) => event.preventDefault()}
						onclick={() => void open(result)}
					>
						<div class="title">
							<strong class="name">
								{#if match.in === 'name'}
									<MarkedText text={result.ticketName} marks={match.marks} />
								{:else}
									{result.ticketName}
								{/if}
							</strong>
							<span class="id">
								{#if match.in === 'id'}
									<MarkedText text={result.ticketId} marks={match.marks} />
								{:else}
									{result.ticketId}
								{/if}
							</span>
							<span class="stage">{columnTitles[result.column]}</span>
						</div>
						{#if match.in === 'description'}
							<div class="where">
								Description: <MarkedText text={match.text} marks={match.marks} />
							</div>
						{:else if match.in === 'comment'}
							<div class="where">
								Comment, <Moment at={match.at} />: <MarkedText
									text={match.text}
									marks={match.marks}
								/>
							</div>
						{/if}
					</li>
				{/each}
			</ul>
		{/if}
		<!-- Under results, the cap's line is for the eye: the status above says
			it to a screen reader. With nothing found, the status shows it. -->
		{#if shown.kind === 'results' && shown.capped && results.length > 0}
			<p class="note" aria-hidden="true">{cappedLine}</p>
		{/if}
		<p class="keys" aria-hidden="true">↑ ↓ to choose · Enter to open · Esc to close</p>
	</div>
</dialog>

<style>
	/* The dialog sits near the top, over a dimmed page; its panel fills it,
	   so a press on the dialog itself is a press on the backdrop. */
	.search {
		--corner: 10px;
		width: min(640px, calc(100vw - 32px));
		margin: 72px auto auto;
		padding: 0;
		border: 0;
		border-radius: var(--corner);
		box-shadow: 0 12px 40px rgb(31 35 40 / 0.3);
	}

	.search::backdrop {
		background: rgb(31 35 40 / 0.32);
	}

	.panel {
		display: flex;
		flex-direction: column;
		max-height: calc(100vh - 144px);
	}

	.box-row {
		display: flex;
		align-items: center;
		border-bottom: 1px solid var(--line);
	}

	input {
		box-sizing: border-box;
		flex: 1;
		min-width: 0;
		padding: 14px 16px;
		border: 0;
		/* The box fills the dialog's top, and the dialog clips what it holds
		   to its rounded corners, so the box is rounded as much there and its
		   focus ring is not cut at the corners. */
		border-radius: var(--corner) var(--corner) 0 0;
		font: inherit;
		font-size: 16px;
		color: inherit;
	}

	input:focus-visible {
		outline: 2px solid var(--link);
		outline-offset: -2px;
	}

	ul {
		margin: 0;
		padding: 0;
		overflow-y: auto;
		list-style: none;
	}

	li {
		padding: 10px 16px;
		border-bottom: 1px solid #eef0f2;
		font-size: 14px;
		cursor: pointer;
	}

	li.active {
		background: #ddf4ff;
	}

	.title {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 6px;
	}

	.id {
		color: var(--text-muted);
	}

	.stage {
		padding: 0 6px;
		border: 1px solid #d0d7de;
		border-radius: 10px;
		font-size: 11px;
		color: var(--text-muted);
	}

	/* A description or comment match shows on one line, cut at its end. */
	.where {
		margin-top: 2px;
		overflow: hidden;
		font-size: 12px;
		color: var(--text-muted);
		white-space: nowrap;
		text-overflow: ellipsis;
	}

	.note {
		margin: 0;
		padding: 12px 16px;
		font-size: 14px;
		color: var(--text-muted);
	}

	.keys {
		margin: 0;
		padding: 8px 16px;
		background: #f6f8fa;
		font-size: 12px;
		color: var(--text-muted);
	}

	.close-on-phone {
		display: none;
	}

	/* On a phone the search fills the screen, with its Close button, and no
	   line about keys a phone does not have. */
	@media (max-width: 699px) {
		.search {
			/* The dialog is fixed, so 100% is the window without a scrollbar. */
			width: 100%;
			max-width: none;
			height: 100dvh;
			max-height: none;
			margin: 0;
			--corner: 0;
		}

		.panel {
			height: 100%;
			max-height: none;
		}

		.close-on-phone {
			display: flex;
			padding-right: 8px;
		}

		.keys {
			display: none;
		}
	}
</style>
