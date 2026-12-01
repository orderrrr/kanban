<script lang="ts">
	import { tick, untrack } from 'svelte';
	import { fly, slide } from 'svelte/transition';
	import Board from '../lib/board/Board.svelte';
	import type { CommentPages } from '../lib/board/comment-pages';
	import { commentPagesFrom, withOlderPage } from '../lib/board/comment-pages';
	import type { LevelState, ShownCard } from '../lib/board/level';
	import { levelFrom, parentOf, withFirstCards, withPage } from '../lib/board/level';
	import { reloadPage } from '../lib/board/reload';
	import DecisionsButton from '../lib/board/DecisionsButton.svelte';
	import type { DecisionPaneState } from '../lib/board/decisions';
	import {
		decisionsPaneId,
		paneOpened,
		reachesCursor,
		withDecisionPage,
		withTab,
		withTabRead
	} from '../lib/board/decisions';
	import { closeKeepingFocus, focusOpener } from '../lib/board/overlay-keys';
	import DecisionPane from '../lib/board/DecisionPane.svelte';
	import SmallButton from '../lib/board/SmallButton.svelte';
	import type { DecisionPage, DecisionTab } from '../lib/types';
	import { decisionTabs } from '../lib/types';
	import PageHeader from '../lib/board/PageHeader.svelte';
	import { opensSearch, searchDialogId } from '../lib/board/search-keys';
	import SearchButton from '../lib/board/SearchButton.svelte';
	import SearchDialog from '../lib/board/SearchDialog.svelte';
	import TicketView from '../lib/board/TicketView.svelte';
	import { MediaQuery } from 'svelte/reactivity';
	import { phoneQuery } from '../lib/board/layout';
	import type { Edit, PageData } from '../lib/board/edits';
	import {
		editFailureMessage,
		failureMessage,
		isPageFault,
		readsComments,
		send
	} from '../lib/board/edits';
	import { getApi, getToday } from '../lib/context';
	import { durationLong, durationShort, easing, motion } from '../lib/motion';
	import type { Column, ColumnPage, Level, SearchResult, Ticket } from '../lib/types';
	import { columnFirstCardsMax, columns, levelPageCards } from '../lib/types';
	import { ApiError, commentNumber, isTicketId } from '../lib/types';

	const api = getApi();
	const today = getToday();

	// A failed load says why: a refusal in its own words, anything else as one
	// plain sentence.
	type Load =
		| { status: 'loading' }
		| { status: 'loaded'; data: PageData }
		| { status: 'failed'; why: string };

	let load = $state<Load>({ status: 'loading' });
	// It says where a message came from: a kind of read that failed, which a
	// later read of the same kind takes away; an edit that failed while the
	// board was not live, which a stream that opens, or an edit that works,
	// takes away; or anything else, which stays.
	type MessageSource =
		'comments read' | 'column read' | 'decisions read' | 'edit while not live' | 'other';
	// It holds the last refusal, failure or notice. A change that works takes
	// away an edit's refusal or failure, or a notice. A read that works takes
	// away a failed read of its kind (see `clearMessageFrom`), and a failed
	// read of comments also goes when the sidebar closes or its ticket
	// changes. Dismiss takes away whatever shows.
	let message = $state<{ text: string; from: MessageSource } | null>(null);
	// It holds what a failed read of the level said, apart from the message, so
	// no other message can take it away: only a level read that works, or
	// Dismiss, does. It shows whenever no other message does.
	let levelFailure = $state<string | null>(null);
	const shownMessage = $derived(message?.text ?? levelFailure);

	// Dismiss takes away the message shown; a failed level read under it then
	// shows, and a second Dismiss takes that away.
	function dismiss(): void {
		if (message !== null) message = null;
		else levelFailure = null;
	}
	// It is true while a ticket's comments sidebar is open. The page keeps it,
	// so the sidebar stays open when a tagged comment's ticket is opened from it.
	let commentsOpen = $state(false);
	// It holds the decisions pane, or null while the pane is closed. It and the
	// comments sidebar lie in one place over the board, so one opening closes
	// the other; both close in one way (see `Sidebar.svelte`).
	let decisionPane = $state<DecisionPaneState | null>(null);

	// It is true while the decisions pane shows the open level, as the header's
	// button opened it (a card opens it on its own ticket).
	const levelDecisionsOpen = $derived(decisionPane?.scope.of === 'level');

	// Closes the decisions pane, and takes away what a failed read of it said.
	function closeDecisions(): void {
		decisionPane = null;
		clearMessageFrom('decisions read');
	}

	// Opens the decisions pane on the open level, or closes it when it shows
	// the open level already. A pane on a card's ticket gives way to the level.
	function toggleDecisions(): void {
		if (levelDecisionsOpen || load.status !== 'loaded') {
			closeDecisions();
			return;
		}
		decisionPane = paneOpened({ of: 'level', ticketId: parentOf(load.data.level) });
		commentsOpen = false;
	}

	// Opens the decisions pane on a card's ticket and every ticket below it,
	// read afresh, in place of what the pane showed.
	function openCardDecisions(card: ShownCard): void {
		decisionPane = paneOpened({ of: 'card', ticketId: card.id, ticketName: card.name });
		commentsOpen = false;
	}

	// The open ticket lives in the address (`#TL-1`), so the browser's back
	// button returns to all tickets.
	let openId = $state(location.hash.slice(1));

	$effect(() => {
		const follow = () => {
			openId = location.hash.slice(1);
			// Back on all tickets, the next ticket opens without its comments.
			if (openId === '') commentsOpen = false;
			// A pane on the level follows to another level now open, read afresh,
			// on the tab it showed.
			const levelId = openId === '' ? null : openId;
			if (decisionPane?.scope.of === 'level' && decisionPane.scope.ticketId !== levelId) {
				decisionPane = withTab(paneOpened({ of: 'level', ticketId: levelId }), decisionPane.tab);
			}
			// A failed read of comments is about the sidebar as it was. It goes,
			// but the sidebar is marked, so it is read again if the address comes
			// back to it.
			if (message?.from === 'comments read') commentsStale = true;
			clearMessageFrom('comments read');
		};
		window.addEventListener('hashchange', follow);
		return () => window.removeEventListener('hashchange', follow);
	});

	// Opens a ticket, or all tickets when null, through the address.
	function open(id: string | null): void {
		location.hash = id ?? '';
	}

	// The ticket's level that is shown, and its ticket, or undefined at the top
	// level.
	const openLevel = $derived(
		load.status === 'loaded' && load.data.level.parent !== null ? load.data.level : undefined
	);
	const openTicket = $derived(openLevel?.parent);

	// On a phone the page scrolls as a whole on every view, as its styles say.
	const phone = new MediaQuery(phoneQuery);

	// This is what a first read that fails says, unless it was refused.
	const loadFailed = 'Something went wrong loading the board.';

	// Gives what a failed read says: a refusal in its own words (Web 4.2), or
	// `otherwise`.
	function failureText(error: unknown, otherwise: string): string {
		return error instanceof ApiError ? failureMessage(error) : otherwise;
	}

	// Shows what a failed read of kind `from` says; a page fault is logged too.
	function showReadFailure(error: unknown, otherwise: string, from: MessageSource): void {
		if (isPageFault(error)) console.error(error);
		message = { text: failureText(error, otherwise), from };
	}

	// It takes away the message when it came from `from`, and leaves any other
	// message in place.
	function clearMessageFrom(from: MessageSource): void {
		if (message?.from === from) message = null;
	}

	// This is what a later read that fails says. It goes once a read works again.
	const refreshFailed = 'Could not refresh the board; it may be out of date.';
	// This is what an edit that fails while the board is not live says.
	const editNotReached = "Can't reach the server, and the change was not saved.";

	// How many changes this page has applied. A read that sees the count move
	// while it was under way may hold the board as it was before the change,
	// so its answer is dropped and the board is read again.
	let changesApplied = 0;

	// It says why an address named no ticket on the board.
	type Missing = 'not a ticket ID' | 'not on the board';
	// It holds the level read for the address. When the address named no
	// ticket, the level is the top level and `missing` says why. `missing` is
	// null when the level is the one the address names. An empty address
	// names all tickets, so it is not missing.
	type LevelRead = { level: Level; missing: Missing | null };

	// Reads the level the address names, or the top level for an address that
	// names no ticket on the board: one that is not a ticket ID, or a ticket
	// no longer there.
	async function readLevel(id: string): Promise<LevelRead> {
		if (id === '') return { level: await api.getLevel(null), missing: null };
		if (!isTicketId(id)) return { level: await api.getLevel(null), missing: 'not a ticket ID' };
		try {
			return { level: await api.getLevel(id), missing: null };
		} catch (error) {
			// Any other refusal is a page fault, which the read reports and logs.
			if (!(error instanceof ApiError && error.code === 'not_found')) throw error;
			return { level: await api.getLevel(null), missing: 'not on the board' };
		}
	}

	// Gives what the page says of address `id`, which named no ticket for the
	// reason `missing`, or that was the open ticket and was removed elsewhere.
	function missingText(id: string, missing: Missing, removedElsewhere: boolean): string {
		if (missing === 'not a ticket ID') return 'That address names no ticket.';
		if (removedElsewhere) return `${id} was removed elsewhere.`;
		return `${id} is not on the board.`;
	}

	// Reads the open level and replaces it. Nothing is remounted, so open
	// editors, the open sidebar and scroll positions stay. A first read that
	// fails, or the read of a ticket being opened, leaves nothing to show; a
	// later one keeps what is shown and says the board may be out of date.
	// Gives whether the read must be done again.
	async function readPage(): Promise<boolean> {
		const changesBefore = changesApplied;
		const id = openId;
		try {
			const shown = load.status === 'loaded' ? load.data.level : null;
			const firstCards = readFirstCards(shown, id);
			const read = await readLevel(id);
			const level = await readLoadedPages(levelFrom(read.level), shown, firstCards);
			// A change made, another ticket opened, or a page loaded by scrolling
			// meanwhile makes this read stale.
			if (changesApplied !== changesBefore || openId !== id) return true;
			const levelNow = load.status === 'loaded' ? load.data.level : null;
			if (levelNow !== shown && levelNow !== null && parentOf(levelNow) === parentOf(level)) {
				return true;
			}
			const wasOpen = openTicket;
			const comments = load.status === 'loaded' ? load.data.comments : null;
			load = { status: 'loaded', data: { level, comments } };
			levelReads += 1;
			// The level replaces every column and its cursor, so a failed column
			// page goes with a failed level read.
			levelFailure = null;
			clearMessageFrom('column read');
			// The sidebar's pages are read again when they were marked (see
			// `commentsStale`), within this queue, so a burst costs two reads of
			// them too.
			// A sidebar that shows another ticket now is read by the sidebar
			// effect, so only one that kept its ticket is read here.
			if (commentsStale) {
				commentsStale = false;
				if (sidebarTicket !== null && sidebarTicket === wasOpen?.id) {
					await readComments(sidebarTicket, sidebarPages);
				}
			}
			await readDecisionsIfStale();
			// An address that names no ticket shows all tickets with a word why,
			// never with none: the open ticket was removed elsewhere, or the address
			// was wrong from the start. The address leaves the history, so the back
			// button never returns to it.
			if (read.missing !== null) {
				const text = missingText(id, read.missing, wasOpen?.id === id);
				message = { text, from: 'other' };
				location.replace('#');
			}
		} catch (error) {
			const shownId = openTicket?.id ?? '';
			// Nothing shown, or not the level the address now names: there is no
			// view to keep.
			if (load.status !== 'loaded' || (isTicketId(id) && id !== shownId)) {
				console.error(error);
				load = {
					status: 'failed',
					why: failureText(error, loadFailed)
				};
				return false;
			}
			if (isPageFault(error)) console.error(error);
			levelFailure = failureText(error, refreshFailed);
			// The pane is read even so: after a decide or a reopen it waits for
			// this read, so its decision never shows active again under its old tab.
			await readDecisionsIfStale();
		}
		return false;
	}

	// Reads the decisions pane again when it was marked (see `decisionsStale`),
	// in the level's queue as the comments are, so its counts follow the
	// header's.
	async function readDecisionsIfStale(): Promise<void> {
		if (!decisionsStale) return;
		decisionsStale = false;
		await readDecisionsAgain();
	}

	// What `readFirstCards` gives: for each column, in the order of `columns`,
	// its first cards read again, or null for a column the level read covers;
	// or the failure of one of those reads.
	type FirstCards = { pages: (ColumnPage | null)[] } | { failure: unknown };

	// Reads again, in one request each, the first cards of each column of
	// `shown` that holds more than the level's first page: as many as it
	// loaded, or up to `columnFirstCardsMax` when it was loaded to its end. The
	// reads need no cursor, so they go side by side with the level read of
	// address `id`, which makes a re-read one round trip for a column within
	// the cap. Null when nothing is shown, or `id` names another level than
	// `shown`. The promise never rejects: a failure is kept, so that a read
	// whose level read gives another level, as when the open ticket was
	// removed, drops it with the reads.
	function readFirstCards(shown: LevelState | null, id: string): Promise<FirstCards> | null {
		// The level `readLevel` reads for `id`, unless the ticket is not there.
		const parent = isTicketId(id) ? id : null;
		if (shown === null || parentOf(shown) !== parent) return null;
		const reads = columns.map((column) => {
			const loaded = shown.columns[column];
			if (loaded.cards.length <= levelPageCards) return null;
			const wanted = wantedAgain(loaded.cards.length, loaded.next);
			return api.listColumnFirst(parent, column, Math.min(wanted, columnFirstCardsMax));
		});
		return Promise.all(reads).then(
			(pages) => ({ pages }),
			(failure: unknown) => ({ failure })
		);
	}

	// Reads `level`'s columns again as far as `shown` had loaded them, when it
	// is the same level read again, so a change never shortens a column the
	// operator scrolled; a column shown to its end is read to its end, so a
	// card added there shows. A column's first cards come from `firstCards`;
	// a column loaded further than they reach goes on a page at a time. The
	// columns are read side by side.
	async function readLoadedPages(
		level: LevelState,
		shown: LevelState | null,
		firstCards: Promise<FirstCards> | null
	): Promise<LevelState> {
		if (shown === null || parentOf(shown) !== parentOf(level)) return level;
		let firstRead = level;
		const first = firstCards === null ? null : await firstCards;
		if (first !== null && 'failure' in first) throw first.failure;
		for (const [index, column] of columns.entries()) {
			const page = first?.pages[index] ?? null;
			if (page === null) continue;
			if (stuck(page.cards.length, page.next, null)) throw new Error(noProgressFault);
			firstRead = withFirstCards(firstRead, column, page);
		}
		const pages = await Promise.all(
			columns.map((column) => {
				const loaded = shown.columns[column];
				const wanted = wantedAgain(loaded.cards.length, loaded.next);
				return readColumnPages(firstRead, column, wanted);
			})
		);
		let state = firstRead;
		for (const [index, column] of columns.entries()) {
			for (const page of pages[index] ?? []) state = withPage(state, column, page);
		}
		return state;
	}

	// Gives how many cards a read again of a column must reach: as many as were
	// loaded, or all of them when they were loaded to the end, so a card added
	// at the end shows.
	function wantedAgain(loaded: number, next: string | null): number {
		return next === null ? Infinity : loaded;
	}

	// A page that adds nothing, or gives back the cursor it was asked with, is a
	// fault in the server, which would otherwise make the page read without end.
	const noProgressFault = 'a page added nothing, or gave back its own cursor';

	// Says whether a page of `count` items and cursor `next`, asked for after
	// cursor `after` (null for a first page), is such a page.
	function stuck(count: number, next: string | null, after: string | null): boolean {
		return next !== null && (count === 0 || next === after);
	}

	// Reads the pages of `column` after those `level` holds, until at least
	// `wanted` cards are loaded or the column ends.
	async function readColumnPages(
		level: LevelState,
		column: Column,
		wanted: number
	): Promise<ColumnPage[]> {
		const pages: ColumnPage[] = [];
		let loaded = level.columns[column].cards.length;
		let after = level.columns[column].next;
		while (after !== null && loaded < wanted) {
			const page = await api.listColumn(parentOf(level), column, after);
			if (stuck(page.cards.length, page.next, after)) throw new Error(noProgressFault);
			pages.push(page);
			loaded += page.cards.length;
			after = page.next;
		}
		return pages;
	}

	// At most one read is under way. A request meanwhile asks for one more
	// read after it, so a burst of changes costs two reads, and the last one
	// starts after the last change. The promise settles once the read that
	// covers the request has landed.
	let reading: { done: Promise<void>; again: boolean } | null = null;

	function requestRead(): Promise<void> {
		if (reading !== null) {
			reading.again = true;
			return reading.done;
		}
		const read = { done: Promise.resolve(), again: false };
		reading = read;
		read.done = (async () => {
			do {
				read.again = false;
				if (await readPage()) read.again = true;
			} while (read.again);
			reading = null;
		})();
		return read.done;
	}

	// The page reads the open level each time one opens, and again whenever
	// the `Api` reports that the board may have changed elsewhere.
	$effect(() => {
		void openId;
		// The read itself looks at what is shown, which must not start another.
		untrack(() => void requestRead());
	});
	// It is true when the sidebar's pages must be read again with the next
	// level read: after a change elsewhere, or after a read of them failed, or
	// its failure was taken away, while the address named another ticket.
	let commentsStale = false;

	// It is true when the decisions pane must be read again with the next
	// level read: after a change to the board, here or elsewhere. Each such
	// change counts, so a page of decisions asked for before it is dropped
	// when it lands.
	let decisionsStale = false;
	let decisionChanges = 0;

	function decisionsChanged(): void {
		decisionsStale = true;
		decisionChanges += 1;
	}

	// A change elsewhere reads the open level again, with the pages it has
	// loaded, the open sidebar's comments and the decisions pane's loaded tabs.
	// A new build of the page, served after the server restarted, is loaded
	// (see `loadNewVersion`).
	$effect(() => {
		const stop = api.watch(
			() => {
				commentsStale = true;
				decisionsChanged();
				void requestRead();
			},
			loadNewVersion,
			hearLive
		);
		return () => {
			stop();
			clearTimeout(notLiveWait);
		};
	});

	// It is how long the stream is down before the header says the board is
	// not live, so a short drop, as when the server restarts, shows nothing.
	const notLiveDelayMilliseconds = 2000;
	// It is false once the stream has been down for `notLiveDelayMilliseconds`,
	// until one opens.
	let live = $state(true);
	// It is the wait before `live` turns false, while one runs.
	let notLiveWait: ReturnType<typeof setTimeout> | undefined;

	// Follows what `watch` says of the stream. Each error while the stream is
	// down says so again, which does not restart the wait.
	function hearLive(streamOpen: boolean): void {
		if (streamOpen) {
			clearTimeout(notLiveWait);
			notLiveWait = undefined;
			live = true;
			clearMessageFrom('edit while not live');
			return;
		}
		if (!live) return;
		notLiveWait ??= setTimeout(() => {
			notLiveWait = undefined;
			live = false;
		}, notLiveDelayMilliseconds);
	}

	// It is true when a new build of the page is ready but a field held text,
	// so the page offers to load it. It shows apart from the message, so no
	// other message can hide it; only a reload, or Dismiss, takes it away.
	let newVersionReady = $state(false);

	// Loads the new build of the page at once, so an old tab never keeps code
	// the server no longer answers. When a field holds text, it would be lost,
	// so the page says a new version is ready and offers to load it.
	function loadNewVersion(): void {
		if (fieldsHoldText()) {
			newVersionReady = true;
			return;
		}
		reloadPage();
	}

	// The kinds of field a person types text into. Others, such as a check box
	// or a hidden field, hold a value nobody typed.
	const textFieldTypes = ['text', 'search', 'date', 'url', 'email', 'number'];

	// It is true when a text field on the page holds text: a name, a date, a
	// description or a comment being written. The page reads the fields, which
	// their editors own, only to know whether a reload would lose anything; an
	// open name editor counts, as its field holds the name, so the page asks.
	function fieldsHoldText(): boolean {
		const fields = document.querySelectorAll('input, textarea');
		return [...fields].some((field) => {
			const typed =
				field instanceof HTMLTextAreaElement ||
				(field instanceof HTMLInputElement && textFieldTypes.includes(field.type));
			return typed && 'value' in field && field.value.trim() !== '';
		});
	}

	// The ticket whose comments the open sidebar shows, or null when it is closed.
	const sidebarTicket = $derived(commentsOpen && openTicket !== undefined ? openTicket.id : null);

	// This is what a failed read of comments says. It goes once one works.
	const commentsFailed = 'Something went wrong loading the comments.';

	// The pages the open sidebar shows: those read for its ticket, or none yet.
	const sidebarPages = $derived(
		load.status === 'loaded' && load.data.comments?.ticketId === sidebarTicket
			? load.data.comments
			: null
	);

	// The decisions pane reads the first page of the tab it shows when it has
	// none: when it opens, and the first time each tab shows.
	$effect(() => {
		const pane = decisionPane;
		if (pane === null || pane.lists[pane.tab] !== null) return;
		untrack(() => void readDecisions(pane, pane.tab, null));
	});

	// These name the decision pages under way for one scope, as `tab after`,
	// so a second ask for one of them asks for nothing more.
	let decisionsUnderWay: { scope: DecisionPaneState['scope']; keys: Set<string> } | null = null;

	// Reads the page of `tab` after `after` (null for the first) for the pane
	// `pane`, and adds it. An answer is dropped when the pane closed, opened on
	// another scope, or no longer ends at the cursor it was asked for (a page
	// landed meanwhile, or the tab was read again).
	async function readDecisions(
		pane: DecisionPaneState,
		tab: DecisionTab,
		after: string | null
	): Promise<void> {
		if (decisionsUnderWay?.scope !== pane.scope) {
			decisionsUnderWay = { scope: pane.scope, keys: new Set() };
		}
		const underWay = decisionsUnderWay;
		const key = `${tab} ${after ?? ''}`;
		if (underWay.keys.has(key)) return;
		underWay.keys.add(key);
		// A page asked for before a change may hold the board as it was; the
		// read again that the change asked for reads it instead.
		const changesBefore = decisionChanges;
		const fits = (shown: DecisionPaneState | null): shown is DecisionPaneState => {
			if (shown === null || shown.scope !== pane.scope) return false;
			if (decisionChanges !== changesBefore) return false;
			const list = shown.lists[tab];
			return after === null ? list === null : list?.next === after;
		};
		try {
			const page = await api.listDecisions(pane.scope.ticketId, tab, after);
			if (stuck(page.decisions.length, page.next, after)) throw new Error(noProgressFault);
			if (!fits(decisionPane)) return;
			decisionPane = withDecisionPage(decisionPane, tab, page);
			clearMessageFrom('decisions read');
		} catch (error) {
			if (!fits(decisionPane)) return;
			decisionsReadFailed(error, pane);
		} finally {
			underWay.keys.delete(key);
		}
	}

	// Says why a read of the pane failed, and closes a card's pane whose ticket
	// is gone.
	function decisionsReadFailed(error: unknown, pane: DecisionPaneState): void {
		closeIfGone(error, pane);
		showReadFailure(error, 'The decisions could not be read.', 'decisions read');
	}

	// A read for a card's pane finds no ticket once that ticket is removed,
	// here or elsewhere. The pane then closes, as nothing is left to show; the
	// failure that follows says why.
	function closeIfGone(error: unknown, pane: DecisionPaneState): void {
		if (pane.scope.of !== 'card') return;
		if (!(error instanceof ApiError && error.code === 'not_found')) return;
		void closeKeepingFocus(decisionsPaneId, closeDecisions);
	}

	// Asks for the shown tab's next page.
	function loadMoreDecisions(): void {
		if (decisionPane === null) return;
		const next = decisionPane.lists[decisionPane.tab]?.next ?? null;
		if (next === null) return;
		void readDecisions(decisionPane, decisionPane.tab, next);
	}

	// Makes a change to a decision, the operator's decide or reopen. The pane
	// moves nothing itself (Web 4.1): the level and the pane's tabs are read
	// again, and the server's change event reads them too. It gives what the
	// pane says when the change is refused or fails, with `otherwise` for a
	// failure that is not a refusal, or null once that read has landed, so the
	// decision stays disabled until it leaves its tab.
	async function changeDecision(
		change: () => Promise<unknown>,
		otherwise: string
	): Promise<string | null> {
		try {
			await change();
		} catch (error) {
			if (isPageFault(error)) console.error(error);
			return failureText(error, otherwise);
		}
		decisionsChanged();
		await requestRead();
		return null;
	}

	// Reads the pane's loaded tabs again, each as far as it was loaded, and puts
	// them in place of the pages shown, so what the server gives wins. The tab
	// shown is read too when it has no pages yet, as its first read failed or
	// was dropped. A read for a pane closed or moved to another scope
	// meanwhile is dropped.
	async function readDecisionsAgain(): Promise<void> {
		const pane = decisionPane;
		if (pane === null) return;
		for (const tab of decisionTabs) {
			const loaded = pane.lists[tab];
			if (loaded === null && tab !== pane.tab) continue;
			try {
				const first = await api.listDecisions(pane.scope.ticketId, tab, null);
				if (stuck(first.decisions.length, first.next, null)) throw new Error(noProgressFault);
				const pages: [DecisionPage, ...DecisionPage[]] = [first];
				let after = loaded === null ? null : first.next;
				while (after !== null && !reachesCursor(after, loaded?.next ?? null, tab)) {
					const page = await api.listDecisions(pane.scope.ticketId, tab, after);
					if (stuck(page.decisions.length, page.next, after)) throw new Error(noProgressFault);
					pages.push(page);
					after = page.next;
				}
				if (decisionPane?.scope !== pane.scope) return;
				decisionPane = withTabRead(decisionPane, tab, pages);
				clearMessageFrom('decisions read');
			} catch (error) {
				if (decisionPane?.scope !== pane.scope) return;
				decisionsReadFailed(error, pane);
				return;
			}
		}
	}

	// The sidebar reads its first page each time it opens; the pages it shows
	// from an earlier opening stay until that read lands.
	$effect(() => {
		const ticketId = sidebarTicket;
		if (ticketId === null) return;
		untrack(() => void readComments(ticketId, null));
	});

	// How many reads of the sidebar's comments have started. Only the latest
	// one's answer is shown, so an earlier one landing late never undoes it.
	let commentReads = 0;

	// Reads `ticketId`'s comments for the sidebar: the first page, then older
	// ones back to the oldest comment `loaded` held (or to the end, when it was
	// loaded to the end), so a read again keeps what was scrolled to. When an
	// older page was loaded by scrolling meanwhile, it reads again back to that.
	// A read that lands after a later one started, or after the sidebar closed
	// or moved to another ticket, is dropped.
	async function readComments(ticketId: string, loaded: CommentPages | null): Promise<void> {
		const read = ++commentReads;
		// A later read, or a sidebar that closed or shows another ticket, makes
		// this read stale. While only the address names another ticket, the
		// pages are kept, in case it comes back; a failure then says nothing
		// and marks the sidebar to be read again with the level.
		const stale = () => read !== commentReads || sidebarTicket !== ticketId;
		// It keeps the pages shown as this read starts, to tell a page loaded
		// meanwhile.
		const shownAtStart = sidebarPages;
		try {
			let pages = commentPagesFrom(ticketId, await api.listComments(ticketId, null));
			// It is true when the pages read reach as far back as `target`: to its
			// oldest comment, as comment numbers only grow, or to the end when it
			// was loaded to the end.
			const covers = (target: CommentPages | null): boolean => {
				if (target === null) return true;
				if (target.next === null) return pages.next === null;
				const wanted = target.comments.at(-1);
				const oldest = pages.comments.at(-1);
				if (wanted === undefined) return true;
				return oldest !== undefined && commentNumber(oldest.id) <= commentNumber(wanted.id);
			};
			while (pages.next !== null && !covers(loaded)) {
				// The merge drops a comment the read already holds, so a page of only
				// those comments adds nothing. This read therefore checks the comments
				// it holds after the merge, not the page it got.
				const before = pages.comments.length;
				pages = withOlderPage(pages, await api.listComments(ticketId, pages.next));
				if (pages.comments.length === before && pages.next !== null) {
					throw new Error(noProgressFault);
				}
			}
			if (load.status !== 'loaded' || stale()) return;
			// An older page loaded by scrolling meanwhile is kept: read again to it.
			const scrolled = sidebarPages;
			if (scrolled !== null && scrolled !== shownAtStart && !covers(scrolled)) {
				return readComments(ticketId, scrolled);
			}
			load = { status: 'loaded', data: { ...load.data, comments: pages } };
			clearMessageFrom('comments read');
		} catch (error) {
			if (stale()) return;
			if (openId !== ticketId) {
				commentsStale = true;
				return;
			}
			showReadFailure(error, commentsFailed, 'comments read');
		}
	}

	// It holds the key of the older page under way, by sidebar read, ticket and
	// cursor, so the page asks for it once.
	let olderUnderWay: string | null = null;

	// Reads the sidebar's next older page and adds it, unless the answer is
	// stale (see `stale` below).
	async function loadOlderComments(): Promise<void> {
		if (sidebarPages === null) return;
		const { ticketId, next } = sidebarPages;
		if (next === null) return;
		// The key names the sidebar read, so a page read again with the same
		// cursor can ask for its older page anew.
		const readsBefore = commentReads;
		const key = `${readsBefore} ${ticketId} ${next}`;
		if (olderUnderWay === key) return;
		olderUnderWay = key;
		// An answer for a sidebar that closed, shows another ticket, was read
		// again or moved its cursor meanwhile is not wanted, nor is its failure:
		// a page asked for with a cursor different from the one shown now would
		// leave a gap.
		const stale = () =>
			commentReads !== readsBefore || sidebarTicket !== ticketId || sidebarPages?.next !== next;
		try {
			const page = await api.listComments(ticketId, next);
			const pages = sidebarPages;
			// `stale()` also covers `pages === null`; that check is here so
			// TypeScript knows it.
			if (load.status !== 'loaded' || pages === null || stale()) return;
			load = { status: 'loaded', data: { ...load.data, comments: withOlderPage(pages, page) } };
			clearMessageFrom('comments read');
		} catch (error) {
			if (stale()) return;
			// While only the address names another ticket, a failure says nothing
			// and marks the sidebar to be read again with the level.
			if (openId !== ticketId) {
				commentsStale = true;
				return;
			}
			showReadFailure(error, commentsFailed, 'comments read');
		} finally {
			if (olderUnderWay === key) olderUnderWay = null;
		}
	}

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
		const parent = parentOf(level);
		const readsBefore = levelReads;
		const key = `${readsBefore} ${column} ${after}`;
		if (pagesUnderWay.has(key)) return;
		pagesUnderWay.add(key);
		// A level read again meanwhile, or another one opened, holds what it read,
		// which a page read before it may not match; nor is its failure wanted.
		const stale = () => load.status !== 'loaded' || levelReads !== readsBefore;
		try {
			const page = await api.listColumn(parent, column, after);
			// `stale()` checks this too; it is here so TypeScript knows the level.
			if (load.status !== 'loaded' || stale()) return;
			const levelNow = load.data.level;
			if (levelNow.columns[column].next !== after) return;
			load = { status: 'loaded', data: { ...load.data, level: withPage(levelNow, column, page) } };
			clearMessageFrom('column read');
		} catch (error) {
			if (stale()) return;
			// A read saves nothing, so only a refusal has words of its own.
			showReadFailure(error, moreFailed, 'column read');
		} finally {
			pagesUnderWay.delete(key);
		}
	}

	// After the open ticket is removed, the page shows its parent's level, or
	// all tickets for a top-level one, and reads it: that read brings the
	// counts and comments up to date. The address of the removed ticket leaves
	// the history, so the back button never returns to it. `openId` changes at
	// once, so no read under way, or started before the address changes, says
	// the ticket was removed elsewhere.
	function goToParentOf(removed: Ticket): void {
		openId = removed.parent ?? '';
		location.replace(`#${openId}`);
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
			// A failed read stays, unless the change reads it again (below).
			clearMessageFrom('other');
			clearMessageFrom('edit while not live');
			// A ticket opened while the remove was under way stays open; `apply`,
			// above, has dropped the removed card if it showed. The page goes to
			// the parent only while the removed ticket's level shows, as that is
			// where its parent is known.
			const removedOpen = change.kind === 'removeTicket' && change.ticketId === openId;
			if (removedOpen && openTicket?.id === openId) {
				goToParentOf(openTicket);
				return true;
			}
			// Comments, and their counts on the level, are read again rather than
			// changed here (Web 4.1); the sidebar's pages before this resolves, so
			// a comment just added is in place.
			if (readsComments(change)) {
				void requestRead();
				if (sidebarTicket !== null) await readComments(sidebarTicket, sidebarPages);
			}
			return true;
		} catch (error) {
			if (isPageFault(error)) console.error(error);
			if (live || error instanceof ApiError) {
				message = { text: editFailureMessage(error, change), from: 'other' };
				return false;
			}
			// A failure with no refusal while the board is not live is most
			// likely the server out of reach, so it says that.
			message = { text: editNotReached, from: 'edit while not live' };
			return false;
		}
	}

	// It is true while the search is open over the page.
	let searchOpen = $state(false);
	// It is what had focus when the search opened, which gets it back when the
	// search closes.
	let focusBeforeSearch: Element | null = null;

	// It counts each opening and closing of the search, so a result that
	// opens after the search has closed is not opened.
	let searchSession = 0;

	function openSearch(): void {
		if (searchOpen) return;
		focusBeforeSearch = document.activeElement;
		searchOpen = true;
		searchSession += 1;
	}

	// Closes the search, and gives focus back to where it was, or to the
	// Search button when that is gone (as it is when the view changed).
	async function closeSearch(): Promise<void> {
		searchOpen = false;
		searchSession += 1;
		await tick();
		const before = focusBeforeSearch;
		focusBeforeSearch = null;
		if (before instanceof HTMLElement && before !== document.body && before.isConnected) {
			before.focus();
		} else {
			focusOpener(searchDialogId);
		}
	}

	// A comment a search result opened, on its ticket.
	interface SoughtComment {
		ticketId: string;
		commentId: string;
	}

	// It is the comment a search result opened, for the comments sidebar to
	// show, or null. It shows only while its ticket's comments are open; the
	// next result, the Comments button and closing the comments put it back to
	// null, and so does the sidebar once it has shown it.
	let soughtComment = $state<SoughtComment | null>(null);

	// It is the sought comment once the open sidebar holds it, for it to show.
	const markedComment = $derived.by(() => {
		const sought = soughtComment;
		if (sought === null || sidebarPages?.ticketId !== sought.ticketId) return null;
		const held = sidebarPages.comments.some((comment) => comment.id === sought.commentId);
		return held ? sought.commentId : null;
	});

	// Opens the comments sidebar, in place of the decisions pane; with a
	// comment a search opened, on that comment.
	function openComments(sought: SoughtComment | null): void {
		commentsOpen = true;
		soughtComment = sought;
		closeDecisions();
		clearMessageFrom('comments read');
	}

	// Opens a search result's ticket, once it is still there (a gone ticket
	// rejects, and the search says so). A comment match opens the ticket's
	// comments on that comment.
	async function openResult(result: SearchResult): Promise<void> {
		const session = searchSession;
		await api.getLevel(result.ticketId);
		// The search closed (or closed and opened again) while the ticket was
		// checked: what the operator does now wins.
		if (session !== searchSession) return;
		searchOpen = false;
		searchSession += 1;
		focusBeforeSearch = null;
		soughtComment = null;
		open(result.ticketId);
		const match = result.match;
		if (match.in === 'comment') {
			openComments({ ticketId: result.ticketId, commentId: match.commentId });
		}
		// The ticket open already does not open again, so its heading does not
		// take focus: the Search button does.
		await tick();
		if (document.activeElement === document.body) focusOpener(searchDialogId);
	}

	// The sidebar reads older pages, one at a time, until it holds the sought
	// comment or has none left (a comment removed meanwhile is then not shown).
	$effect(() => {
		const sought = soughtComment;
		const pages = sidebarPages;
		if (sought === null || pages?.ticketId !== sought.ticketId || pages.next === null) return;
		if (pages.comments.some((comment) => comment.id === sought.commentId)) return;
		untrack(() => void loadOlderComments());
	});

	// Cmd+K on a Mac, or Ctrl+K elsewhere, opens the search, in place of what
	// the browser would do with the keys (see `opensSearch` for where not).
	function searchOnKeys(event: KeyboardEvent): void {
		if (!opensSearch(event)) return;
		event.preventDefault();
		openSearch();
	}
</script>

<svelte:window onkeydown={searchOnKeys} />

<!-- The tab is named after the open ticket, so several open tabs can be told apart. -->
<svelte:head>
	<title>{openTicket === undefined ? 'Ticket Board' : `${openTicket.name} · Ticket Board`}</title>
</svelte:head>

<main class:ticket-open={openLevel !== undefined}>
	{#if load.status === 'failed'}
		<p class="status" role="alert">{load.why}</p>
	{:else if load.status === 'loading'}
		<p class="status">Loading the board…</p>
	{:else}
		<!-- Both banners lie over the top of the page, so nothing under them
		     moves when one shows or goes. -->
		<div class="messages">
			{#if newVersionReady}
				<div
					class="message"
					role="alert"
					transition:slide={{ duration: motion(durationShort), easing }}
				>
					<p>A new version of the board is ready.</p>
					<SmallButton onclick={reloadPage}>Reload</SmallButton>
					<SmallButton onclick={() => (newVersionReady = false)}>Dismiss</SmallButton>
				</div>
			{/if}
			{#if shownMessage !== null}
				<div
					class="message"
					role="alert"
					transition:slide={{ duration: motion(durationShort), easing }}
				>
					<p>{shownMessage}</p>
					<SmallButton onclick={dismiss}>Dismiss</SmallButton>
				</div>
			{/if}
		</div>
		{#if openLevel === undefined}
			<div class="view" in:fly={{ y: 8, duration: motion(durationLong), easing }}>
				<PageHeader steps={[]} current={null} {live}>
					{#snippet actions()}
						{@render searchButton()}
						<!-- The level is loaded here, but a snippet loses that narrowing, so
						     the count is read under its own check. -->
						<DecisionsButton
							openCount={load.status === 'loaded' ? load.data.level.decisions.open : 0}
							expanded={levelDecisionsOpen}
							onToggle={toggleDecisions}
						/>
					{/snippet}
				</PageHeader>
				<div class="over-board">
					<div class="board-area">
						<Board
							level={load.data.level}
							{today}
							onEdit={edit}
							onOpen={open}
							onCardDecisions={openCardDecisions}
							onMore={loadMore}
							pageScrolls={phone.current}
						/>
					</div>
					{@render decisionsSidebar()}
				</div>
			</div>
		{:else}
			<!-- A fresh view for each ticket, so nothing typed for one (an open editor,
			     a half-filled form) carries over to the next. -->
			{#key openLevel.parent.id}
				<div class="view" in:fly={{ y: 8, duration: motion(durationLong), easing }}>
					<TicketView
						level={openLevel}
						{live}
						comments={sidebarPages}
						{today}
						onEdit={edit}
						onOpen={open}
						{commentsOpen}
						onComments={(next) => {
							if (next) {
								openComments(null);
								return;
							}
							commentsOpen = false;
							soughtComment = null;
							clearMessageFrom('comments read');
						}}
						decisionsOpen={levelDecisionsOpen}
						onDecisions={toggleDecisions}
						onCardDecisions={openCardDecisions}
						decisions={decisionsSidebar}
						onMore={loadMore}
						onMoreComments={loadOlderComments}
						{markedComment}
						onMarkDone={() => (soughtComment = null)}
						search={searchButton}
					/>
				</div>
			{/key}
		{/if}
	{/if}
</main>

{#if searchOpen}
	<SearchDialog
		search={(query) => api.searchTickets(query)}
		onOpen={openResult}
		onClose={() => void closeSearch()}
		onFault={(error) => console.error(error)}
	/>
{/if}

<!-- The header shows this Search button on every view. -->
{#snippet searchButton()}
	<SearchButton expanded={searchOpen} onOpen={openSearch} />
{/snippet}

<!-- The decisions pane lies over the board's right side, below the header, as
     the comments sidebar does, at the top level and on a ticket's level. -->
{#snippet decisionsSidebar()}
	{#if decisionPane !== null}
		<DecisionPane
			pane={decisionPane}
			onTab={(tab) => {
				if (decisionPane !== null) decisionPane = withTab(decisionPane, tab);
			}}
			onMore={loadMoreDecisions}
			onDecide={(decision, answer) =>
				changeDecision(() => api.decide(decision.id, answer), 'The decision was not saved.')}
			onReopen={(decision) =>
				changeDecision(() => api.reopen(decision.id), 'The decision was not reopened.')}
			onClose={closeDecisions}
		/>
	{/if}
{/snippet}

<style>
	/* It holds the top level's board and the pane over it. */
	.over-board {
		position: relative;
		/* The pane slides in from past the right edge without widening the page. */
		overflow: clip;
		flex: 1;
		min-height: 0;
		display: flex;
	}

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

	/* It holds the banners over the board and the sidebars, as they say what
	   just went wrong, but under a list the user opens from the header. It
	   lies over the top of the board, just under the header, so the trail
	   and the header's buttons stay in sight. It is centred on the window,
	   and keeps as far from each edge as a sidebar's Close button reaches
	   (the sidebar's 16 px padding, the button and a 12 px gap), so the
	   button stays free. Only the banners take the pointer, not the space
	   between and beside them. */
	.messages {
		position: fixed;
		top: calc(var(--header-height) + 8px);
		left: 16px;
		right: 16px;
		z-index: 25;
		max-width: min(720px, calc(100% - 2 * (16px + var(--close-button-size) + 12px)));
		margin: 0 auto;
		display: flex;
		flex-direction: column;
		gap: 8px;
		pointer-events: none;
	}

	.message {
		display: flex;
		gap: 12px;
		align-items: center;
		background: #fff1f0;
		border: 1px solid var(--danger);
		border-radius: 6px;
		padding: 4px 12px;
		box-shadow: 0 8px 24px rgb(31 35 40 / 0.12);
		pointer-events: auto;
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

	/* On a phone the page scrolls as a whole, and so does a ticket's view
	   below 1000px, where its details sit above its board (`layout.ts`). */
	@media (max-width: 999px) {
		main.ticket-open {
			height: auto;
			min-height: 100dvh;
		}
	}

	@media (max-width: 699px) {
		main {
			height: auto;
			min-height: 100dvh;
		}

		.board-area {
			padding: 12px;
		}

		/* The page scrolls here, and the header with it, so the banners lie
		   at the top of the window. */
		.messages {
			top: 8px;
		}
	}
</style>
