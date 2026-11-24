<script lang="ts">
	import { untrack } from 'svelte';
	import { fly, slide } from 'svelte/transition';
	import Board from '../lib/board/Board.svelte';
	import { levelFrom, withPage } from '../lib/board/level';
	import PageHeader from '../lib/board/PageHeader.svelte';
	import TicketView from '../lib/board/TicketView.svelte';
	import type { BoardData, Edit, PageData } from '../lib/board/edits';
	import { failureMessage, isPageFault, send } from '../lib/board/edits';
	import { getApi, getToday } from '../lib/context';
	import { durationLong, durationShort, easing, motion } from '../lib/motion';
	import type { Column, Level } from '../lib/types';
	import { ApiError, isTicketId } from '../lib/types';

	const api = getApi();
	const today = getToday();

	type Load = { status: 'loading' } | { status: 'loaded'; data: PageData } | { status: 'failed' };

	let load = $state<Load>({ status: 'loading' });
	// It holds the last refusal, failure or notice, until a change works or it is
	// dismissed.
	let message = $state<string | null>(null);
	// Whether a ticket's comments sidebar is open; kept here, so it stays open
	// when a tagged comment's ticket is opened from it.
	let commentsOpen = $state(false);

	// The open ticket lives in the address (`#TL-1`), so the browser's back
	// button returns to all tickets.
	let openId = $state(location.hash.slice(1));

	$effect(() => {
		const follow = () => {
			openId = location.hash.slice(1);
			// Back on all tickets, the next ticket opens without its comments.
			if (openId === '') commentsOpen = false;
		};
		window.addEventListener('hashchange', follow);
		return () => window.removeEventListener('hashchange', follow);
	});

	// Opens a ticket, or all tickets when null, through the address.
	function open(id: string | null): void {
		location.hash = id ?? '';
	}

	// The ticket whose level is shown, or undefined at the top level.
	const openTicket = $derived(
		load.status === 'loaded' ? (load.data.level.parent ?? undefined) : undefined
	);

	// This is what a later read that fails says. It goes once a read works again.
	const refreshFailed = 'Could not refresh the board; it may be out of date.';

	// How many changes this page has applied. A read that sees the count move
	// while it was under way may hold the board as it was before the change,
	// so its answer is dropped and the board is read again.
	let changesApplied = 0;

	// Reads the level the address names, or the top level for an address that
	// names no ticket on the board: one that is not a ticket ID, or a ticket
	// no longer there.
	async function readLevel(id: string): Promise<Level> {
		if (!isTicketId(id)) return api.getLevel(null);
		try {
			return await api.getLevel(id);
		} catch (error) {
			// Any other refusal is a page fault, which the read reports and logs.
			if (!(error instanceof ApiError && error.code === 'not_found')) throw error;
			return api.getLevel(null);
		}
	}

	// Whether the board the comments sidebar reads must be read again: at the
	// first read, and after the `Api` reports a change elsewhere. Opening
	// another ticket reads only its level.
	let boardStale = true;

	// Reads what the page shows and replaces its data: the open level, and the
	// sidebar's board when it is stale. Nothing is remounted, so open editors,
	// the open sidebar and scroll positions stay. A first read that fails, or
	// the read of a ticket being opened, leaves nothing to show; a later one
	// keeps what is shown and says the board may be out of date. Gives whether
	// the read must be done again.
	async function readPage(): Promise<boolean> {
		const changesBefore = changesApplied;
		const id = openId;
		const withBoard = boardStale || load.status !== 'loaded';
		boardStale = false;
		try {
			const [level, board] = await Promise.all([
				readLevel(id),
				withBoard ? readBoard() : Promise.resolve(null)
			]);
			// A change made, or another ticket opened, meanwhile makes this read stale.
			if (changesApplied !== changesBefore || openId !== id) {
				boardStale ||= withBoard;
				return true;
			}
			const kept = load.status === 'loaded' ? load.data.board : null;
			const shownBoard = board ?? kept;
			if (shownBoard === null) return true;
			const wasOpen = openTicket;
			load = { status: 'loaded', data: { level: levelFrom(level), board: shownBoard } };
			levelReads += 1;
			if (message === refreshFailed) message = null;
			// The open ticket was removed elsewhere: the page says so and goes to all
			// tickets, rather than showing them with no word.
			// Its address leaves the history, so the back button never returns to it.
			if (wasOpen !== undefined && wasOpen.id === id && level.parent === null) {
				message = `${wasOpen.id} was removed elsewhere.`;
				location.replace('#');
			}
		} catch (error) {
			boardStale ||= withBoard;
			const shownId = openTicket?.id ?? '';
			// Nothing shown, or not the level the address now names: there is no
			// view to keep.
			if (load.status !== 'loaded' || (isTicketId(id) && id !== shownId)) {
				console.error(error);
				load = { status: 'failed' };
				return false;
			}
			if (isPageFault(error)) console.error(error);
			message = refreshFailed;
		}
		return false;
	}

	// Reads every ticket and every comment, which the comments sidebar reads.
	async function readBoard(): Promise<BoardData> {
		const [tickets, comments] = await Promise.all([api.listTickets(), api.listAllComments()]);
		return { tickets, comments };
	}

	// At most one read is under way. A request meanwhile asks for one more
	// read after it, so a burst of changes costs two reads, and the last one
	// starts after the last change.
	let reading: 'idle' | 'under way' | 'under way, then again' = 'idle';

	async function requestRead(): Promise<void> {
		if (reading !== 'idle') {
			reading = 'under way, then again';
			return;
		}
		do {
			reading = 'under way';
			if (await readPage()) reading = 'under way, then again';
		} while (reading === 'under way, then again');
		reading = 'idle';
	}

	// The page reads the open level each time one opens, and again whenever
	// the `Api` reports that the board may have changed elsewhere.
	$effect(() => {
		void openId;
		// The read itself looks at what is shown, which must not start another.
		untrack(() => void requestRead());
	});
	$effect(() =>
		api.watch(() => {
			boardStale = true;
			void requestRead();
		})
	);

	// The pages being read, by level read, column and cursor, so each is asked
	// for once; a level read again can ask for its columns' next pages anew.
	const pagesUnderWay = new Set<string>();
	// How many times a level was read, which names each read in that key.
	let levelReads = 0;

	// This is what a failed page says. It goes once a page loads.
	const moreFailed = 'Something went wrong loading more tickets.';

	// Reads the next page of `column` of the open level and adds it. A page
	// that lands after another level opened, or after the column's cursor
	// changed, no longer fits and is dropped. A failed page says why; the
	// column asks again when its watched card next scrolls into view.
	async function loadMore(column: Column): Promise<void> {
		if (load.status !== 'loaded') return;
		const level = load.data.level;
		const after = level.columns[column].next;
		if (after === null) return;
		const parent = level.parent === null ? null : level.parent.id;
		const key = `${levelReads} ${column} ${after}`;
		if (pagesUnderWay.has(key)) return;
		pagesUnderWay.add(key);
		try {
			const page = await api.listColumn(parent, column, after);
			if (load.status !== 'loaded') return;
			const levelNow = load.data.level;
			const parentNow = levelNow.parent === null ? null : levelNow.parent.id;
			if (parentNow !== parent || levelNow.columns[column].next !== after) return;
			load = { status: 'loaded', data: { ...load.data, level: withPage(levelNow, column, page) } };
			if (message === moreFailed) message = null;
		} catch (error) {
			if (isPageFault(error)) console.error(error);
			// A read saves nothing, so only a refusal has words of its own.
			message = error instanceof ApiError ? failureMessage(error) : moreFailed;
		} finally {
			pagesUnderWay.delete(key);
		}
	}

	// The one place board changes are made: send the edit, then apply what the
	// `Api` returned. Resolves to whether the change was saved.
	async function edit(change: Edit): Promise<boolean> {
		try {
			const apply = await send(api, change);
			if (load.status === 'loaded') {
				load = { status: 'loaded', data: apply(load.data) };
			}
			changesApplied++;
			message = null;
			return true;
		} catch (error) {
			if (isPageFault(error)) console.error(error);
			message = failureMessage(error);
			return false;
		}
	}
</script>

<!-- The tab is named after the open ticket, so several open tabs can be told apart. -->
<svelte:head>
	<title>{openTicket === undefined ? 'Ticket Board' : `${openTicket.name} · Ticket Board`}</title>
</svelte:head>

<main>
	{#if load.status === 'failed'}
		<p class="status" role="alert">Something went wrong loading the board.</p>
	{:else if load.status === 'loading'}
		<p class="status">Loading the board…</p>
	{:else}
		{#if message !== null}
			<div
				class="message"
				role="alert"
				transition:slide={{ duration: motion(durationShort), easing }}
			>
				<p>{message}</p>
				<button type="button" onclick={() => (message = null)}>Dismiss</button>
			</div>
		{/if}
		{#if openTicket === undefined}
			<div class="view" in:fly={{ y: 8, duration: motion(durationLong), easing }}>
				<PageHeader steps={[]} current={null} actions={null} />
				<div class="board-area">
					<Board level={load.data.level} {today} onEdit={edit} onOpen={open} onMore={loadMore} />
				</div>
			</div>
		{:else}
			<!-- A fresh view for each ticket, so nothing typed for one (an open editor,
			     a half-filled form) carries over to the next. -->
			{#key openTicket.id}
				<div class="view" in:fly={{ y: 8, duration: motion(durationLong), easing }}>
					<TicketView
						ticket={openTicket}
						level={load.data.level}
						tickets={load.data.board.tickets}
						comments={load.data.board.comments}
						{today}
						onEdit={edit}
						onOpen={open}
						{commentsOpen}
						onComments={(next) => (commentsOpen = next)}
						onMore={loadMore}
					/>
				</div>
			{/key}
		{/if}
	{/if}
</main>

<style>
	/* The page is as high as the window; the views inside scroll their own
	   parts, so the header stays in place. */
	main {
		box-sizing: border-box;
		display: flex;
		flex-direction: column;
		height: 100dvh;
	}

	/* Each view slides in when it opens and fills the rest of the window. */
	.view {
		flex: 1;
		display: flex;
		flex-direction: column;
		min-width: 0;
		min-height: 0;
	}

	.message {
		display: flex;
		gap: 12px;
		align-items: center;
		background: #fff1f0;
		border: 1px solid #cf222e;
		border-radius: 6px;
		padding: 4px 12px;
		margin: 12px 16px;
	}

	/* The loading and failure lines sit inside the page's margin. */
	.status {
		margin: 16px 20px;
	}

	.board-area {
		flex: 1;
		min-height: 0;
		display: flex;
		padding: 16px 20px;
	}

	/* On a narrow screen the page scrolls as a whole. */
	@media (max-width: 699px) {
		main {
			height: auto;
			min-height: 100dvh;
		}

		.board-area {
			padding: 12px;
		}
	}
</style>
