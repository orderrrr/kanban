import { describe, expect, it } from 'vitest';
import { tabFor } from './tabs';

const tabs = ['first', 'middle', 'last'] as const;

describe('tabFor', () => {
	it('moves to the tab before or after with the arrow keys', () => {
		expect(tabFor('ArrowRight', tabs, 'first')).toBe('middle');
		expect(tabFor('ArrowLeft', tabs, 'last')).toBe('middle');
	});

	it('goes round the ends with the arrow keys', () => {
		expect(tabFor('ArrowRight', tabs, 'last')).toBe('first');
		expect(tabFor('ArrowLeft', tabs, 'first')).toBe('last');
	});

	it('moves to the first tab with Home and the last with End', () => {
		expect(tabFor('Home', tabs, 'middle')).toBe('first');
		expect(tabFor('End', tabs, 'middle')).toBe('last');
	});

	it('moves nowhere for any other key', () => {
		expect(tabFor('Enter', tabs, 'middle')).toBeNull();
		expect(tabFor('ArrowDown', tabs, 'middle')).toBeNull();
	});
});
