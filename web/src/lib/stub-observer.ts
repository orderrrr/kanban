// Test-only: a stand-in for the browser's `IntersectionObserver`, which jsdom
// lacks. Nothing in the page imports this file.

// The page reads only whether each entry shows.
type Report = (entries: { target: Element; isIntersecting: boolean }[]) => void;

export interface StubObserver {
	readonly root: Element | null;
	watched: Element[];
	// Reports that `element` shows, as a scroll into view would.
	show(element: Element): void;
}

// Gives a fresh observer class for one test, to stub `IntersectionObserver`
// with, and a way to find what the observers it made watch now.
export function stubObservers() {
	const made: StubObserver[] = [];

	class Observer implements StubObserver {
		watched: Element[] = [];
		readonly root: Element | null;
		private readonly report: Report;

		constructor(report: Report, options?: IntersectionObserverInit) {
			this.report = report;
			this.root = options?.root instanceof Element ? options.root : null;
			made.push(this);
		}

		observe(element: Element): void {
			this.watched.push(element);
		}

		unobserve(): void {}

		disconnect(): void {
			this.watched = [];
		}

		show(element: Element): void {
			this.report([{ target: element, isIntersecting: true }]);
		}
	}

	// Gives the element watched now, with the observer watching it, or null.
	function watching(): { observer: StubObserver; element: Element } | null {
		for (const observer of made) {
			const element = observer.watched[0];
			if (element !== undefined) return { observer, element };
		}
		return null;
	}

	return { Observer, watching };
}
