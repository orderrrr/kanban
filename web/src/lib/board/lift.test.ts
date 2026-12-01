import { describe, expect, it } from 'vitest';
import {
	columnAt,
	edgeSpeed,
	frameSeconds,
	glideDown,
	landingIndex,
	nextGap,
	seenMiddle
} from './lift';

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
		expect(glideDown('matrix(1, 0)')).toBe(0);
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

describe('nextGap', () => {
	// Three cards resting around a gap at 1: the first above it, the other two
	// below. A card's middle is where the carried card's edge must pass.
	const middles = [100, 270, 370];

	it('stays while the carried card is between the middles either side', () => {
		expect(nextGap({ top: 110, bottom: 160 }, middles, 1)).toBe(1);
		expect(nextGap({ top: 100, bottom: 270 }, middles, 1)).toBe(1);
	});

	it("moves down past a card once the carried card's bottom passes its middle", () => {
		expect(nextGap({ top: 221, bottom: 271 }, middles, 1)).toBe(2);
	});

	it("moves up past a card once the carried card's top passes its middle", () => {
		expect(nextGap({ top: 99, bottom: 149 }, middles, 1)).toBe(0);
	});

	it('moves several places in one step, as after a quick move or a scroll', () => {
		expect(nextGap({ top: 400, bottom: 450 }, middles, 1)).toBe(3);
		expect(nextGap({ top: 400, bottom: 450 }, middles, 0)).toBe(3);
		expect(nextGap({ top: 0, bottom: 50 }, middles, 3)).toBe(0);
	});

	it('keeps a gap it just moved, inside the band between the two edges', () => {
		// The gap moved down past a card resting at 100 to 140 (middle 120),
		// with 10px between cards: that card now rests at 50 to 90 (middle
		// 70) above the gap. A 40px carried card whose bottom passed 120 has
		// its top at 81 or below, so it must go back up past 70, about 10px
		// more, to move the gap up again.
		expect(nextGap({ top: 81, bottom: 121 }, [70], 1)).toBe(1);
		expect(nextGap({ top: 69, bottom: 109 }, [70], 1)).toBe(0);
	});

	it('stops at the top and at the end', () => {
		expect(nextGap({ top: -500, bottom: -450 }, middles, 0)).toBe(0);
		expect(nextGap({ top: 900, bottom: 950 }, middles, 3)).toBe(3);
		expect(nextGap({ top: 10, bottom: 60 }, [], 0)).toBe(0);
	});

	it('never lands among rows scrolled out of sight, and leaves them for the rows in sight', () => {
		const inSight = [-Infinity, 150, 250, Infinity, Infinity];
		expect(nextGap({ top: 400, bottom: 450 }, inSight, 1)).toBe(3);
		expect(nextGap({ top: -400, bottom: -350 }, inSight, 3)).toBe(1);
		// The gap's own place scrolled out above: it moves down into sight.
		expect(nextGap({ top: 60, bottom: 110 }, [-Infinity, -Infinity, 150], 0)).toBe(2);
	});

	it('moves from the end when the cards are fewer than its place, as when one was taken away meanwhile', () => {
		expect(nextGap({ top: 0, bottom: 50 }, [100, 200], 3)).toBe(0);
		expect(nextGap({ top: 300, bottom: 350 }, [100, 200], 3)).toBe(2);
	});
});

describe('columnAt', () => {
	// Three columns 290px wide with 10px between them.
	const boxes = [
		{ left: 0, right: 290 },
		{ left: 300, right: 590 },
		{ left: 600, right: 890 }
	];

	it('gives the column under the point, its edges included', () => {
		expect(columnAt(100, boxes)).toBe(0);
		expect(columnAt(290, boxes)).toBe(0);
		expect(columnAt(300, boxes)).toBe(1);
		expect(columnAt(890, boxes)).toBe(2);
	});

	it('gives the nearer column in the space between two, the left one when halfway', () => {
		expect(columnAt(293, boxes)).toBe(0);
		expect(columnAt(297, boxes)).toBe(1);
		expect(columnAt(295, boxes)).toBe(0);
	});

	it('gives none beyond the first and the last column', () => {
		expect(columnAt(-1, boxes)).toBeNull();
		expect(columnAt(891, boxes)).toBeNull();
		expect(columnAt(10, [])).toBeNull();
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
