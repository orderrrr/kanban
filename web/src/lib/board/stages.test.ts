import { describe, expect, it } from 'vitest';
import { countsText, stageCounts } from './stages';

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
