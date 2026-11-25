<script lang="ts">
	import { whenShown } from './when-shown';
	import { tick, untrack } from 'svelte';
	import type { Ticket } from '../types';
	import { commentCharsMax } from '../types';
	import type { CommentPages } from './comment-pages';
	import { commentsSidebarId, commentsSidebarWidth, oldestFirst } from './comment-pages';
	import { displayTime } from './dates';
	import type { OnEdit } from './edits';
	import Markdown from './Markdown.svelte';
	import SendBox from './SendBox.svelte';
	import Sidebar from './Sidebar.svelte';

	interface Props {
		ticket: Ticket;
		// The pages loaded of this ticket's comments and those of every ticket
		// below it, or null while none are; each comment names its ticket.
		pages: CommentPages | null;
		// How many comments there are, loaded or not.
		count: number;
		// Asks for the next older page, when there is one.
		onMore: () => void;
		// What is typed in the box. The view keeps it, so it is still there
		// when the sidebar opens again, and hears every change.
		text: string;
		onText: (text: string) => void;
		onEdit: OnEdit;
		onOpen: (id: string) => void;
		onClose: () => void;
	}

	let { ticket, pages, count, onMore, text, onText, onEdit, onOpen, onClose }: Props = $props();

	// The loaded comments, oldest first, with the newest next to the box.
	const shown = $derived(pages === null ? [] : oldestFirst(pages));
	let list = $state<HTMLOListElement | null>(null);

	// The oldest comment shown at the last update, to tell when an older page
	// goes in above the others.
	let oldestShown: string | undefined;

	// An older page goes in above what the operator is reading, so the list
	// keeps its distance from the bottom, where they were, instead of jumping.
	$effect.pre(() => {
		const oldest = shown[0]?.id;
		const before = oldestShown;
		oldestShown = oldest;
		if (list === null || before === undefined || oldest === before) return;
		const fromBottom = list.scrollHeight - list.scrollTop;
		void tick().then(() => {
			if (list !== null) list.scrollTop = list.scrollHeight - fromBottom;
		});
	});

	// When the oldest loaded comment scrolls into view within the list, the
	// sidebar asks for the next older page.
	$effect(() => {
		const oldest = shown[0];
		if (pages === null || pages.next === null || list === null || oldest === undefined) return;
		const watched = list.querySelector(`[data-comment="${oldest.id}"]`);
		if (watched === null) return;
		return whenShown(watched, list, onMore);
	});
	// It is true while a comment is being added, so a second press can't add it twice.
	let sending = $state(false);

	async function add(): Promise<void> {
		if (sending) return;
		sending = true;
		const sent = text;
		const added = await onEdit({ kind: 'addComment', ticketId: ticket.id, text: sent });
		sending = false;
		if (!added) return;
		// Anything typed while it was being added is the next comment, so it stays.
		if (text === sent) onText('');
		await tick();
		toNewest();
	}

	// The newest comment is at the bottom, next to the box.
	function toNewest(): void {
		if (list === null) return;
		list.scrollTop = list.scrollHeight;
	}

	// A box that grows, or the Add button showing, makes the list shorter, so
	// a list that was at the newest comment stays there instead of sliding
	// under the box. Both change only after the update, so it waits.
	async function onBoxText(typed: string): Promise<void> {
		const atNewest = list !== null && list.scrollHeight - list.scrollTop - list.clientHeight < 1;
		onText(typed);
		await tick();
		if (atNewest) toNewest();
	}
</script>

<Sidebar
	id={commentsSidebarId}
	title="Comments"
	{count}
	closeLabel="Close the comments"
	width={commentsSidebarWidth}
	{onClose}
>
	<div class="comments">
		{#if shown.length > 0}
			<!-- It scrolls on its own, between the heading and the box. -->
			<ol
				class="list"
				{@attach (opened) => {
					// It sets the list it then reads, so it must not run again for that.
					untrack(() => {
						list = opened;
						toNewest();
					});
					// The list goes when the last comment is deleted, so it lets go of it.
					return () => {
						list = null;
					};
				}}
			>
				{#each shown as comment (comment.id)}
					<li class="comment" data-comment={comment.id}>
						<p class="meta">
							<time datetime={comment.at}>{displayTime(comment.at)}</time>
							{#if comment.ticketId !== ticket.id}
								<!-- Written on a ticket below this one: its name opens it. -->
								<span class="on"
									>on <button
										type="button"
										class="sub-ticket"
										onclick={() => onOpen(comment.ticketId)}>{comment.ticketName}</button
									>
									<span class="id">{comment.ticketId}</span></span
								>
							{/if}
							<button
								type="button"
								class="remove"
								aria-label="Delete the comment of {displayTime(comment.at)} on {comment.ticketName}"
								aria-describedby="comment-{comment.id}"
								title="Delete"
								onclick={() => onEdit({ kind: 'removeComment', commentId: comment.id })}
							>
								<svg viewBox="0 0 16 16" width="12" height="12" aria-hidden="true">
									<path
										d="M6 2h4l.5 1H13v1.5H3V3h2.5L6 2zm-2 3.5h8l-.6 8a1 1 0 0 1-1 .9H5.6a1 1 0 0 1-1-.9l-.6-8z"
										fill="currentColor"
									/>
								</svg>
							</button>
						</p>
						<div class="text" id="comment-{comment.id}">
							<Markdown text={comment.text} topHeading={3} />
						</div>
					</li>
				{/each}
			</ol>
		{/if}
		<div class="bottom">
			<SendBox
				label="Write a comment"
				placeholder="Write a comment"
				maxlength={commentCharsMax}
				action="Add"
				{text}
				onText={onBoxText}
				busy={sending}
				onSend={() => void add()}
			/>
		</div>
	</div>
</Sidebar>

<style>
	/* The panel fills its sidebar under the sidebar's header: the box at the
	   bottom like a chat, and above it the list, which scrolls on its own. */
	.comments {
		flex: 1;
		min-height: 0;
		display: flex;
		flex-direction: column;
		min-width: 0;
		font-size: 0.9rem;
	}

	/* It is pushed to the bottom even when there is no list above it. */
	.bottom {
		margin-top: auto;
		padding: 12px 16px;
		border-top: 1px solid #d8dee4;
	}

	.list {
		flex: 1;
		min-height: 0;
		display: flex;
		flex-direction: column;
		gap: 14px;
		margin: 0;
		padding: 12px 16px;
		overflow-y: auto;
		list-style: none;
	}

	.meta {
		display: flex;
		gap: 6px;
		align-items: baseline;
		margin: 0 0 4px;
		font-size: 12px;
		color: #59636e;
	}

	/* The time stays on one line; a long name wraps instead. */
	time {
		flex: none;
	}

	.sub-ticket {
		padding: 0;
		border: none;
		background: none;
		font: inherit;
		color: #0969da;
		cursor: pointer;
	}

	.sub-ticket:hover {
		text-decoration: underline;
	}

	/* The trash icon shows only while the comment is hovered or it has focus. */
	.remove {
		display: flex;
		margin-left: auto;
		padding: 2px;
		border: none;
		border-radius: 4px;
		background: none;
		color: #59636e;
		cursor: pointer;
		opacity: 0;
		transition: opacity var(--duration-short) var(--easing);
	}

	.comment:hover .remove,
	.remove:focus-visible {
		opacity: 1;
	}

	@media (hover: none) {
		.remove {
			opacity: 1;
		}
	}

	.remove:hover {
		color: #cf222e;
	}

	.text {
		overflow-wrap: anywhere;
	}
</style>
