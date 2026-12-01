import { describe, expect, it } from 'vitest';
import { edgeSpeed, frameSeconds, glideDown, landingIndex, seenMiddle } from './lift';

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

describe('glideDown', () => {
	it('is 0 for a row that is not gliding', () => {
		expect(glideDown('none')).toBe(0);
	});

	it('gives the up and down part of a glide, as a 2D matrix gives it', () => {
		expect(glideDown('matrix(1, 0, 0, 1, 0, 30)')).toBe(30);
		expect(glideDown('matrix(1, 0, 0, 1, 12, -20)')).toBe(-20);
	});

	it('is 0 for a transform it cannot read', () => {
		expect(glideDown('')).toBe(0);
		expect(glideDown('translateY(30px)')).toBe(0);
	});

	it('is 0 for a glide only sideways', () => {
		expect(glideDown('matrix(1, 0, 0, 1, 12, 0)')).toBe(0);
	});

	it('gives the up and down part of a glide, as a 3D matrix gives it', () => {
		expect(glideDown('matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 30, 0, 1)')).toBe(30);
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

describe('edgeSpeed', () => {
	// A list from 100 to 500: its edge zones are 100 to 140 and 460 to 500.
	const start = 100;
	const end = 500;

	it('is 0 when the pointer is 40 px or more from both edges', () => {
		expect(edgeSpeed(300, start, end)).toBe(0);
		expect(edgeSpeed(140, start, end)).toBe(0);
		expect(edgeSpeed(460, start, end)).toBe(0);
	});

	it('grows toward the edge, to 1,200 px a second at it', () => {
		expect(edgeSpeed(480, start, end)).toBe(600);
		expect(edgeSpeed(490, start, end)).toBe(900);
		expect(edgeSpeed(500, start, end)).toBe(1200);
	});

	it('is negative near the start, positive near the end', () => {
		expect(edgeSpeed(110, start, end)).toBe(-900);
		expect(edgeSpeed(490, start, end)).toBe(900);
	});

	it('goes no faster than 1,200 px a second past an edge', () => {
		expect(edgeSpeed(90, start, end)).toBe(-1200);
		expect(edgeSpeed(520, start, end)).toBe(1200);
	});

	it('is 0 in the middle of a box too short for two whole zones', () => {
		expect(edgeSpeed(130, 100, 160)).toBe(0);
		expect(edgeSpeed(150, 100, 160)).toBeGreaterThan(0);
	});
});

describe('frameSeconds', () => {
	it('gives the time since the frame before, in seconds', () => {
		expect(frameSeconds(16)).toBe(0.016);
		expect(frameSeconds(8)).toBe(0.008);
	});

	it('counts a long frame, as after a switch to another tab, as 50 ms at most', () => {
		expect(frameSeconds(50)).toBe(0.05);
		expect(frameSeconds(51)).toBe(0.05);
		expect(frameSeconds(5000)).toBe(0.05);
	});
});
