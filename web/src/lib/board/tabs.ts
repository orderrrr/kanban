// The keys of a tab list, as the tabs pattern has them: the arrow keys move
// to the tab before or after, round the ends, and Home and End to the first
// and the last. The stage tabs and the decision tabs both use them.

// Gives the tab a key moves to from `chosen` among `tabs`, or null for a key
// that moves nowhere.
export function tabFor<Tab>(key: string, tabs: readonly Tab[], chosen: Tab): Tab | null {
	const at = tabs.indexOf(chosen);
	switch (key) {
		case 'ArrowLeft':
			return tabs[(at + tabs.length - 1) % tabs.length] ?? null;
		case 'ArrowRight':
			return tabs[(at + 1) % tabs.length] ?? null;
		case 'Home':
			return tabs[0] ?? null;
		case 'End':
			return tabs[tabs.length - 1] ?? null;
		default:
			return null;
	}
}
