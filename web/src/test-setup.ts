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
