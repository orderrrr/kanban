import { describe, expect, it } from 'vitest';
import type { Api } from './api';
import type { BoardStorage } from './fake-api';
import {
	MalformedRequest,
	UnreadableBoard,
	createFakeApi,
	decisionLimitReached,
	storageKey
} from './fake-api';
import type { Answer, ApiErrorCode, DecisionOption, DecisionTab } from './types';
import {
	ApiError,
	answerCharsMax,
	decisionPageDecisions,
	decisionsMax,
	generatedNumberMax,
	isDecision,
	isDecisionPage,
	noteCharsMax,
	optionCostCharsMax,
	optionLabelCharsMax,
	optionsMax,
	questionCharsMax,
	textCharsMax
} from './types';

const today = '2026-11-03';
// The fake API's clock, fixed so decision times are known.
const at = '2026-11-03T09:00:00.000Z';
const clock = () => new Date(at);

// This is a stand-in for `localStorage`.
class MemoryStorage implements BoardStorage {
	items = new Map<string, string>();

	getItem(key: string): string | null {
		return this.items.get(key) ?? null;
	}

	setItem(key: string, value: string): void {
		this.items.set(key, value);
	}
}

const recommended: DecisionOption = { label: 'Keep it', cost: 'No setup', recommended: true };
const other: DecisionOption = { label: 'Move it', cost: 'An hour', recommended: false };
const options = [recommended, other];

// Gives a fake `Api` over an empty board, and its storage. `now` is its clock.
function emptyApi(now: () => Date = clock): { api: Api; storage: MemoryStorage } {
	const storage = new MemoryStorage();
	const board = { tickets: [], generatedNumberNext: 1, comments: [], commentNumberNext: 1 };
	storage.items.set(storageKey, JSON.stringify(board));
	return { api: createFakeApi(storage, today, now), storage };
}

// This many decisions fill two pages of a tab and half of a third.
const decisionCount = decisionPageDecisions * 2 + Math.floor(decisionPageDecisions / 2);

// Gives `count` more options, none recommended, each with its own label.
function moreOptions(count: number): DecisionOption[] {
	return Array.from({ length: count }, (_unused, index) => ({
		label: `Way ${index + 3}`,
		cost: 'Some',
		recommended: false
	}));
}

// Gives a clock that moves one second forward on each read.
function movingClock(): () => Date {
	let seconds = 0;
	return () => new Date(Date.UTC(2026, 10, 3, 9, 0, seconds++));
}

// Gives a fake `Api` over a saved board that holds TL-1 and `decisions`.
function savedDecisionsApi(decisions: unknown, decisionNumberNext: unknown): Api {
	const storage = new MemoryStorage();
	const ticket = {
		id: 'TL-1',
		name: 'Top',
		column: 'todo',
		schedule: null,
		parent: null,
		description: '',
		colour: null
	};
	const board = {
		tickets: [ticket],
		generatedNumberNext: 2,
		comments: [],
		commentNumberNext: 1,
		decisions,
		decisionNumberNext
	};
	storage.items.set(storageKey, JSON.stringify(board));
	return createFakeApi(storage, today, clock);
}

// This is a decision as the fake saves it, on TL-1, open.
function savedDecision(id: string): object {
	return {
		id,
		ticketId: 'TL-1',
		question: 'Where?',
		options,
		askedBy: 'agent-a',
		askedAt: at,
		state: { open: true }
	};
}

// Makes TL-1 with TL-2 under it, TL-3 under TL-2, and TL-4 at the top.
async function nested(api: Api): Promise<void> {
	await api.createTicket('Top', null, null);
	await api.createTicket('Middle', null, 'TL-1');
	await api.createTicket('Deep', null, 'TL-2');
	await api.createTicket('Other', null, null);
}

async function ask(api: Api, ticketId: string, question = 'Where?'): Promise<string> {
	return (await api.askDecision(ticketId, question, options, 'agent-a')).id;
}

async function expectRefused(request: Promise<unknown>, code: ApiErrorCode): Promise<void> {
	const error = await request.then(
		() => null,
		(reason: unknown) => reason
	);
	expect(error).toEqual(new ApiError(code));
}

async function ids(api: Api, scope: string | null, tab: DecisionTab): Promise<string[]> {
	return (await api.listDecisions(scope, tab, null)).decisions.map((decision) => decision.id);
}

describe('askDecision', () => {
	it('asks an open decision on a ticket, trimmed, stamped and numbered', async () => {
		const { api } = emptyApi();
		await nested(api);
		const padded = options.map((option) => ({ ...option, label: ` ${option.label}\n` }));
		const decision = await api.askDecision('TL-3', '  Where?  ', padded, ' agent-a ');
		expect(decision).toEqual({
			id: 'D-1',
			ticketId: 'TL-3',
			ticketName: 'Deep',
			question: 'Where?',
			options,
			askedBy: 'agent-a',
			askedAt: at,
			state: { open: true }
		});
		expect(isDecision(decision)).toBe(true);
		expect((await api.askDecision('TL-1', 'Next?', options, 'agent-a')).id).toBe('D-2');
	});

	it('refuses in the error order: the ticket, blank texts, long texts, then the options', async () => {
		const { api } = emptyApi();
		await nested(api);
		const long = 'q'.repeat(questionCharsMax + 1);
		await expectRefused(api.askDecision('TL-0', '', [], ''), 'invalid_id');
		await expectRefused(api.askDecision('TL-9', '', [], ''), 'not_found');
		const blankCost = [{ ...recommended, cost: ' ' }, other];
		await expectRefused(api.askDecision('TL-1', long, blankCost, 'agent-a'), 'blank');
		await expectRefused(api.askDecision('TL-1', 'Where?', options, ''), 'blank');
		await expectRefused(api.askDecision('TL-1', long, options.slice(0, 1), 'agent-a'), 'too_long');
		const longLabel = [{ ...recommended, label: 'l'.repeat(optionLabelCharsMax + 1) }, other];
		await expectRefused(api.askDecision('TL-1', 'Where?', longLabel, 'agent-a'), 'too_long');
		const longName = 'a'.repeat(textCharsMax + 1);
		await expectRefused(api.askDecision('TL-1', 'Where?', options, longName), 'too_long');
		await expectRefused(
			api.askDecision('TL-1', 'Where?', options.slice(0, 1), 'agent-a'),
			'bad_options'
		);
	});

	it.each([
		['one option', options.slice(0, 1)],
		['one option past optionsMax', [...options, ...moreOptions(optionsMax + 1 - options.length)]],
		['no recommended option', options.map((option) => ({ ...option, recommended: false }))],
		['two recommended options', options.map((option) => ({ ...option, recommended: true }))],
		['two labels the same after the trim', [recommended, { ...other, label: ' Keep it ' }]]
	])('refuses %s as bad_options', async (_why, given) => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		await expectRefused(api.askDecision('TL-1', 'Where?', given, 'agent-a'), 'bad_options');
	});

	it('takes a decision at every limit, and records one at the answer and note limits', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		const atLimit = [
			{
				label: 'é'.repeat(optionLabelCharsMax),
				cost: 'é'.repeat(optionCostCharsMax),
				recommended: true
			},
			other,
			...moreOptions(optionsMax - 2)
		];
		const question = 'é'.repeat(questionCharsMax);
		const name = 'é'.repeat(textCharsMax);
		const asked = await api.askDecision('TL-1', question, atLimit, name);
		expect([asked.question, asked.options, asked.askedBy]).toEqual([question, atLimit, name]);
		const answer = { other: 'é'.repeat(answerCharsMax) };
		const note = 'é'.repeat(noteCharsMax);
		const recorded = await api.recordDecision('TL-1', question, atLimit, name, answer, note);
		expect(recorded.state).toMatchObject({ answer, note });
	});

	it('takes two labels that differ only in letter case', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		const cased = [recommended, { ...other, label: 'keep it' }];
		expect((await api.askDecision('TL-1', 'Where?', cased, 'agent-a')).options).toEqual(cased);
	});

	it('fails a request no typed page could send as malformed', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		await expect(
			// @ts-expect-error The options are not a list.
			api.askDecision('TL-1', 'Where?', 'two', 'agent-a')
		).rejects.toBeInstanceOf(MalformedRequest);
		const notAnOption = [{ label: 'Keep it', cost: 'None', recommended: 'yes' }, other];
		await expect(
			// @ts-expect-error An option's "recommended" is not true or false.
			api.askDecision('TL-1', 'Where?', notAnOption, 'agent-a')
		).rejects.toBeInstanceOf(MalformedRequest);
	});

	it('keeps its decisions after a reload, and loads a board saved before decisions', async () => {
		const { api, storage } = emptyApi();
		await api.createTicket('Top', null, null);
		await ask(api, 'TL-1');
		const again = createFakeApi(storage, today, clock);
		expect(await ids(again, null, 'open')).toEqual(['D-1']);
		const { api: older } = emptyApi();
		expect(await older.listDecisions(null, 'open', null)).toEqual({
			decisions: [],
			next: null,
			counts: { open: 0, decided: 0 }
		});
	});
});

describe('a saved board with decisions', () => {
	it('lists saved decisions in number order, though saved out of order', async () => {
		const api = savedDecisionsApi([savedDecision('D-2'), savedDecision('D-1')], 3);
		expect(await ids(api, null, 'open')).toEqual(['D-1', 'D-2']);
	});

	it.each([
		['decisions that are not a list', {}, 2],
		['no next number', [savedDecision('D-1')], undefined],
		['a next number not above every ID', [savedDecision('D-1')], 1],
		['an ID twice', [savedDecision('D-1'), savedDecision('D-1')], 2],
		['a decision on a ticket not there', [{ ...savedDecision('D-1'), ticketId: 'TL-9' }], 2],
		['a decision that is not one', [{ ...savedDecision('D-1'), options: [] }], 2]
	])('refuses a save with %s as unreadable', (_why, decisions, next) => {
		expect(() => savedDecisionsApi(decisions, next)).toThrow(UnreadableBoard);
	});
});

describe('the decision limit', () => {
	it('comes after the options and the answer, at the last number', async () => {
		const api = savedDecisionsApi([], generatedNumberMax + 1);
		await expectRefused(
			api.askDecision('TL-1', 'Where?', options.slice(0, 1), 'agent-a'),
			'bad_options'
		);
		await expectRefused(
			api.recordDecision('TL-1', 'Where?', options, 'agent-a', { option: 2 }, ''),
			'bad_answer'
		);
		await expectRefused(api.askDecision('TL-1', 'Where?', options, 'agent-a'), 'decision_limit');
		await expectRefused(api.askDecision(null, 'Where?', options, 'agent-a'), 'decision_limit');
		await expectRefused(
			api.recordDecision(null, 'Where?', options, 'agent-a', { option: 0 }, ''),
			'decision_limit'
		);
	});
});

describe('the decision limit, as counts', () => {
	it('takes decisions up to decisionsMax, and refuses one more', () => {
		expect(decisionLimitReached(decisionsMax - 1, generatedNumberMax)).toBe(false);
		expect(decisionLimitReached(decisionsMax, 1)).toBe(true);
		expect(decisionLimitReached(0, generatedNumberMax + 1)).toBe(true);
	});
});

describe('recordDecision', () => {
	it("records an agent's own decision, decided with its answer and trimmed note", async () => {
		const { api } = emptyApi(movingClock());
		await api.createTicket('Top', null, null);
		const decision = await api.recordDecision(
			'TL-1',
			'Where?',
			options,
			'agent-b',
			{ other: ' Both ' },
			' Cheaper. '
		);
		// It is asked and decided at one time.
		expect(decision.state).toEqual({
			open: false,
			answer: { other: 'Both' },
			decidedBy: { agent: 'agent-b' },
			decidedAt: decision.askedAt,
			note: 'Cheaper.'
		});
		expect(await ids(api, null, 'decided')).toEqual([decision.id]);
	});

	it('takes an empty note, and refuses a bad answer, a blank or long answer, a long note', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		const record = (answer: Answer, note: string) =>
			api.recordDecision('TL-1', 'Where?', options, 'agent-b', answer, note);
		expect((await record({ option: 1 }, '  ')).state).toMatchObject({ note: '' });
		await expectRefused(record({ option: 2 }, ''), 'bad_answer');
		await expectRefused(record({ other: ' ' }, ''), 'blank');
		await expectRefused(record({ other: 'o'.repeat(answerCharsMax + 1) }, ''), 'too_long');
		await expectRefused(record({ option: 0 }, 'n'.repeat(noteCharsMax + 1)), 'too_long');
		// A blank text comes before a bad answer.
		await expectRefused(
			api.recordDecision('TL-1', 'Where?', options, ' ', { option: 9 }, ''),
			'blank'
		);
	});
});

describe('listDecisions', () => {
	it('lists a decision on its ticket, each ticket above it and the board, and nowhere else', async () => {
		const { api } = emptyApi();
		await nested(api);
		const id = await ask(api, 'TL-3');
		for (const scope of ['TL-3', 'TL-2', 'TL-1', null]) {
			expect(await ids(api, scope, 'open')).toEqual([id]);
		}
		expect(await ids(api, 'TL-4', 'open')).toEqual([]);
		const page = await api.listDecisions('TL-2', 'open', null);
		expect(page.counts).toEqual({ open: 1, decided: 0 });
		expect(page.decisions[0]?.ticketName).toBe('Deep');
	});

	it('lists open decisions oldest first and decided ones newest first', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		for (let count = 0; count < 4; count += 1) await ask(api, 'TL-1');
		await api.decide('D-1', { option: 0 });
		await api.decide('D-3', { option: 0 });
		expect(await ids(api, null, 'open')).toEqual(['D-2', 'D-4']);
		expect(await ids(api, null, 'decided')).toEqual(['D-3', 'D-1']);
		expect((await api.listDecisions(null, 'decided', null)).counts).toEqual({
			open: 2,
			decided: 2
		});
	});

	it(`pages ${decisionCount} decisions to the end, ${decisionPageDecisions} at a time, each once in order`, async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		for (let count = 0; count < decisionCount; count += 1) await ask(api, 'TL-1');
		const seen: string[] = [];
		const sizes: number[] = [];
		let after: string | null = null;
		do {
			const page = await api.listDecisions('TL-1', 'open', after);
			expect(isDecisionPage(page)).toBe(true);
			sizes.push(page.decisions.length);
			seen.push(...page.decisions.map((decision) => decision.id));
			after = page.next;
		} while (after !== null && sizes.length < 5);
		expect(sizes).toEqual([
			decisionPageDecisions,
			decisionPageDecisions,
			decisionCount - 2 * decisionPageDecisions
		]);
		expect(seen).toEqual(
			Array.from({ length: decisionCount }, (_unused, index) => `D-${index + 1}`)
		);
	});

	it('gives each decision that stays in a tab once, in order, while others change between pages', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		for (let count = 0; count < decisionCount; count += 1) await ask(api, 'TL-1');
		const first = await api.listDecisions(null, 'open', null);
		// One ahead of the cursor is decided, one behind it reopened after a
		// decide, and the cursor's own decision is decided.
		const ahead = `D-${decisionPageDecisions + 5}`;
		const behind = `D-${decisionPageDecisions - 5}`;
		await api.decide(ahead, { option: 0 });
		await api.decide(behind, { option: 0 });
		await api.reopen(behind);
		await api.decide(`D-${decisionPageDecisions}`, { option: 0 });
		const seen = first.decisions.map((decision) => decision.id);
		let after = first.next;
		while (after !== null) {
			const page = await api.listDecisions(null, 'open', after);
			seen.push(...page.decisions.map((decision) => decision.id));
			after = page.next;
		}
		const stayed = Array.from(
			{ length: decisionCount },
			(_unused, index) => `D-${index + 1}`
		).filter((id) => id !== ahead);
		expect(seen).toEqual(stayed);
	});

	it(`pages the decided tab to the end, newest first, ${decisionPageDecisions} at a time`, async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		for (let count = 0; count < decisionCount; count += 1) {
			await api.decide(await ask(api, 'TL-1'), { option: 0 });
		}
		const seen: string[] = [];
		let after: string | null = null;
		let pages = 0;
		do {
			const page = await api.listDecisions(null, 'decided', after);
			seen.push(...page.decisions.map((decision) => decision.id));
			after = page.next;
			pages += 1;
		} while (after !== null && pages < 5);
		const newestFirst = Array.from(
			{ length: decisionCount },
			(_unused, index) => `D-${decisionCount - index}`
		);
		expect(seen).toEqual(newestFirst);
	});

	it(`gives no cursor for a tab of exactly ${decisionPageDecisions}`, async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		for (let count = 0; count < decisionPageDecisions; count += 1) await ask(api, 'TL-1');
		const page = await api.listDecisions(null, 'open', null);
		expect([page.decisions.length, page.next]).toEqual([decisionPageDecisions, null]);
	});

	it('refuses a scope that is not a ticket, and fails a cursor that is not a decision ID', async () => {
		const { api } = emptyApi();
		await expectRefused(api.listDecisions('TL-0', 'open', null), 'invalid_id');
		await expectRefused(api.listDecisions('TL-9', 'open', null), 'not_found');
		await expect(api.listDecisions(null, 'open', 'TL-1')).rejects.toBeInstanceOf(MalformedRequest);
		// @ts-expect-error The tab is not one a pane has.
		await expect(api.listDecisions(null, 'later', null)).rejects.toBeInstanceOf(MalformedRequest);
	});
});

describe('decide and reopen', () => {
	it('decides an open decision as the operator, by an option or a trimmed "Other" answer', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		await ask(api, 'TL-1');
		await ask(api, 'TL-1');
		expect((await api.decide('D-1', { option: 1 })).state).toEqual({
			open: false,
			answer: { option: 1 },
			decidedBy: { operator: true },
			decidedAt: at,
			note: ''
		});
		expect((await api.decide('D-2', { other: ' Both ' })).state).toMatchObject({
			answer: { other: 'Both' }
		});
	});

	it("changes nothing for the same answer again, even on an agent's decision", async () => {
		const { api } = emptyApi(movingClock());
		await api.createTicket('Top', null, null);
		const recorded = await api.recordDecision(
			'TL-1',
			'Where?',
			options,
			'agent-b',
			{ other: 'Both' },
			'Why.'
		);
		expect(await api.decide(recorded.id, { other: ' Both ' })).toEqual(recorded);
		await expectRefused(api.decide(recorded.id, { option: 0 }), 'already_decided');
		await ask(api, 'TL-1');
		const decided = await api.decide('D-2', { option: 1 });
		expect(await api.decide('D-2', { option: 1 })).toEqual(decided);
	});

	it('refuses in the error order: the ID, the decision, the answer text, the option, then the state', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		await ask(api, 'TL-1');
		await api.decide('D-1', { option: 0 });
		await expectRefused(api.decide('D-0', { option: 0 }), 'invalid_id');
		await expectRefused(api.decide('D-9', { option: 0 }), 'not_found');
		await expectRefused(api.decide('D-1', { other: ' ' }), 'blank');
		await expectRefused(api.decide('D-1', { other: 'o'.repeat(answerCharsMax + 1) }), 'too_long');
		await expectRefused(api.decide('D-1', { option: 2 }), 'bad_answer');
		await expectRefused(api.decide('D-1', { option: 1 }), 'already_decided');
	});

	it('reopens a decided decision, whoever decided it, and leaves an open one as it is', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		const asked = await api.askDecision('TL-1', 'Where?', options, 'agent-a');
		expect(await api.reopen(asked.id)).toEqual(asked);
		await api.decide(asked.id, { option: 0 });
		expect(await api.reopen(asked.id)).toEqual(asked);
		const recorded = await api.recordDecision(
			'TL-1',
			'How?',
			options,
			'agent-b',
			{ option: 1 },
			''
		);
		expect((await api.reopen(recorded.id)).state).toEqual({ open: true });
		expect(await ids(api, null, 'open')).toEqual([asked.id, recorded.id]);
		await expectRefused(api.reopen('D-0'), 'invalid_id');
		await expectRefused(api.reopen('D-9'), 'not_found');
	});
});

describe('malformed decision requests', () => {
	it.each([
		['an empty answer', {}],
		['an option that is not a number', { option: '1' }],
		['an answer of both kinds', { option: 1, other: 'Both' }],
		['an "Other" answer that is not text', { other: 3 }]
	])('fails %s to decide or record as malformed', async (_why, answer) => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		await ask(api, 'TL-1');
		// @ts-expect-error The answer is not one a typed page could send.
		await expect(api.decide('D-1', answer)).rejects.toBeInstanceOf(MalformedRequest);
		await expect(
			// @ts-expect-error The answer is not one a typed page could send.
			api.recordDecision('TL-1', 'Where?', options, 'agent-a', answer, '')
		).rejects.toBeInstanceOf(MalformedRequest);
	});

	it('fails a note that is not text as malformed', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		await expect(
			// @ts-expect-error The note is not text.
			api.recordDecision('TL-1', 'Where?', options, 'agent-a', { option: 0 }, 7)
		).rejects.toBeInstanceOf(MalformedRequest);
	});
});

describe("a level's decision counts", () => {
	it("counts the level's open and decided decisions, and each card's open ones below it", async () => {
		const { api } = emptyApi();
		await nested(api);
		await ask(api, 'TL-3');
		await ask(api, 'TL-2');
		await api.decide(await ask(api, 'TL-4'), { option: 0 });
		const top = await api.getLevel(null);
		expect(top.decisions).toEqual({ open: 2, decided: 1 });
		const cards = top.columns.backlog.cards.map((card) => [card.id, card.openDecisions]);
		expect(cards).toEqual([
			['TL-1', 2],
			['TL-4', 0]
		]);
		expect((await api.getLevel('TL-2')).decisions).toEqual({ open: 2, decided: 0 });
		expect((await api.getLevel('TL-3')).decisions).toEqual({ open: 1, decided: 0 });
	});

	it("counts a card's own open decisions, on every level, and on a column page", async () => {
		const { api } = emptyApi();
		await nested(api);
		await ask(api, 'TL-1');
		await ask(api, 'TL-2');
		await ask(api, 'TL-3');
		const openOn = async (parent: string | null, id: string) => {
			const level = await api.getLevel(parent);
			const cards = Object.values(level.columns).flatMap((column) => column.cards);
			return cards.find((card) => card.id === id)?.openDecisions;
		};
		expect(await openOn(null, 'TL-1')).toBe(3);
		expect(await openOn('TL-1', 'TL-2')).toBe(2);
		expect(await openOn('TL-2', 'TL-3')).toBe(1);
		const page = await api.listColumn(null, 'backlog', '0');
		expect(page.cards.find((card) => card.id === 'TL-1')?.openDecisions).toBe(3);
	});
});

describe('removing a ticket with decisions', () => {
	it('takes its decisions with it', async () => {
		const { api } = emptyApi();
		await nested(api);
		await ask(api, 'TL-3');
		await ask(api, 'TL-1');
		await api.removeTicket('TL-3');
		expect(await ids(api, null, 'open')).toEqual(['D-2']);
		await expectRefused(api.decide('D-1', { option: 0 }), 'not_found');
	});
});

describe('a decision on the board', () => {
	it('asks an open decision on the board, with no ticket', async () => {
		const { api } = emptyApi();
		const decision = await api.askDecision(null, ' Where? ', options, 'agent-a');
		expect(decision).toEqual({
			id: 'D-1',
			ticketId: null,
			ticketName: null,
			question: 'Where?',
			options,
			askedBy: 'agent-a',
			askedAt: at,
			state: { open: true }
		});
		expect(isDecision(decision)).toBe(true);
	});

	it("is listed and counted at the top level only, on no ticket and in no card's count", async () => {
		const { api } = emptyApi();
		await nested(api);
		await ask(api, 'TL-3');
		const onBoard = (await api.askDecision(null, 'Where?', options, 'agent-a')).id;
		expect(await ids(api, null, 'open')).toEqual(['D-1', onBoard]);
		for (const scope of ['TL-1', 'TL-2', 'TL-3', 'TL-4']) {
			expect(await ids(api, scope, 'open')).not.toContain(onBoard);
		}
		const top = await api.getLevel(null);
		expect(top.decisions).toEqual({ open: 2, decided: 0 });
		const cards = top.columns.backlog.cards.map((card) => [card.id, card.openDecisions]);
		expect(cards).toEqual([
			['TL-1', 1],
			['TL-4', 0]
		]);
		expect((await api.getLevel('TL-1')).decisions).toEqual({ open: 1, decided: 0 });
	});

	it('records a decided decision on the board, listed as decided at the top level', async () => {
		const { api } = emptyApi();
		await api.createTicket('Top', null, null);
		const decision = await api.recordDecision(
			null,
			'Where?',
			options,
			'agent-a',
			{ option: 1 },
			'Cheaper.'
		);
		expect(decision.ticketId).toBeNull();
		expect(decision.ticketName).toBeNull();
		expect(decision.state).toEqual({
			open: false,
			answer: { option: 1 },
			decidedBy: { agent: 'agent-a' },
			decidedAt: at,
			note: 'Cheaper.'
		});
		expect(await ids(api, null, 'decided')).toEqual([decision.id]);
		expect(await ids(api, 'TL-1', 'decided')).toEqual([]);
		expect((await api.getLevel(null)).decisions).toEqual({ open: 0, decided: 1 });
	});

	it('is decided and reopened, moving between the top level tabs', async () => {
		const { api } = emptyApi();
		const id = (await api.askDecision(null, 'Where?', options, 'agent-a')).id;
		const decided = await api.decide(id, { option: 0 });
		expect(decided.ticketId).toBeNull();
		expect((await api.getLevel(null)).decisions).toEqual({ open: 0, decided: 1 });
		expect(await ids(api, null, 'decided')).toEqual([id]);
		expect((await api.reopen(id)).state).toEqual({ open: true });
		expect((await api.getLevel(null)).decisions).toEqual({ open: 1, decided: 0 });
	});

	it('refuses texts and options as an ask on a ticket does, with no ticket to refuse', async () => {
		const { api } = emptyApi();
		await expectRefused(api.askDecision(null, ' ', options, 'agent-a'), 'blank');
		await expectRefused(api.askDecision(null, 'Where?', [recommended], 'agent-a'), 'bad_options');
		await expectRefused(
			api.recordDecision(null, 'Where?', options, 'agent-a', { option: 2 }, ''),
			'bad_answer'
		);
	});

	it('fails a ticket that is neither an ID nor null as malformed', async () => {
		const { api } = emptyApi();
		await expect(
			// @ts-expect-error The ticket is neither an ID nor null.
			api.askDecision(7, 'Where?', options, 'agent-a')
		).rejects.toBeInstanceOf(MalformedRequest);
		await expect(
			// @ts-expect-error The ticket is neither an ID nor null.
			api.recordDecision(undefined, 'Where?', options, 'agent-a', { option: 0 }, '')
		).rejects.toBeInstanceOf(MalformedRequest);
	});

	it('keeps a decision on the board after a reload, and when a ticket is removed', async () => {
		const { api, storage } = emptyApi();
		await api.createTicket('Top', null, null);
		const id = (await api.askDecision(null, 'Where?', options, 'agent-a')).id;
		await api.removeTicket('TL-1');
		const again = createFakeApi(storage, today, clock);
		expect(await ids(again, null, 'open')).toEqual([id]);
		expect((await again.listDecisions(null, 'open', null)).decisions[0]?.ticketName).toBeNull();
	});

	it('loads a saved decision on the board', async () => {
		const api = savedDecisionsApi([{ ...savedDecision('D-1'), ticketId: null }], 2);
		expect(await ids(api, null, 'open')).toEqual(['D-1']);
		expect(await ids(api, 'TL-1', 'open')).toEqual([]);
	});
});
