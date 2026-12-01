import { describe, expect, it } from 'vitest';
import type { Api } from '../api';
import { createFakeApi } from '../fake-api';
import type { ApiErrorCode, Column } from '../types';
import {
	ApiError,
	columns,
	decisionsMax,
	depthMax,
	textCharsMax,
	ticketCommentsMax,
	ticketsMax
} from '../types';
import { readSchedule } from './dates';
import type { Edit, PageData } from './edits';
import { commentPagesFrom } from './comment-pages';
import { levelFrom, type LevelState } from './level';
import { editFailureMessage, failureMessage, isPageFault, readsComments, send } from './edits';

const today = '2026-11-03';

function freshApi(): Api {
	const items = new Map<string, string>();
	return createFakeApi(
		{
			getItem: (key) => items.get(key) ?? null,
			setItem: (key, value) => void items.set(key, value)
		},
		today,
		() => new Date('2026-11-03T09:00:00Z')
	);
}

describe('send', () => {
	// What the page holds of the level under `parent`, and of the comment
	// pages of `sidebar` when it is open, as the Api gives them now.
	async function pageData(
		api: Api,
		parent: string | null,
		sidebar: string | null = null
	): Promise<PageData> {
		const level = levelFrom(await api.getLevel(parent));
		if (sidebar === null) return { level, comments: null };
		return { level, comments: commentPagesFrom(sidebar, await api.listComments(sidebar, null)) };
	}

	// The level after `send` applies its change locally must match the Api's
	// own, so the page never drifts from the server. The level open is the one
	// under `parent`. The page keeps the parent's progress as it read it (Web
	// 4.1), and the read the change event starts corrects it. So the progress
	// is checked as unchanged, then taken from that read before the levels are
	// compared.
	async function expectMatchesApi(edit: Edit, parent: string | null = null): Promise<LevelState> {
		const api = freshApi();
		const before = await pageData(api, parent);
		const apply = await send(api, edit);
		const after = apply(before);
		const read = await pageData(api, parent);
		expect(after.level.parentProgress).toEqual(before.level.parentProgress);
		expect(withReadProgress(after, read)).toEqual(read);
		return after.level;
	}

	// The page data `data` with the parent's progress of `read`.
	function withReadProgress(data: PageData, read: PageData): PageData {
		if (data.level.parent === null || read.level.parent === null) return data;
		return { ...data, level: { ...data.level, parentProgress: read.level.parentProgress } };
	}

	function columnIds(level: LevelState, column: Column): string[] {
		return level.columns[column].cards.map((card) => card.id);
	}

	it('appends a created ticket, at the top level or under a parent', async () => {
		const top = await expectMatchesApi({
			kind: 'createTicket',
			name: 'New',
			schedule: null,
			parent: null
		});
		expect(columnIds(top, 'backlog').at(-1)).toBe('TL-120');
		const under = await expectMatchesApi(
			{ kind: 'createTicket', name: 'New', schedule: null, parent: 'TL-21' },
			'TL-21'
		);
		expect(columnIds(under, 'backlog').at(-1)).toBe('TL-120');
	});

	it('replaces a renamed or rescheduled ticket where it was', async () => {
		const renamed = await expectMatchesApi({
			kind: 'renameTicket',
			ticketId: 'TL-1',
			name: 'Renamed'
		});
		expect(renamed.columns.in_progress.cards[0]?.name).toBe('Renamed');
		const schedule = { start: '2026-12-01', due: '2026-12-02' };
		const rescheduled = await expectMatchesApi(
			{ kind: 'setSchedule', ticketId: 'TL-6', schedule },
			'TL-4'
		);
		const card = columns
			.flatMap((column) => rescheduled.columns[column].cards)
			.find((each) => each.id === 'TL-6');
		expect(card?.schedule).toEqual(schedule);
	});

	it.each([
		[0, ['TL-8', 'TL-18']],
		[1, ['TL-18', 'TL-8']]
	])('places a ticket moved to Done at index %i, as the Api does', async (index, expected) => {
		const level = await expectMatchesApi({
			kind: 'moveTicket',
			ticketId: 'TL-8',
			column: 'done',
			index
		});
		expect(columnIds(level, 'done')).toEqual(expected);
	});

	it('reorders within a column, counting as if the ticket were already taken out', async () => {
		const level = await expectMatchesApi({
			kind: 'moveTicket',
			ticketId: 'TL-8',
			column: 'todo',
			index: 3
		});
		expect(columnIds(level, 'todo')).toEqual(['TL-11', 'TL-17', 'TL-24', 'TL-8']);
	});

	it('places a moved sub-ticket among its siblings only', async () => {
		const level = await expectMatchesApi(
			{ kind: 'moveTicket', ticketId: 'TL-7', column: 'done', index: 1 },
			'TL-1'
		);
		expect(columnIds(level, 'done')).toEqual(['TL-2', 'TL-7', 'TL-3']);
	});

	it('leaves the level alone for a ticket created under another level', async () => {
		await expectMatchesApi(
			{ kind: 'createTicket', name: 'New', schedule: null, parent: 'TL-21' },
			'TL-1'
		);
	});

	it('renames the open ticket, and its step in the trail', async () => {
		await expectMatchesApi({ kind: 'renameTicket', ticketId: 'TL-1', name: 'Renamed' }, 'TL-1');
	});

	it('takes out a removed ticket', async () => {
		// TL-5 has no comments, so the parent's comment count stays.
		const level = await expectMatchesApi({ kind: 'removeTicket', ticketId: 'TL-5' }, 'TL-4');
		expect(columnIds(level, 'done')).not.toContain('TL-5');
	});

	it("leaves the page's data alone for a comment added or removed, which the page reads again", async () => {
		const api = freshApi();
		const before = await pageData(api, 'TL-1', 'TL-1');
		expect((await send(api, { kind: 'addComment', ticketId: 'TL-1', text: 'Noted' }))(before)).toBe(
			before
		);
		expect((await send(api, { kind: 'removeComment', commentId: 'C-1' }))(before)).toBe(before);
		expect(await api.listComments('TL-1', null)).not.toEqual(before.comments);
	});

	it.each<[Edit['kind'], boolean]>([
		['addComment', true],
		['removeComment', true],
		['removeTicket', true],
		['createTicket', false],
		['renameTicket', true],
		['moveTicket', false]
	])('says whether %s changes comments, which the page reads again: %s', (kind, reads) => {
		const edits: Record<string, Edit> = {
			addComment: { kind: 'addComment', ticketId: 'TL-1', text: 'x' },
			removeComment: { kind: 'removeComment', commentId: 'C-1' },
			removeTicket: { kind: 'removeTicket', ticketId: 'TL-1' },
			createTicket: { kind: 'createTicket', name: 'x', schedule: null, parent: null },
			renameTicket: { kind: 'renameTicket', ticketId: 'TL-1', name: 'x' },
			moveTicket: { kind: 'moveTicket', ticketId: 'TL-1', column: 'done', index: 0 }
		};
		expect(readsComments(edits[kind]!)).toBe(reads);
	});

	it('adds a new ticket once, though a read already holds it', async () => {
		const api = freshApi();
		const addTicket = await send(api, {
			kind: 'createTicket',
			name: 'Made here',
			schedule: null,
			parent: 'TL-1'
		});
		// This read landed after the server made it, before this page applied it.
		const read = await pageData(api, 'TL-1');
		expect(addTicket(read)).toEqual(read);
	});

	it('rejects with the refusal, changing nothing', async () => {
		const api = freshApi();
		const before = await api.getLevel(null);
		await expect(send(api, { kind: 'removeTicket', ticketId: 'TL-1' })).rejects.toEqual(
			new ApiError('has_sub_tickets')
		);
		expect(await api.getLevel(null)).toEqual(before);
	});
});

describe('failureMessage', () => {
	// A part of each message, so a test fails if a code loses its own wording.
	const fragments: Record<ApiErrorCode, string> = {
		invalid_id: 'That ID',
		not_found: 'no longer on the board',
		blank: 'blank',
		too_long: `${textCharsMax} characters`,
		bad_schedule: 'start on or before the due date',
		bad_position: "move didn't work",
		bad_options: 'exactly one recommended',
		bad_answer: 'not one this decision offers',
		bad_colour: 'not one the board offers',
		has_sub_tickets: 'still has sub-tickets',
		already_decided: 'Reopen it',
		decision_limit: `${decisionsMax}`,
		comment_limit: `one ticket up to ${ticketCommentsMax}`,
		ticket_limit: `${ticketsMax} tickets`,
		depth_limit: `${depthMax} levels`
	};
	const codes: ApiErrorCode[] = [
		'invalid_id',
		'not_found',
		'blank',
		'too_long',
		'bad_schedule',
		'bad_position',
		'bad_options',
		'bad_answer',
		'bad_colour',
		'has_sub_tickets',
		'already_decided',
		'ticket_limit',
		'depth_limit',
		'comment_limit',
		'decision_limit'
	];

	it('lists every code', () => {
		expect(codes.toSorted()).toEqual(Object.keys(fragments).toSorted());
	});

	it.each(codes)('explains %s in its own plain words', (code) => {
		expect(failureMessage(new ApiError(code))).toContain(fragments[code]);
	});

	it('gives every code a different message', () => {
		const messages = codes.map((code) => failureMessage(new ApiError(code)));
		expect(new Set(messages).size).toBe(codes.length);
	});

	it('says something went wrong for anything else', () => {
		expect(failureMessage(new Error('down'))).toBe(
			'Something went wrong, and the change was not saved.'
		);
		expect(failureMessage('not even an error')).toBe(
			'Something went wrong, and the change was not saved.'
		);
	});
});

describe('editFailureMessage', () => {
	const remove: Edit = { kind: 'removeTicket', ticketId: 'TL-209' };

	it('names the ticket a refused remove still has sub-tickets under', () => {
		expect(editFailureMessage(new ApiError('has_sub_tickets'), remove)).toBe(
			'TL-209 still has sub-tickets: remove or move them first.'
		);
	});

	it('says what failureMessage says for any other refusal of a remove', () => {
		expect(editFailureMessage(new ApiError('not_found'), remove)).toBe(
			failureMessage(new ApiError('not_found'))
		);
	});

	it('says what failureMessage says for a failure that is not a refusal', () => {
		expect(editFailureMessage(new Error('down'), remove)).toBe(failureMessage(new Error('down')));
	});

	it('says what failureMessage says for a refusal of another edit', () => {
		const rename: Edit = { kind: 'renameTicket', ticketId: 'TL-209', name: '' };
		expect(editFailureMessage(new ApiError('blank'), rename)).toBe(
			failureMessage(new ApiError('blank'))
		);
	});
});

describe('isPageFault', () => {
	it('treats invalid_id, bad_position and anything that is not a refusal as page faults', () => {
		expect(isPageFault(new ApiError('invalid_id'))).toBe(true);
		expect(isPageFault(new ApiError('bad_position'))).toBe(true);
		expect(isPageFault(new Error('down'))).toBe(true);
	});

	it.each<ApiErrorCode>(['blank', 'not_found', 'has_sub_tickets', 'depth_limit'])(
		"treats %s as the user's",
		(code) => {
			expect(isPageFault(new ApiError(code))).toBe(false);
		}
	);
});

describe('readSchedule', () => {
	it('reads both empty as no schedule, and both filled as that schedule', () => {
		expect(readSchedule('', '')).toEqual({ schedule: null });
		expect(readSchedule('2026-11-03', '2026-11-04')).toEqual({
			schedule: { start: '2026-11-03', due: '2026-11-04' }
		});
	});

	it('gives null when only one date is filled', () => {
		expect(readSchedule('2026-11-03', '')).toBeNull();
		expect(readSchedule('', '2026-11-04')).toBeNull();
	});
});
