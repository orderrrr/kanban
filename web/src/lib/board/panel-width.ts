// The rules for how wide the ticket view's details panel may be.

export const panelWidthDefault = 400;
export const panelWidthMin = 280;

// Gives the widest the panel may be in a window `windowWidth` wide: half the
// window, so the board keeps the rest, but never below the narrowest.
export function panelWidthMax(windowWidth: number): number {
	return Math.max(panelWidthMin, Math.floor(windowWidth / 2));
}

// Gives `width` as a whole number of pixels within the limits for the window.
export function panelWidthWithin(width: number, windowWidth: number): number {
	return Math.min(panelWidthMax(windowWidth), Math.max(panelWidthMin, Math.round(width)));
}
