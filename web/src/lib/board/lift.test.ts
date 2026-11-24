import { describe, expect, it } from 'vitest';
import { landingIndex, seenMiddle } from './lift';

describe('seenMiddle', () => {
	const list = { top: 100, bottom: 400 };

	it('gives the middle of a row in view', () => {
		expect(seenMiddle({ top: 150, height: 50 }, list)).toBe(175);
	});

	it('puts a row scrolled out above the list before any pointer, and one below after', () => {
		expect(seenMiddle({ top: 20, height: 50 }, list)).toBe(-Infinity);
		expect(seenMiddle({ top: 420, height: 50 }, list)).toBe(Infinity);
	});

	it('lands a pointer below the rows in view after the last one seen, not among hidden rows', () => {
		const middles = [175, 275, Infinity, Infinity];
		expect(landingIndex(390, middles)).toBe(2);
	});
});

describe('landingIndex', () => {
	const middles = [100, 200, 300];

	it('lands before the first item whose middle is below the pointer', () => {
		expect(landingIndex(50, middles)).toBe(0);
		expect(landingIndex(150, middles)).toBe(1);
		expect(landingIndex(299, middles)).toBe(2);
	});

	it('lands last below every middle, and on an exact middle goes after it', () => {
		expect(landingIndex(350, middles)).toBe(3);
		expect(landingIndex(200, middles)).toBe(2);
	});

	it('lands first in an empty list', () => {
		expect(landingIndex(10, [])).toBe(0);
	});
});
