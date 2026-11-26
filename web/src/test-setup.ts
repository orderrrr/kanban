import { streamConnecting } from './lib/http-api';

// jsdom has no Web Animations, but Svelte asks an element leaving an animated
// list what animations it is running. Tests run with no motion (`motion.ts`),
// so the true answer there is always none.
if (typeof Element !== 'undefined' && !('getAnimations' in Element.prototype)) {
	Object.defineProperty(Element.prototype, 'getAnimations', { value: () => [] });
}

// jsdom has no layout, so nothing ever changes size: an observer that never
// reports. Tests that need a size stub the observer themselves.
if (typeof window !== 'undefined' && !('ResizeObserver' in window)) {
	Object.defineProperty(window, 'ResizeObserver', {
		configurable: true,
		writable: true,
		value: class {
			observe(): void {}
			unobserve(): void {}
			disconnect(): void {}
		}
	});
}

// jsdom has no layout, so nothing ever scrolls into view: an observer that
// never reports. Tests of loading on scroll put in one they trigger.
if (typeof window !== 'undefined' && !('IntersectionObserver' in window)) {
	Object.defineProperty(window, 'IntersectionObserver', {
		configurable: true,
		writable: true,
		value: class {
			observe(): void {}
			unobserve(): void {}
			disconnect(): void {}
		}
	});
}

// jsdom has no `EventSource`, which the root layout opens to watch the board:
// a stream that never opens. Tests that watch drive an `Api` of their own.
if (typeof window !== 'undefined' && !('EventSource' in window)) {
	Object.defineProperty(window, 'EventSource', {
		configurable: true,
		writable: true,
		value: class {
			readonly readyState = streamConnecting;
			addEventListener(): void {}
			close(): void {}
		}
	});
}

// jsdom has no `matchMedia`, which Svelte's `MediaQuery` asks. This one
// answers `(max-width: Npx)` from `window.innerWidth`, which tests set, and
// reports a change on each `resize` event. It answers that reduced motion is
// asked for, so tests run with no motion (`motion.ts`) and wait on nothing.
if (typeof window !== 'undefined' && typeof window.matchMedia !== 'function') {
	Object.defineProperty(window, 'matchMedia', {
		configurable: true,
		writable: true,
		value: (query: string) => {
			const widest = /max-width:\s*([\d.]+)px/.exec(query)?.[1];
			const matches = () =>
				query.includes('prefers-reduced-motion: reduce') ||
				(widest !== undefined && window.innerWidth <= Number(widest));
			// Each listener hears the window's resize events while it listens.
			const onResize = new Map<(event: Event) => void, () => void>();
			return {
				media: query,
				get matches() {
					return matches();
				},
				addEventListener: (_type: string, listener: (event: Event) => void) => {
					const forward = () => listener(new Event('change'));
					onResize.set(listener, forward);
					window.addEventListener('resize', forward);
				},
				removeEventListener: (_type: string, listener: (event: Event) => void) => {
					const forward = onResize.get(listener);
					if (forward !== undefined) window.removeEventListener('resize', forward);
					onResize.delete(listener);
				}
			};
		}
	});
}

// jsdom's `<dialog>` has no `showModal`: this one opens it and gives focus
// to its first control, as a browser does, without the browser's focus trap
// and inert page, which the browser checks cover.
if (typeof HTMLDialogElement !== 'undefined' && !('showModal' in HTMLDialogElement.prototype)) {
	Object.defineProperty(HTMLDialogElement.prototype, 'showModal', {
		value(this: HTMLDialogElement) {
			this.open = true;
			const first = this.querySelector('input, button, textarea, select, [tabindex]');
			if (first instanceof HTMLElement) first.focus();
		}
	});
}

// jsdom has no layout, so nothing scrolls: an element taken into view stays.
if (typeof Element !== 'undefined' && !('scrollIntoView' in Element.prototype)) {
	Object.defineProperty(Element.prototype, 'scrollIntoView', {
		configurable: true,
		writable: true,
		value: () => {}
	});
}
