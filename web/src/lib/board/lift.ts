// Picking things up with the pointer. A press only becomes a lift once the
// pointer has moved a few pixels, so clicks on the same element still work.

const liftDistanceMin = 5;

// Pressing on a field or a marked control means using it, never lifting what
// holds it. A ticket's ID and name are buttons that can also be grabbed, so
// buttons are marked one by one with `data-no-lift` rather than all excluded.
const controls = 'input, textarea, select, a, [data-no-lift]';

export interface Lifted {
	// Where in the lifted element it was grabbed, so it doesn't jump to the pointer.
	offsetX: number;
	offsetY: number;
	width: number;
	height: number;
}

export interface LiftHandlers {
	onLift: (lifted: Lifted, x: number, y: number) => void;
	onMove: (x: number, y: number) => void;
	onDrop: () => void;
	onCancel: () => void;
}

// Starts watching a press on `element`. Moves, the release and Escape are
// followed on the window until the press ends, then every listener is removed.
export function pressToLift(
	event: PointerEvent,
	element: HTMLElement,
	handlers: LiftHandlers
): void {
	if (event.button !== 0 || !event.isPrimary) return;
	if (event.target instanceof Element && event.target.closest(controls) !== null) return;
	event.stopPropagation();
	const startX = event.clientX;
	const startY = event.clientY;
	let lifting = false;

	function move(moved: PointerEvent): void {
		if (!lifting) {
			if (Math.hypot(moved.clientX - startX, moved.clientY - startY) < liftDistanceMin) return;
			lifting = true;
			const box = element.getBoundingClientRect();
			document.body.classList.add('lifting');
			handlers.onLift(
				{
					offsetX: startX - box.left,
					offsetY: startY - box.top,
					width: box.width,
					height: box.height
				},
				moved.clientX,
				moved.clientY
			);
		}
		moved.preventDefault();
		handlers.onMove(moved.clientX, moved.clientY);
	}

	function release(): void {
		finish();
		if (lifting) handlers.onDrop();
	}

	function cancel(): void {
		finish();
		if (lifting) handlers.onCancel();
	}

	// Escape cancels the press. Once a card is carried, it also marks the key
	// used so nothing else acts on it; it listens in the capture phase, so it
	// hears the key before any other listener on the window.
	function escape(pressed: KeyboardEvent): void {
		if (pressed.key !== 'Escape') return;
		if (lifting) pressed.preventDefault();
		cancel();
	}

	function finish(): void {
		document.body.classList.remove('lifting');
		window.removeEventListener('pointermove', move);
		window.removeEventListener('pointerup', release);
		window.removeEventListener('pointercancel', cancel);
		window.removeEventListener('keydown', escape, true);
	}

	window.addEventListener('pointermove', move);
	window.addEventListener('pointerup', release);
	window.addEventListener('pointercancel', cancel);
	window.addEventListener('keydown', escape, true);
}

// Gives where something dropped at height `y` lands among items whose middles
// are `middles`, top to bottom: before the first middle below `y`.
export function landingIndex(y: number, middles: number[]): number {
	const below = middles.findIndex((middle) => y < middle);
	return below === -1 ? middles.length : below;
}

// Gives where the gap moves to from `gap`, among cards whose resting middles
// are `middles` (top to bottom, the carried card left out, the gap open at
// `gap`), for a carried card at `carried`. It moves down past each card
// whose middle the carried card's bottom has passed, or else up past each
// card whose middle its top has passed. A card the gap passes moves a whole
// slot away, so going back needs the spacing between cards more: the gap
// never flickers at a middle line, whatever the cards' heights. The gap
// never moves into rows out of sight (middles of -Infinity above the list,
// Infinity below it), and a gap among them moves out past them. A gap past
// the end, as at the lift of a group (its place counts the carried cards
// above the grabbed one) or when a card was taken away meanwhile, starts
// from the end.
export function nextGap(
	carried: { top: number; bottom: number },
	middles: number[],
	gap: number
): number {
	const start = Math.min(gap, middles.length);
	let at = start;
	while (at < middles.length && carried.bottom > (middles[at] ?? Infinity)) at++;
	if (at !== start) return at;
	while (at > 0 && carried.top < (middles[at - 1] ?? -Infinity)) at--;
	return at;
}

// Gives the vertical middles of the elements matching `selector` inside
// `container`, in page order, each where it rests (without its glide) and as
// `seenMiddle` gives it against the list that holds it. A row leaving its
// list is inert and has no place to rest, so it is left out.
export function middlesOf(container: Element, selector: string): number[] {
	return [...container.querySelectorAll(`${selector}:not([inert])`)].map((item) => {
		const list = item.parentElement ?? container;
		const drawn = item.getBoundingClientRect();
		const resting = {
			top: drawn.top - glideDown(getComputedStyle(item).transform),
			height: drawn.height
		};
		return seenMiddle(resting, list.getBoundingClientRect());
	});
}

// Gives how far down a row's running glide draws it, from the row's
// transform as `getComputedStyle` gives it: `none`, or a 2D or 3D matrix,
// whose sixth or fourteenth value is the offset down. Taking it from the
// drawn box gives where the row rests, so a glide in flight never changes
// where a carried card would land. A transform it cannot read, as where no
// style is computed, counts as no glide, so a middle is never lost.
export function glideDown(transform: string): number {
	if (!transform.startsWith('matrix')) return 0;
	const values = transform
		.slice(transform.indexOf('(') + 1, -1)
		.split(',')
		.map(Number);
	const down = transform.startsWith('matrix3d') ? values[13] : values[5];
	return down ?? 0;
}

// Gives a row's vertical middle, or, for a row scrolled out of its list,
// a middle that puts it before every pointer (above the list) or after
// every pointer (below it). So a carried card lands among the rows in view,
// never in the hidden part of a list, where it would vanish.
export function seenMiddle(
	row: { top: number; height: number },
	list: { top: number; bottom: number }
): number {
	const middle = row.top + row.height / 2;
	if (middle < list.top) return -Infinity;
	if (middle > list.bottom) return Infinity;
	return middle;
}

// While a card is carried, what holds the cards scrolls when the pointer
// comes within `edgeZone` pixels of its edge, faster nearer the edge, up to
// `edgeSpeedMax` pixels a second. The speed is by time, not by frame, so a
// screen that draws 120 frames a second scrolls no faster than one at 60.
const edgeZone = 40;
const edgeSpeedMax = 1200;

// A frame longer than this, as when the browser stops drawing a tab that is
// not shown, counts as this long, so the scroll never jumps.
const frameMillisecondsMax = 50;

// Gives how fast to scroll, in pixels a second along one axis, for a pointer
// at `pointer` over a box from `start` to `end`: negative toward the start,
// positive toward the end, 0 away from both edges. In a box too short for two
// whole zones the two pulls offset each other, so its middle stays still.
export function edgeSpeed(pointer: number, start: number, end: number): number {
	return edgePull(end - pointer) - edgePull(pointer - start);
}

// Gives the pull of an edge `distance` pixels away: none outside the zone,
// the most at the edge or past it.
function edgePull(distance: number): number {
	if (distance >= edgeZone) return 0;
	return (edgeSpeedMax * (edgeZone - Math.max(0, distance))) / edgeZone;
}

// Gives the seconds a frame `milliseconds` after the one before stands for,
// at most `frameMillisecondsMax`.
export function frameSeconds(milliseconds: number): number {
	return Math.min(milliseconds, frameMillisecondsMax) / 1000;
}

// Gives the index of the column, among `boxes` left to right, that takes a
// carried card at `x`: the one under it, or, in the space between two, the
// nearer one (the left one when halfway), so a card held there never goes
// back. It gives none beyond the first and the last.
export function columnAt(x: number, boxes: { left: number; right: number }[]): number | null {
	const first = boxes[0];
	const last = boxes.at(-1);
	if (first === undefined || last === undefined || x < first.left || x > last.right) return null;
	let nearest = 0;
	let distanceNearest = Infinity;
	for (const [index, box] of boxes.entries()) {
		const distance = Math.max(box.left - x, x - box.right, 0);
		if (distance < distanceNearest) {
			nearest = index;
			distanceNearest = distance;
		}
	}
	return nearest;
}

// Says whether the point lies inside `element`'s box.
export function contains(element: Element, x: number, y: number): boolean {
	const box = element.getBoundingClientRect();
	return x >= box.left && x <= box.right && y >= box.top && y <= box.bottom;
}

// Attaches a press handler to a list row. The row is only a place to grab; the
// keyboard way to move the same thing is a control inside the row (a ticket's
// ID button).
export function grabbable(
	onPress: (event: PointerEvent) => void
): (element: HTMLElement) => () => void {
	return (element) => {
		element.addEventListener('pointerdown', onPress);
		return () => element.removeEventListener('pointerdown', onPress);
	};
}
