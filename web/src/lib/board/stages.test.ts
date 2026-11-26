import { describe, expect, it } from 'vitest';
import { pageColours } from '../colours';
import { ticketColours } from '../types';
import { countsText, stageColours, stageCounts, ticketTints } from './stages';

const none = { backlog: 0, todo: 0, in_progress: 0, done: 0 };

describe('stageCounts', () => {
	it('gives nothing for no tickets', () => {
		expect(stageCounts(none)).toEqual([]);
	});

	it('gives each stage, Done first and Backlog last', () => {
		expect(stageCounts({ backlog: 1, todo: 1, in_progress: 1, done: 2 })).toEqual([
			{ stage: 'done', count: 2 },
			{ stage: 'in_progress', count: 1 },
			{ stage: 'todo', count: 1 },
			{ stage: 'backlog', count: 1 }
		]);
	});

	it('leaves out the stages with none', () => {
		expect(stageCounts({ ...none, todo: 1 })).toEqual([{ stage: 'todo', count: 1 }]);
	});
});

describe('countsText', () => {
	it('says each count in words, in the order given', () => {
		expect(
			countsText([
				{ stage: 'done', count: 2 },
				{ stage: 'in_progress', count: 1 },
				{ stage: 'todo', count: 1 },
				{ stage: 'backlog', count: 3 }
			])
		).toBe('2 done, 1 in progress, 1 to do, 3 in backlog');
	});

	it('says nothing for no counts', () => {
		expect(countsText([])).toBe('');
	});
});

describe('ticketTints', () => {
	// This is the text on a card: its name, its muted ID and dates, and the
	// "Overdue" label in the danger red.
	const texts = [pageColours.text, pageColours.textMuted, pageColours.danger];
	// These are the lines on a card besides the stage colours: the selection
	// outline is the link blue, and the decision line's border is the In
	// progress orange of `stageColours`. The overdue border is the danger red,
	// which the text check covers.
	const lines = [...Object.values(stageColours), pageColours.link];

	it('has an entry for every ticket colour', () => {
		expect(Object.keys(ticketTints).toSorted()).toEqual([...ticketColours].toSorted());
	});

	it.each(ticketColours)('keeps the text on %s at 4.5:1 or more', (colour) => {
		const { tint } = ticketTints[colour];
		for (const text of texts) expect(contrast(text, tint)).toBeGreaterThanOrEqual(4.5);
	});

	it.each(ticketColours)('keeps the stage colours and lines on %s at 3:1 or more', (colour) => {
		const { tint } = ticketTints[colour];
		for (const line of lines) {
			expect(contrast(line, tint)).toBeGreaterThanOrEqual(3);
		}
	});
});

// Gives the contrast ratio of two colours given as `#rrggbb`, as WCAG 2.2 defines it.
function contrast(one: string, other: string): number {
	const lighter = Math.max(luminance(one), luminance(other));
	const darker = Math.min(luminance(one), luminance(other));
	return (lighter + 0.05) / (darker + 0.05);
}

function luminance(colour: string): number {
	// Each channel is linearised from its two hex digits.
	const channel = (at: number) => {
		const value = parseInt(colour.slice(at, at + 2), 16) / 255;
		return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
	};
	return 0.2126 * channel(1) + 0.7152 * channel(3) + 0.0722 * channel(5);
}

describe('contrast', () => {
	it('gives 21 for black on white, 1 for a colour on itself', () => {
		expect(contrast('#000000', '#ffffff')).toBeCloseTo(21);
		expect(contrast('#ffffff', '#000000')).toBeCloseTo(21);
		expect(contrast('#59636e', '#59636e')).toBe(1);
	});

	it("gives the stage grey on white as the stage colours' comment says", () => {
		expect(contrast('#59636e', '#ffffff')).toBeCloseTo(6.11, 2);
	});
});
