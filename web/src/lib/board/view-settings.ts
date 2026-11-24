// The one place the page keeps view settings in this browser: how the operator
// arranged the view, never board data, which stays on the server. Web 1.3, as
// amended, allows this one key, read and written only here.
import { panelWidthDefault, panelWidthMin } from './panel-width';

// This is where the settings are kept. Tests give a stand-in for `localStorage`.
export type ViewSettingsStorage = Pick<Storage, 'getItem' | 'setItem'>;

export const viewSettingsKey = 'kanban-view';

// Gives the browser's storage. It is read only inside the functions' `try`,
// as a browser that blocks site storage throws on reading it at all.
const browserStorage = (): ViewSettingsStorage => localStorage;

// Gives the saved width of the details panel, or the default when none is
// saved, the saved value is not one this page writes, or storage cannot be
// read. The caller fits it to the window.
export function readPanelWidth(storage: () => ViewSettingsStorage = browserStorage): number {
	let saved: unknown;
	try {
		saved = JSON.parse(storage().getItem(viewSettingsKey) ?? 'null');
	} catch {
		// Storage that is switched off, or a value that is not JSON: as if none.
		return panelWidthDefault;
	}
	if (typeof saved !== 'object' || saved === null || !('panelWidth' in saved)) {
		return panelWidthDefault;
	}
	const width = saved.panelWidth;
	if (typeof width !== 'number' || !Number.isSafeInteger(width) || width < panelWidthMin) {
		return panelWidthDefault;
	}
	return width;
}

// Saves the width of the details panel. A browser that will not store it loses
// only the setting, so the failure is dropped.
export function savePanelWidth(
	width: number,
	storage: () => ViewSettingsStorage = browserStorage
): void {
	try {
		storage().setItem(viewSettingsKey, JSON.stringify({ panelWidth: width }));
	} catch {
		// Storage that is full or switched off: the width stays for this visit only.
	}
}
