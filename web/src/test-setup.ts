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
