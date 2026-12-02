import { describe, expect, it } from 'vitest';
import {
	answerCharsMax,
	answerRefusal,
	apiErrorCodes,
	decisionNumber,
	decisionPageDecisions,
	decisionsMax,
	noteCharsMax,
	optionsMax,
	optionsMin,
	isDecision,
	isDecisionId,
	isDecisionPage,
	optionCostCharsMax,
	optionLabelCharsMax,
	questionCharsMax,
	textCharsMax
} from './types';

// These are whole values of each shape, as the server answers. Each test
// changes one field to something the check must refuse.
const recommended = {
	label: 'Keep it on the laptop',
	cost: 'No setup; 2 GB of disk',
	recommended: true
};
const other = { label: 'Put it on the server', cost: 'An hour to set up', recommended: false };
const options = [recommended, other];
const open = {
	id: 'D-3',
	ticketId: 'TL-80',
	ticketName: 'File cache',
	question: 'Where should the full-size test board go?',
	options,
	askedBy: 'agent-a',
	askedAt: '2026-11-25T09:12:00.000Z',
	state: { open: true }
};
const decidedState = {
	open: false,
	answer: { option: 1 },
	decidedBy: { operator: true },
	decidedAt: '2026-11-25T09:30:00.000Z',
	note: ''
};
const decided = { ...open, state: decidedState };
const onBoard = { ...open, ticketId: null, ticketName: null };

// Returns a copy of `value` with `key` set to `to`; `undefined` takes the key
// out.
function changed(value: object, key: string, to: unknown): object {
	const copy: Record<string, unknown> = { ...value };
	if (to === undefined) delete copy[key];
	else copy[key] = to;
	return copy;
}

// Returns `open` with its options changed by `change`.
function withOptions(change: (copy: Record<string, unknown>[]) => unknown[]): object {
	return { ...open, options: change(options.map((option) => ({ ...option }))) };
}

// Returns `decided` with one field of its state changed.
function withState(key: string, to: unknown): object {
	return { ...decided, state: changed(decidedState, key, to) };
}

describe('the decision limits', () => {
	it('are the limits the API gives', () => {
		expect({
			questionCharsMax,
			optionLabelCharsMax,
			optionCostCharsMax,
			answerCharsMax,
			noteCharsMax,
			textCharsMax,
			optionsMin,
			optionsMax,
			decisionsMax,
			decisionPageDecisions
		}).toEqual({
			questionCharsMax: 500,
			optionLabelCharsMax: 100,
			optionCostCharsMax: 200,
			answerCharsMax: 2000,
			noteCharsMax: 2000,
			textCharsMax: 32,
			optionsMin: 2,
			optionsMax: 6,
			decisionsMax: 1_000_000,
			decisionPageDecisions: 20
		});
	});
});

describe('the decision codes', () => {
	it('come in the error order, as the server gives them', () => {
		expect(apiErrorCodes).toEqual([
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
		]);
	});
});

describe('isDecisionId', () => {
	it.each([
		['D-1', true],
		['D-99999999', true],
		['D-0', false],
		['D-01', false],
		['D-100000000', false],
		['TL-1', false],
		['d-1', false]
	])('takes %s: %s', (id, ok) => {
		expect(isDecisionId(id)).toBe(ok);
	});

	it('gives the number in an ID', () => {
		expect(decisionNumber('D-42')).toBe(42);
	});
});

describe('isDecision', () => {
	it('takes an open decision, and decided ones of each kind', () => {
		expect(isDecision(open)).toBe(true);
		expect(isDecision(decided)).toBe(true);
		const byAgent = {
			...decidedState,
			answer: { other: 'Both, one after the other' },
			decidedBy: { agent: 'agent-b' },
			note: 'Asked the operator first.'
		};
		expect(isDecision({ ...open, state: byAgent })).toBe(true);
	});

	it('takes a decision on the board, with no ticket ID and no ticket name', () => {
		expect(isDecision(onBoard)).toBe(true);
		expect(isDecision({ ...onBoard, state: decidedState })).toBe(true);
	});

	it('takes every text at its limit', () => {
		const atLimit = {
			...open,
			ticketName: 't'.repeat(textCharsMax),
			question: 'q'.repeat(questionCharsMax),
			askedBy: 'a'.repeat(textCharsMax),
			options: [
				{
					label: 'l'.repeat(optionLabelCharsMax),
					cost: 'c'.repeat(optionCostCharsMax),
					recommended: true
				},
				...options.slice(1)
			],
			state: {
				...decidedState,
				answer: { other: 'o'.repeat(answerCharsMax) },
				decidedBy: { agent: 'a'.repeat(textCharsMax) },
				note: 'n'.repeat(noteCharsMax)
			}
		};
		expect(isDecision(atLimit)).toBe(true);
	});

	it('takes two labels that differ only in letter case, as labels compare byte for byte', () => {
		const labels = withOptions((copy) => [
			{ ...copy[0], label: 'Keep it' },
			{ ...copy[1], label: 'keep it' }
		]);
		expect(isDecision(labels)).toBe(true);
	});

	it('takes 2 and 6 options', () => {
		expect(isDecision(open)).toBe(true);
		const six = withOptions((copy) => [
			...copy,
			...[3, 4, 5, 6].map((number) => ({
				label: `Way ${number}`,
				cost: 'Some',
				recommended: false
			}))
		]);
		expect(isDecision(six)).toBe(true);
	});

	it.each([
		...['id', 'ticketId', 'ticketName', 'question', 'options', 'askedBy', 'askedAt'].map(
			(key): [string, object] => [`no ${key}`, changed(open, key, undefined)]
		),
		...['label', 'cost', 'recommended'].map((key): [string, object] => [
			`an option with no ${key}`,
			withOptions(() => [changed(recommended, key, undefined), other])
		]),
		...['open', 'answer', 'decidedBy', 'decidedAt'].map((key): [string, object] => [
			`a decided state with no ${key}`,
			withState(key, undefined)
		]),
		['an untrimmed label', withOptions((copy) => [{ ...copy[0], label: ' Keep ' }, copy[1]])],
		['an untrimmed cost', withOptions((copy) => [{ ...copy[0], cost: 'Some ' }, copy[1]])],
		['an untrimmed asker', changed(open, 'askedBy', 'agent-a ')],
		['an untrimmed agent', withState('decidedBy', { agent: ' agent-b' })],
		['an untrimmed "Other" answer', withState('answer', { other: 'Both ' })],
		['a malformed ID', changed(open, 'id', 'D-0')],
		['a ticket ID that is not one', changed(open, 'ticketId', 'D-80')],
		['a blank ticket name', changed(open, 'ticketName', ' ')],
		['a ticket ID with no ticket name', changed(open, 'ticketName', null)],
		['a ticket name with no ticket ID', changed(onBoard, 'ticketName', 'File cache')],
		['no ticket name on the board', changed(onBoard, 'ticketName', undefined)],
		['a ticket name past its limit', changed(open, 'ticketName', 't'.repeat(textCharsMax + 1))],
		['no question', changed(open, 'question', undefined)],
		['a blank question', changed(open, 'question', '')],
		['an untrimmed question', changed(open, 'question', ' Where? ')],
		['a question past its limit', changed(open, 'question', 'q'.repeat(questionCharsMax + 1))],
		['one option', withOptions((copy) => copy.slice(0, 1))],
		[
			'seven options',
			withOptions((copy) => [
				...copy,
				...[3, 4, 5, 6, 7].map((number) => ({
					label: `Way ${number}`,
					cost: 'Some',
					recommended: false
				}))
			])
		],
		[
			'no recommended option',
			withOptions((copy) => copy.map((option) => ({ ...option, recommended: false })))
		],
		[
			'two recommended options',
			withOptions((copy) => copy.map((option) => ({ ...option, recommended: true })))
		],
		[
			'two options with one label',
			withOptions((copy) => copy.map((option) => ({ ...option, label: 'Same' })))
		],
		['a blank label', withOptions((copy) => [{ ...copy[0], label: '' }, copy[1]])],
		[
			'a label past its limit',
			withOptions((copy) => [{ ...copy[0], label: 'l'.repeat(optionLabelCharsMax + 1) }, copy[1]])
		],
		['a blank cost', withOptions((copy) => [{ ...copy[0], cost: '' }, copy[1]])],
		[
			'a cost past its limit',
			withOptions((copy) => [{ ...copy[0], cost: 'c'.repeat(optionCostCharsMax + 1) }, copy[1]])
		],
		[
			'a "recommended" that is not true or false',
			withOptions((copy) => [{ ...copy[0], recommended: 'yes' }, copy[1]])
		],
		['options that are not a list', changed(open, 'options', {})],
		['a blank asker', changed(open, 'askedBy', '')],
		['an asker past the name limit', changed(open, 'askedBy', 'a'.repeat(textCharsMax + 1))],
		['an ask time that is not one', changed(open, 'askedAt', '25/11/2026')],
		['no state', changed(open, 'state', undefined)],
		['an open state with an answer', changed(open, 'state', { open: true, answer: { option: 0 } })],
		['an answer past the last option', withState('answer', { option: 2 })],
		['a negative option', withState('answer', { option: -1 })],
		['an option that is not whole', withState('answer', { option: 0.5 })],
		['a blank "Other" answer', withState('answer', { other: ' ' })],
		[
			'an "Other" answer past its limit',
			withState('answer', { other: 'o'.repeat(answerCharsMax + 1) })
		],
		['an answer of both kinds', withState('answer', { option: 0, other: 'Both' })],
		['no answer', withState('answer', undefined)],
		['a decider that is neither', withState('decidedBy', { operator: false })],
		['a decider of both kinds', withState('decidedBy', { operator: true, agent: 'agent-b' })],
		['a state whose open is not true or false', withState('open', 'no')],
		['a blank agent', withState('decidedBy', { agent: '' })],
		[
			'an agent past the name limit',
			withState('decidedBy', { agent: 'a'.repeat(textCharsMax + 1) })
		],
		['a decide time that is not one', withState('decidedAt', 'later')],
		['no note', withState('note', undefined)],
		['a note past its limit', withState('note', 'n'.repeat(noteCharsMax + 1))],
		['an untrimmed note', withState('note', ' Why ')],
		['a note that is not text', withState('note', 7)]
	])('refuses a decision with %s', (_why, value) => {
		expect(isDecision(value)).toBe(false);
	});
});

describe('isDecisionPage', () => {
	const second = { ...open, id: 'D-5', askedAt: '2026-11-25T09:20:00.000Z' };
	const page = { decisions: [open, second], next: 'D-5', counts: { open: 2, decided: 0 } };

	it('takes a page, and the last page', () => {
		expect(isDecisionPage(page)).toBe(true);
		expect(isDecisionPage({ ...page, next: null })).toBe(true);
	});

	it.each([
		['a decision that is not one', changed(page, 'decisions', [changed(open, 'id', 'D-0')])],
		['a cursor that is not a decision ID', changed(page, 'next', 'TL-3')],
		['a cursor that is not the last decision', changed(page, 'next', 'D-3')],
		['a cursor on an empty page', { ...page, decisions: [], next: 'D-5' }],
		['no decisions', changed(page, 'decisions', undefined)],
		['no cursor', changed(page, 'next', undefined)],
		['no counts', changed(page, 'counts', undefined)],
		['a negative count', changed(page, 'counts', { open: -1, decided: 1 })],
		['a negative decided count', changed(page, 'counts', { open: 1, decided: -1 })],
		['a count missing', changed(page, 'counts', { open: 1 })]
	])('refuses a page with %s', (_why, value) => {
		expect(isDecisionPage(value)).toBe(false);
	});
});

describe('answerRefusal', () => {
	it.each([
		['the first option', { option: 0 }, null],
		['the last option', { option: 1 }, null],
		['one past the last option', { option: 2 }, 'bad_answer'],
		['a negative option', { option: -1 }, 'bad_answer'],
		['an option that is not whole', { option: 0.5 }, 'bad_answer'],
		['an "Other" answer, trimmed', { other: '  Both  ' }, null],
		['a blank "Other" answer', { other: ' \n ' }, 'blank'],
		['an "Other" answer at its limit', { other: 'o'.repeat(answerCharsMax) }, null],
		['an "Other" answer past its limit', { other: 'o'.repeat(answerCharsMax + 1) }, 'too_long']
	] as const)('gives %s: %s', (_why, answer, refusal) => {
		expect(answerRefusal(answer, 2)).toBe(refusal);
	});
});
