import { fieldSelector } from './overlay-keys';

// The keys that open the search over the page, and the search dialog's
// element ID, which the Search button names in `aria-controls`.

export const searchDialogId = 'search-dialog';

// Says whether the page runs on a Mac (or an iPhone or iPad), where Cmd is
// the key that goes with K, and Ctrl+K in a field deletes to the end of the
// line.
function onMac(): boolean {
	return /Mac|iPhone|iPad/.test(navigator.platform);
}

// This is how the Search button's tip names the keys.
export function searchKeysHint(): string {
	return onMac() ? '⌘K' : 'Ctrl+K';
}

// Says whether a keypress opens the search: Cmd+K on a Mac, Ctrl+K elsewhere,
// with no other key held, and not in a text field outside the search, where
// moving focus out would save what is half typed (the operator, 26/11/2026).
export function opensSearch(event: KeyboardEvent): boolean {
	if (event.key.toLowerCase() !== 'k' || event.shiftKey || event.altKey) return false;
	const held = onMac() ? event.metaKey && !event.ctrlKey : event.ctrlKey && !event.metaKey;
	if (!held) return false;
	const target = event.target;
	if (!(target instanceof Element)) return true;
	const inField = target.closest(fieldSelector) !== null;
	return !inField || target.closest(`#${searchDialogId}`) !== null;
}
