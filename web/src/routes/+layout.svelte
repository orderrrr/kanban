<script lang="ts">
	import { version } from '$app/env';
	import type { Snippet } from 'svelte';
	import { localToday } from '../lib/board/dates';
	import { setApi, setToday } from '../lib/context';
	import { createHttpApi } from '../lib/http-api';
	import { stageColours } from '../lib/board/stages';
	import { pageColours } from '../lib/colours';
	import { durationLong, durationShort, easingCss } from '../lib/motion';

	interface Props {
		children: Snippet;
	}

	let { children }: Props = $props();

	// The root is the one place that reads the clock (Web 3.6) and creates the
	// `Api` (Web 1.3), so everything below gets them through context. The `Api`
	// talks to the server that serves this page; the page reports it when the
	// server cannot be reached.
	setToday(localToday(new Date()));
	// Called through a function, so `fetch` is never called apart from `window`.
	setApi(
		createHttpApi(
			(path, options) => fetch(path, options),
			(path) => new EventSource(path),
			version
		)
	);
</script>

<!-- Gives every component's CSS transitions the same timing as `motion.ts`,
	the shared colours of `colours.ts`, and the In progress orange of
	`stages.ts` as `--waiting`, the colour of what waits on the operator. -->
<div
	class="app"
	style:--duration-short="{durationShort}ms"
	style:--duration-long="{durationLong}ms"
	style:--easing={easingCss}
	style:--text={pageColours.text}
	style:--text-muted={pageColours.textMuted}
	style:--line={pageColours.line}
	style:--danger={pageColours.danger}
	style:--link={pageColours.link}
	style:--mark={pageColours.mark}
	style:--waiting={stageColours.in_progress}
>
	{@render children()}
</div>

<style>
	/* Only passes the timing, the colours and two sizes down; it adds no box
	   of its own. The header is `--header-height` high from 700 px, and the
	   page's banners lie just under it, clear of a sidebar's Close button. */
	.app {
		display: contents;
		color: var(--text);
		--header-height: 52px;
		--close-button-size: 36px;
	}

	/* When the system asks for reduced motion, nothing moves. */
	@media (prefers-reduced-motion: reduce) {
		:global(*),
		:global(*::before),
		:global(*::after) {
			transition-duration: 0s !important;
			animation-duration: 0s !important;
		}
	}

	:global(body) {
		margin: 0;
		font-family: system-ui, sans-serif;
		background: #f6f7f9;
	}

	/* While something is carried, nothing gets selected and the pointer shows it. */
	:global(body.lifting) {
		cursor: grabbing;
		user-select: none;
	}

	/* Text for a screen reader only; the second kind is hidden only on a
	   phone, where the page shortens what it shows. */
	:global(.visually-hidden) {
		position: absolute;
		width: 1px;
		height: 1px;
		overflow: hidden;
		clip-path: inset(50%);
		white-space: nowrap;
	}

	/* The same rules as above, on a phone only: CSS cannot apply one class's
	   rules under a media query, so they are written again. */
	@media (max-width: 699px) {
		:global(.visually-hidden-on-phone) {
			position: absolute;
			width: 1px;
			height: 1px;
			overflow: hidden;
			clip-path: inset(50%);
			white-space: nowrap;
		}
	}
</style>
