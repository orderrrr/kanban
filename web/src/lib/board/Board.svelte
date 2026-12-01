<script lang="ts">
	import { tick } from 'svelte';
	import type { Column as ColumnName, IsoDate } from '../types';
	import { columnTitles } from '../types';
	import { columns } from '../types';
	import { durationLong, motionAllowed } from '../motion';
	import type { LevelState, ShownCard } from './level';
	import { columnCounts, parentOf } from './level';
	import Column from './Column.svelte';
	import { MediaQuery } from 'svelte/reactivity';
	import { phoneQuery } from './layout';
	import type { OnEdit } from './edits';
	import type { Lifted } from './lift';
	import {
		columnAt,
		contains,
		edgeSpeed,
		frameSeconds,
		landingIndex,
		middlesOf,
		nextGap,
		pressToLift
	} from './lift';
	import type { Box } from './select';
	import { overlaps, visiblePart, pressToSelect } from './select';
	import NewTicketLine from './NewTicketLine.svelte';
	import { fieldSelector } from './overlay-keys';
	import StageTabs from './StageTabs.svelte';
	import TicketCard from './TicketCard.svelte';

	interface Props {
		// The level shown: the tickets directly under its parent, or the top
		// level, as far as each column is loaded.
		level: LevelState;
		today: IsoDate;
		onEdit: OnEdit;
		onOpen: (id: string) => void;
		// A card's "Waiting on a decision" asks the page to open the decisions
		// pane on that card's ticket.
		onCardDecisions: (ticket: ShownCard) => void;
		// Asks for the next page of a column that has more to load.
		onMore: (column: ColumnName) => void;
		// Whether the page scrolls as a whole at this width, so the columns'
		// lists do not scroll on their own. The view that shows the board
		// knows, as it lays out the page.
		pageScrolls: boolean;
	}

	let { level, today, onEdit, onOpen, onCardDecisions, onMore, pageScrolls }: Props = $props();

	const parent = $derived(parentOf(level));

	// This gives the cards loaded in `column`, in board order.
	function loaded(column: ColumnName): ShownCard[] {
		return level.columns[column].cards;
	}

	// This gives the loaded cards that pass `keep`, column by column, top to
	// bottom.
	function inStageOrder(keep: (card: ShownCard) => boolean): ShownCard[] {
		return columns.flatMap((column) => loaded(column).filter(keep));
	}

	// On a narrow screen the board shows only the chosen stage, which the stage
	// tabs choose; In progress first, the stage most worked on.
	const phone = new MediaQuery(phoneQuery);
	const narrow = $derived(phone.current);
	let chosen = $state<ColumnName>('in_progress');
	const shownColumns = $derived(narrow ? [chosen] : columns);
	// Choosing another stage clears the selection, so no card the operator
	// cannot see moves with the ones they can.
	function choose(stage: ColumnName): void {
		if (stage !== chosen) selected = [];
		chosen = stage;
	}

	// The tickets each stage holds, loaded or not, for the stage tabs.
	const counts = $derived(columnCounts(level));

	const columnSteps: Record<string, number> = { ArrowLeft: -1, ArrowRight: 1 };

	let board = $state<HTMLDivElement | null>(null);

	// These are the selected tickets' IDs. Dragging any of them carries them
	// all, and Alt with Left or Right on one moves them all a stage.
	let selected = $state<string[]>([]);

	// The box being drawn on empty space to select cards, in window coordinates.
	let selecting = $state<Box | null>(null);

	// This holds what was selected when the box began: it is kept when Shift
	// is held, and put back if Escape gives up on the box.
	let selectedBefore: string[] = [];

	// A `Target` is where a carried card would land: a place in a column (an
	// index among the tickets there that are not carried), or a stage tab on a
	// narrow screen. A tab means the end of that stage, whatever it holds at
	// the time of the drop, so it has no index.
	type Target =
		{ onTab: false; column: ColumnName; index: number } | { onTab: true; column: ColumnName };

	// This holds the ticket being carried, where the pointer is, and where it
	// would land (a `Target`, or null when it would go back). `tilt` sways it,
	// in degrees, with how far the pointer moved sideways since its last move;
	// `landing` is where it glides to once dropped, until it is placed.
	// `group` is everything carried, in board order: the grabbed card alone, or
	// every selected card when it was one of them.
	let carried = $state<{
		ticket: ShownCard;
		group: ShownCard[];
		lifted: Lifted;
		x: number;
		y: number;
		target: Target | null;
		tilt: number;
		landing: { left: number; top: number } | null;
	} | null>(null);

	// These set the sway: degrees per pixel moved sideways, up to a few degrees
	// either way, and how soon it straightens once the pointer rests.
	const tiltPerPixel = 0.4;
	const tiltMax = 5;
	const tiltRestMilliseconds = 90;
	let straighten: ReturnType<typeof setTimeout> | undefined;

	// The cards most recently dropped into place, which their columns show at once.
	let landed = $state<string[]>([]);

	// Counts lifts, so a drop that waits (to glide, then to save) can tell
	// whether another card has been picked up meanwhile.
	let lifts = 0;

	function tiltFor(sideways: number): number {
		if (!motionAllowed()) return 0;
		return Math.max(-tiltMax, Math.min(tiltMax, sideways * tiltPerPixel));
	}

	// The cards carried, which stay the same through a carry while `carried`
	// changes on every move of the pointer. A column's cards follow this, not
	// `carried`, so a column is drawn again only when what it holds changes:
	// each drawing starts its cards' glides afresh, and a glide started afresh
	// on every move drifts out of place.
	const groupCarried = $derived(carried === null ? null : carried.group);

	function isCarried(ticket: ShownCard): boolean {
		return groupCarried?.some((member) => member.id === ticket.id) ?? false;
	}

	function shownIn(column: ColumnName): ShownCard[] {
		return loaded(column).filter((ticket) => !isCarried(ticket));
	}

	// These hold where the carried cards would land and how they were
	// lifted. For the same reason as `groupCarried`, a column's gap follows
	// these, not `carried`: `targetAt` keeps the target as the same object
	// while it stays the same place, so a column is drawn again, and its
	// cards' glides start afresh, only when its gap moves.
	const targetCarried = $derived(carried === null ? null : carried.target);
	const liftedCarried = $derived(carried === null ? null : carried.lifted);

	function gapIn(column: ColumnName): { index: number; height: number } | null {
		if (targetCarried === null || liftedCarried === null) return null;
		if (targetCarried.column !== column) return null;
		// Over a tab the gap opens last, where the drop goes.
		const index = targetCarried.onTab ? shownIn(column).length : targetCarried.index;
		return { index, height: liftedCarried.height };
	}

	// The tabs and the board together; on a narrow screen its stage tabs take
	// a carried card.
	let stages = $state<HTMLElement | null>(null);

	// A `Carry` is what `targetAt` and `findTarget` need of a carry: its
	// cards, its lift and its target so far.
	type Carry = { group: ShownCard[]; lifted: Lifted; target: Target | null };

	// Gives where the carried cards in `carry` would land, with the pointer
	// at (x, y), as `findTarget` finds it. While the place stays the same it
	// gives the carry's own target object, which a column's gap follows (see
	// `targetCarried`).
	function targetAt(x: number, y: number, carry: Carry): Target | null {
		const found = findTarget(x, y, carry);
		return sameTarget(found, carry.target) ? carry.target : found;
	}

	// Gives where the carried cards in `carry` would land, as a new target.
	// In a column they land by the carried card's box, not the pointer, so
	// where the card was grabbed makes no difference. In the column that
	// already holds their gap, the gap moves from where it is (`nextGap`); in
	// a column just entered, it opens after every middle the carried card's
	// top has passed, which is where `nextGap` keeps it on the next move.
	function findTarget(x: number, y: number, carry: Carry): Target | null {
		const root = board;
		if (root === null) return null;
		// A tab takes the card to the bottom of its stage, whichever is shown.
		for (const tab of stages?.querySelectorAll('[role="tab"]') ?? []) {
			const stage = columns.find((column) => tab.id === `stage-tab-${column}`);
			if (stage === undefined || !contains(tab, x, y)) continue;
			return { onTab: true, column: stage };
		}
		// The column under the pointer takes the card, or, in the space
		// between two, the nearer one.
		const areas = columns.flatMap((column) => {
			const area = root.querySelector(`[data-column="${column}"]`);
			return area === null ? [] : [{ column, area, areaBox: area.getBoundingClientRect() }];
		});
		const at = columnAt(
			x,
			areas.map(({ areaBox }) => areaBox)
		);
		const chosen = at === null ? undefined : areas[at];
		if (chosen === undefined) return null;
		const { column, area, areaBox } = chosen;
		if (y < areaBox.top || y > areaBox.bottom) return null;
		// The carried cards may not have left the page yet, so they are never counted.
		const others =
			'[data-ticket]' + carry.group.map((member) => `:not([data-ticket="${member.id}"])`).join('');
		const middles = middlesOf(area, others);
		const top = y - carry.lifted.offsetY;
		const box = { top, bottom: top + carry.lifted.height };
		const gap = gapIndexIn(column, carry.target);
		const index = gap === null ? landingIndex(box.top, middles) : nextGap(box, middles, gap);
		return { onTab: false, column, index };
	}

	// Gives the index of the gap `target` holds open among the cards of
	// `column`, or null when it holds none there. Over a tab it holds no
	// index (the gap then shows last, as `gapIn` gives it).
	function gapIndexIn(column: ColumnName, target: Target | null): number | null {
		if (target === null || target.onTab || target.column !== column) return null;
		return target.index;
	}

	// Says whether two targets are the same place.
	function sameTarget(one: Target | null, other: Target | null): boolean {
		if (one === null || other === null) return one === other;
		if (one.onTab || other.onTab) return one.onTab === other.onTab && one.column === other.column;
		return one.column === other.column && one.index === other.index;
	}

	// Gives where the ticket sits now, in the same terms as a target.
	function placeOf(ticket: ShownCard): { column: ColumnName; index: number } {
		const index = loaded(ticket.column).findIndex((other) => other.id === ticket.id);
		return { column: ticket.column, index };
	}

	// Grabbing a selected card carries every selected card the board shows, in
	// the order they are seen: column by column, top to bottom. On a narrow
	// screen this keeps a card selected in another stage from moving out of
	// sight. Any other card goes alone.
	function groupFor(ticket: ShownCard): ShownCard[] {
		if (!selected.includes(ticket.id)) return [ticket];
		return inStageOrder(
			(other) => selected.includes(other.id) && shownColumns.includes(other.column)
		);
	}

	// While a card is carried, what is under the pointer scrolls when the
	// pointer is near its edge, so the card can land in a part not yet in
	// sight. One frame of it is waiting at a time. Each frame scrolls by the
	// time since the frame before, so the first frame of a carry, with none
	// before it, only notes its time.
	let edgeFrame = 0;
	let edgeFrameTime: number | null = null;

	function startEdgeScroll(): void {
		cancelAnimationFrame(edgeFrame);
		edgeFrameTime = null;
		edgeFrame = requestAnimationFrame(scrollAtEdges);
	}

	function stopEdgeScroll(): void {
		cancelAnimationFrame(edgeFrame);
	}

	// The board may go while a card is carried, as when another ticket opens.
	$effect(() => stopEdgeScroll);

	// Scrolls one frame's worth. When anything moved, the cards moved under a
	// pointer that stayed still, so where the card would land is found again,
	// as after a pointer move. The carry changes only when that place does:
	// each change draws the columns again and starts their cards' glides
	// afresh, so a change on every frame would keep them gliding without end.
	function scrollAtEdges(now: number): void {
		if (carried === null) return;
		const seconds = edgeFrameTime === null ? 0 : frameSeconds(now - edgeFrameTime);
		edgeFrameTime = now;
		if (scrollUnder(carried.x, carried.y, seconds)) {
			const target = targetAt(carried.x, carried.y, carried);
			if (target !== carried.target) carried = { ...carried, target };
		}
		edgeFrame = requestAnimationFrame(scrollAtEdges);
	}

	// Scrolls what is under the point by its `edgeSpeed` for `seconds`, and
	// says whether anything moved. The board scrolls sideways. Where the page
	// scrolls as a whole, the page is what scrolls up and down, as it holds
	// the columns; otherwise the column's list under the point does.
	function scrollUnder(x: number, y: number, seconds: number): boolean {
		if (board === null) return false;
		let sideways = false;
		if (contains(board, x, y)) {
			const area = board.getBoundingClientRect();
			sideways = scrollAlong(board, 'scrollLeft', edgeSpeed(x, area.left, area.right) * seconds);
		}
		if (pageScrolls) {
			const page = document.documentElement;
			const down = scrollAlong(page, 'scrollTop', edgeSpeed(y, 0, innerHeight) * seconds);
			return sideways || down;
		}
		const list = [...board.querySelectorAll('[data-column] > ul')].find((each) =>
			contains(each, x, y)
		);
		if (list === undefined) return sideways;
		const box = list.getBoundingClientRect();
		const down = scrollAlong(list, 'scrollTop', edgeSpeed(y, box.top, box.bottom) * seconds);
		return sideways || down;
	}

	// Scrolls `element` by `distance` along one axis, and says whether it
	// moved: at its end it does not.
	function scrollAlong(
		element: Element,
		axis: 'scrollTop' | 'scrollLeft',
		distance: number
	): boolean {
		if (distance === 0) return false;
		const before = element[axis];
		element[axis] = before + distance;
		return element[axis] !== before;
	}

	function press(event: PointerEvent, ticket: ShownCard): void {
		if (!(event.currentTarget instanceof HTMLElement)) return;
		pressToLift(event, event.currentTarget, {
			onLift: (lifted, x, y) => {
				lifts++;
				landed = [];
				const group = groupFor(ticket);
				// For a group, this place counts the carried cards above the
				// grabbed one, so it is too low among the cards left; the move
				// that lifts it finds the gap again from the carried card's box
				// (`nextGap` moves it up) before the board is drawn.
				const target: Target = { onTab: false, ...placeOf(ticket) };
				carried = { ticket, group, lifted, x, y, target, tilt: 0, landing: null };
				startEdgeScroll();
			},
			onMove: (x, y) => {
				if (carried === null) return;
				const tilt = tiltFor(x - carried.x);
				const target = targetAt(x, y, carried);
				carried = { ...carried, x, y, target, tilt };
				clearTimeout(straighten);
				straighten = setTimeout(() => {
					if (carried !== null) carried = { ...carried, tilt: 0 };
				}, tiltRestMilliseconds);
			},
			onDrop: () => {
				stopEdgeScroll();
				void drop();
			},
			onCancel: () => {
				stopEdgeScroll();
				clearTimeout(straighten);
				carried = null;
			}
		});
	}

	// The card glides from the pointer into the gap, the gap holds until the
	// moves are saved, then the cards take its place, so they settle where they
	// were dropped instead of jumping.
	async function drop(): Promise<void> {
		clearTimeout(straighten);
		const released = carried;
		if (released === null || released.target === null) {
			carried = null;
			return;
		}
		const lift = lifts;
		// The drop keeps its own cards and place, since another card may be picked
		// up while they glide. They land just before the card now shown after the
		// gap, or after the loaded cards when none is. A tab drop goes to the true
		// bottom, as Alt and an arrow key do.
		const { group, target } = released;
		const after = target.onTab ? undefined : shownIn(target.column)[target.index];
		const place: Place = target.onTab
			? { kind: 'bottom' }
			: after === undefined
				? { kind: 'after loaded' }
				: { kind: 'before', card: after };
		// A gap leaving the page may still be inert for a moment; it lands in the live one.
		const gap = board?.querySelector('[data-gap]:not([inert])');
		if (gap !== null && gap !== undefined && motionAllowed()) {
			const box = gap.getBoundingClientRect();
			carried = { ...released, tilt: 0, landing: { left: box.left, top: box.top } };
			await new Promise((resolve) => setTimeout(resolve, durationLong));
		}
		landed = await moveAll(group, target.column, place);
		// Dropped on a tab, the tabs follow the card to its stage and keep the
		// selection, as they do for Alt and an arrow key; a refused move leaves
		// them.
		if (target.onTab && landed.includes(released.ticket.id)) chosen = target.column;
		// Another card may have been picked up while this one glided or saved.
		if (lifts === lift) carried = null;
	}

	// Where `moveAll` puts cards in a column: just before a loaded card, just
	// after the loaded cards (where a drop below them lands, in sight), or at
	// the true bottom, below every ticket the column holds, loaded or not.
	type Place = { kind: 'before'; card: ShownCard } | { kind: 'after loaded' } | { kind: 'bottom' };

	// Moves `group` into `column` at `place`, in order, so they end up together
	// there. One move each, as the `Api` has no move for many; it stops at the
	// first refused one. Each index is worked out on the level as it is after
	// the moves before it. Gives the IDs of the cards now in place there.
	async function moveAll(group: ShownCard[], column: ColumnName, place: Place): Promise<string[]> {
		const placed: string[] = [];
		for (const member of group) {
			const others = loaded(column).filter((other) => other.id !== member.id);
			const index = indexFor(member, column, others, place);
			const from = placeOf(member);
			const already = from.column === column && from.index === index;
			if (!already && !(await onEdit({ kind: 'moveTicket', ticketId: member.id, column, index }))) {
				return placed;
			}
			placed.push(member.id);
		}
		return placed;
	}

	// The index `moveTicket` takes for `member` at `place` in `column`, among
	// the `others` loaded there. A card that is no longer loaded, as the one a
	// group goes before can be, sends the rest after the loaded cards.
	function indexFor(
		member: ShownCard,
		column: ColumnName,
		others: ShownCard[],
		place: Place
	): number {
		if (place.kind === 'bottom') {
			return level.columns[column].count - (member.column === column ? 1 : 0);
		}
		const at =
			place.kind === 'before' ? others.findIndex((other) => other.id === place.card.id) : -1;
		return at === -1 ? others.length : at;
	}

	function toggle(ticket: ShownCard): void {
		selected = selected.includes(ticket.id)
			? selected.filter((id) => id !== ticket.id)
			: [...selected, ticket.id];
	}

	// Keys on a card's grip. Space adds it to the selection or takes it out.
	// Alt with Up or Down moves it within its column. Alt with Left or Right
	// moves it, or every selected card when it is one of them, to the end of
	// the next column. The grip keeps focus.
	async function moveByKey(event: KeyboardEvent, ticket: ShownCard): Promise<void> {
		if (event.key === ' ' && !event.altKey) {
			event.preventDefault();
			toggle(ticket);
			return;
		}
		if (!event.altKey) return;
		const target = keyTarget(event.key, ticket);
		if (target === null) return;
		event.preventDefault();
		// Cards moved by keyboard fade into their new place, even if they were
		// the last dropped.
		landed = [];
		const sideways = columnSteps[event.key] !== undefined;
		const moved = sideways
			? (await moveAll(groupFor(ticket), target.column, { kind: 'bottom' })).includes(ticket.id)
			: await onEdit({ kind: 'moveTicket', ticketId: ticket.id, ...target });
		// On a narrow screen the tabs follow the card to its stage, so it stays
		// in sight and keeps focus; a refused move leaves them.
		if (sideways && moved && narrow) {
			chosen = target.column;
			await tick();
		}
		// The row it left may still be fading out (Svelte makes it inert), so
		// only a live row's grip takes focus.
		board
			?.querySelector<HTMLElement>(`[data-ticket="${ticket.id}"]:not([inert]) [data-move-handle]`)
			?.focus();
	}

	// A press on empty space draws a box that selects every card it touches;
	// with Shift it adds to what was selected. A click there clears the
	// selection. Presses on cards and controls are theirs, not the board's.
	function pressBoard(event: PointerEvent): void {
		if (!(event.target instanceof Element)) return;
		if (event.target.closest('[data-ticket], button, input, select, textarea, a, form') !== null) {
			return;
		}
		// A press on a scrollbar scrolls; it doesn't select. The board scrolls
		// sideways and each column's list up and down, so both have one.
		const target = event.target;
		const scroller = target === board || target.matches('[data-column] > ul');
		if (scroller && target instanceof HTMLElement) {
			if (event.offsetX >= target.clientWidth || event.offsetY >= target.clientHeight) return;
		}
		const adding = event.shiftKey;
		selectedBefore = selected;
		pressToSelect(event, {
			onBox: (box) => {
				selecting = box;
				selected = cardsIn(box, adding ? selectedBefore : []);
			},
			onEnd: (drew) => {
				selecting = null;
				if (!drew && !adding) selected = [];
			},
			onCancel: () => {
				selecting = null;
				selected = selectedBefore;
			}
		});
	}

	// The cards `box` touches, with `kept`, in the order they are seen.
	function cardsIn(box: Box, kept: string[]): string[] {
		if (board === null) return kept;
		// Only the part of a card inside its list is seen, so only that part counts.
		const hit = [...board.querySelectorAll('[data-ticket]:not([inert])')]
			.filter((row) => {
				const list = row.parentElement ?? board;
				if (list === null) return false;
				const seen = visiblePart(row.getBoundingClientRect(), list.getBoundingClientRect());
				return seen !== null && overlaps(box, seen);
			})
			.map((row) => row.getAttribute('data-ticket'));
		return inStageOrder((ticket) => kept.includes(ticket.id) || hit.includes(ticket.id)).map(
			(ticket) => ticket.id
		);
	}

	// Escape clears the selection, unless it is giving up on a carry or a box,
	// or leaving a field (such as the name and dates editor).
	function clearOnEscape(event: KeyboardEvent): void {
		// A carry or a box being drawn hears Escape first and marks it used.
		if (event.key !== 'Escape' || event.defaultPrevented) return;
		if (event.target instanceof Element && event.target.closest(fieldSelector)) {
			return;
		}
		selected = [];
	}

	// Up and Down move among the loaded cards, so the card stays in sight;
	// Left and Right go to the true bottom of the next column.
	function keyTarget(key: string, ticket: ShownCard): { column: ColumnName; index: number } | null {
		const { column, index } = placeOf(ticket);
		const count = loaded(column).length;
		if (key === 'ArrowUp') return index > 0 ? { column, index: index - 1 } : null;
		if (key === 'ArrowDown') return index < count - 1 ? { column, index: index + 1 } : null;
		const step = columnSteps[key];
		if (step === undefined) return null;
		const next = columns[columns.indexOf(column) + step];
		if (next === undefined) return null;
		return { column: next, index: level.columns[next].count };
	}
</script>

<svelte:window onkeydown={clearOnEscape} />

<!-- The tabs sit above the board, both filling the space the board is given. -->
<div class="stages" bind:this={stages}>
	{#if narrow}
		<StageTabs
			{counts}
			{chosen}
			dropStage={carried?.target?.onTab ? carried.target.column : null}
			onChoose={choose}
		/>
		<!-- New tickets go to Backlog. On a narrow screen Backlog is one tab of
		     four, so the line that adds them sits under the tabs, in sight on
		     every tab, and not at the end of Backlog as well. -->
		<div class="new-ticket">
			<NewTicketLine {parent} {onEdit} />
		</div>
	{/if}
	<!-- Box selection is for a mouse or pen; the keyboard way is Space on a card's ID.
     On a narrow screen the board is the chosen tab's panel. -->
	<!-- svelte-ignore a11y_no_static_element_interactions -->
	<div
		class="board"
		id={narrow ? 'stage-panel' : undefined}
		role={narrow ? 'tabpanel' : undefined}
		aria-labelledby={narrow ? `stage-tab-${chosen}` : undefined}
		style:--column-count={shownColumns.length}
		bind:this={board}
		onpointerdown={pressBoard}
	>
		{#each shownColumns as column (column)}
			<Column
				{column}
				title={columnTitles[column]}
				tickets={shownIn(column)}
				count={level.columns[column].count}
				more={level.columns[column].next !== null}
				onMore={() => onMore(column)}
				{parent}
				gap={gapIn(column)}
				{landed}
				{selected}
				onToggle={toggle}
				{today}
				{onEdit}
				onPress={press}
				onMoveKey={moveByKey}
				{onOpen}
				{onCardDecisions}
				headingHidden={narrow}
				newTicketLine={column === 'backlog' && !narrow}
				{pageScrolls}
			/>
		{/each}
	</div>
</div>

{#if carried !== null}
	<div
		class="carried"
		class:landing={carried.landing !== null}
		inert
		style:left="{carried.landing?.left ?? carried.x - carried.lifted.offsetX}px"
		style:top="{carried.landing?.top ?? carried.y - carried.lifted.offsetY}px"
		style:width="{carried.lifted.width}px"
		style:--tilt="{carried.tilt}deg"
	>
		<TicketCard
			ticket={carried.ticket}
			selected={false}
			{today}
			onEdit={async () => false}
			onMoveKey={() => {}}
			onOpen={() => {}}
			onCardDecisions={() => {}}
		/>
		{#if carried.group.length > 1}
			<span class="count" aria-hidden="true">{carried.group.length}</span>
		{/if}
	</div>
{/if}

{#if selecting !== null}
	<div
		class="selecting"
		aria-hidden="true"
		style:left="{selecting.left}px"
		style:top="{selecting.top}px"
		style:width="{selecting.right - selecting.left}px"
		style:height="{selecting.bottom - selecting.top}px"
	></div>
{/if}

<style>
	.stages {
		flex: 1;
		min-width: 0;
		min-height: 0;
		display: flex;
		flex-direction: column;
	}

	.new-ticket {
		margin: 12px 0;
	}

	.board {
		display: grid;
		/* Fills the rest of the window, so each column's colour reaches the bottom. */
		flex: 1;
		/* Each column keeps a readable width; when they don't all fit, the board
		   scrolls sideways rather than squeezing them or stacking them. */
		grid-template-columns: repeat(var(--column-count), minmax(220px, 1fr));
		/* The grid has one row, as high as the board, so each column scrolls inside it. */
		grid-auto-rows: minmax(0, 1fr);
		gap: 12px;
		overflow-x: auto;
		/* As a flex item it may be narrower than its columns, so it, not the
		   page, is what scrolls; positioned, so the visually hidden text inside
		   scrolls with it instead of widening the page. */
		min-width: 0;
		position: relative;
	}

	/* The carried card lifts off the board as it is picked up. It is fully
	   opaque, so the cards it passes over never show through it. */
	.carried {
		position: fixed;
		z-index: 10;
		pointer-events: none;
		border-radius: 6px;
		box-shadow: 0 8px 24px rgb(31 35 40 / 0.18);
		transform: rotate(var(--tilt)) scale(1.03);
		animation: lift var(--duration-short) var(--easing);
		transition: transform var(--duration-long) var(--easing);
	}

	/* Once dropped it glides into the gap and settles flat there. */
	.carried.landing {
		box-shadow: none;
		transform: none;
		transition:
			left var(--duration-long) var(--easing),
			top var(--duration-long) var(--easing),
			transform var(--duration-long) var(--easing),
			box-shadow var(--duration-long) var(--easing);
	}

	/* How many cards are carried, at the grabbed card's corner. */
	.count {
		position: absolute;
		top: -8px;
		right: -8px;
		min-width: 20px;
		padding: 2px 6px;
		box-sizing: border-box;
		border-radius: 10px;
		background: #1f2328;
		color: #fff;
		font-size: 0.75rem;
		text-align: center;
	}

	.selecting {
		position: fixed;
		z-index: 10;
		pointer-events: none;
		border: 1px solid #0969da;
		background: rgb(9 105 218 / 0.08);
	}

	@keyframes lift {
		from {
			box-shadow: none;
			transform: rotate(0deg) scale(1);
		}
	}
</style>
