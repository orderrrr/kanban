<!-- The line between the details panel and the board, which the operator drags,
	or moves with the arrow keys, to make the panel wider or narrower. -->
<script lang="ts">
	interface Props {
		width: number;
		min: number;
		max: number;
		// Asks for a new width while it changes; the owner keeps it in its limits.
		onResize: (width: number) => void;
		// Says a change has ended, so the width can be kept.
		onDone: () => void;
	}

	let { width, min, max, onResize, onDone }: Props = $props();

	// One key press moves the line this far.
	const step = 16;

	// This holds the drag under way: which pointer, and where it and the width started.
	let drag: { pointerId: number; xStart: number; widthStart: number } | null = $state(null);

	// While the line is dragged, the pointer keeps its shape over the whole page
	// and no text is selected. The cleanup also covers a handle that goes away
	// in the middle of a drag.
	$effect(() => {
		if (drag === null) return;
		document.body.classList.add('resizing');
		return () => document.body.classList.remove('resizing');
	});

	function moveOnKey(event: KeyboardEvent): void {
		let next: number;
		switch (event.key) {
			case 'ArrowLeft':
				next = width - step;
				break;
			case 'ArrowRight':
				next = width + step;
				break;
			case 'Home':
				next = min;
				break;
			case 'End':
				next = max;
				break;
			default:
				return;
		}
		event.preventDefault();
		onResize(next);
		onDone();
	}

	// The handle captures the pointer, so the drag follows it past the line and
	// out of the window, and the browser says when it lets the pointer go.
	function startDrag(event: PointerEvent & { currentTarget: HTMLElement }): void {
		if (event.button !== 0 || !event.isPrimary || drag !== null) return;
		event.preventDefault();
		event.currentTarget.setPointerCapture(event.pointerId);
		drag = { pointerId: event.pointerId, xStart: event.clientX, widthStart: width };
	}

	function followDrag(event: PointerEvent): void {
		if (drag === null || event.pointerId !== drag.pointerId) return;
		onResize(drag.widthStart + event.clientX - drag.xStart);
	}

	function endDrag(event: PointerEvent): void {
		if (drag === null || event.pointerId !== drag.pointerId) return;
		drag = null;
		onDone();
	}
</script>

<!-- A focusable separator is how a keyboard moves a split (the ARIA window
	splitter pattern), so it takes focus and keys though it is not a button. -->
<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
<div
	class="resizer"
	role="separator"
	aria-orientation="vertical"
	aria-label="Resize the details panel"
	aria-valuenow={width}
	aria-valuemin={min}
	aria-valuemax={max}
	tabindex="0"
	onkeydown={moveOnKey}
	onpointerdown={startDrag}
	onpointermove={followDrag}
	onpointerup={endDrag}
	onpointercancel={endDrag}
	onlostpointercapture={endDrag}
></div>

<style>
	/* A wide grip over the thin line, so the line is easy to catch. */
	.resizer {
		flex: none;
		width: 9px;
		margin: 0 -4px;
		position: relative;
		z-index: 1;
		cursor: col-resize;
		touch-action: none;
	}

	.resizer::after {
		content: '';
		position: absolute;
		top: 0;
		bottom: 0;
		left: 4px;
		width: 1px;
		background: #d8dee4;
	}

	.resizer:hover::after,
	.resizer:focus-visible::after {
		left: 3px;
		width: 3px;
		background: #0969da;
	}

	.resizer:focus-visible {
		outline: none;
	}

	:global(body.resizing) {
		cursor: col-resize;
		user-select: none;
	}
</style>
