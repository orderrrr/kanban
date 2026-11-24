import { describe, expect, it } from 'vitest';
import { panelWidthMax, panelWidthWithin } from './panel-width';

describe('the details panel width', () => {
	it('may grow to half the window, but never below the narrowest', () => {
		expect(panelWidthMax(1440)).toBe(720);
		expect(panelWidthMax(1441)).toBe(720);
		expect(panelWidthMax(500)).toBe(280);
	});

	it('keeps a width within the limits for the window', () => {
		expect(panelWidthWithin(500, 1440)).toBe(500);
		expect(panelWidthWithin(100, 1440)).toBe(280);
		expect(panelWidthWithin(900, 1440)).toBe(720);
		expect(panelWidthWithin(400.6, 1440)).toBe(401);
		expect(panelWidthWithin(280, 1440)).toBe(280);
		expect(panelWidthWithin(720, 1440)).toBe(720);
	});
});
