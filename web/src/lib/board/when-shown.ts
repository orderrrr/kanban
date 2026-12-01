// Calls `onShow` each time `element` scrolls into view within `root`, the
// list that scrolls it, or within the window when `root` is null. Gives the
// function that stops watching, for an effect's cleanup.
export function whenShown(element: Element, root: Element | null, onShow: () => void): () => void {
	const observer = new IntersectionObserver(
		(entries) => {
			if (entries.some((entry) => entry.isIntersecting)) onShow();
		},
		{ root }
	);
	observer.observe(element);
	return () => observer.disconnect();
}
