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

// jsdom has no `EventSource`, which the root layout opens to watch the board:
// a stream that never opens. Tests that watch drive an `Api` of their own.
if (typeof window !== 'undefined' && !('EventSource' in window)) {
	Object.defineProperty(window, 'EventSource', {
		configurable: true,
		writable: true,
		value: class {
			readonly readyState = 0;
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
			const listeners = new Set<(event: Event) => void>();
			window.addEventListener('resize', () => {
				for (const listener of listeners) listener(new Event('change'));
			});
			return {
				media: query,
				get matches() {
					return matches();
				},
				addEventListener: (_type: string, listener: (event: Event) => void) =>
					listeners.add(listener),
				removeEventListener: (_type: string, listener: (event: Event) => void) =>
					listeners.delete(listener)
			};
		}
	});
}
