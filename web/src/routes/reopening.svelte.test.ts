// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import type { DecisionOption } from '../lib/types';
import { ApiError } from '../lib/types';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	location.hash = '';
});

const options: DecisionOption[] = [
	{ label: 'Keep it', cost: 'No setup', recommended: true },
	{ label: 'Move it', cost: 'An hour to set up', recommended: false }
];

// Gives the fake `Api` with one decision an agent made itself, one the
// operator decided and one still open, and the IDs the page reopens.
async function withDecisions() {
	const working = createFakeApi(localStorage, testToday, () => new Date());
	await working.recordDecision(
		'TL-2',
		'Which store?',
		options,
		'agent-a',
		{ option: 0 },
		'The disk is fast enough.'
	);
	const operators = await working.askDecision('TL-2', 'Which port?', options, 'agent-a');
	await working.decide(operators.id, { other: 'Both, one after the other' });
	await working.askDecision('TL-2', 'Which name?', options, 'agent-a');
	const reopened: string[] = [];
	const api: Api = {
		...working,
		reopen: (id) => {
			reopened.push(id);
			return working.reopen(id);
		}
	};
	return { api, reopened };
}

// Renders the page under `api`, opens the decisions pane on `tab` and gives
// the pane.
async function openPane(api: Api, tab: 'Open' | 'Decided') {
	render(PageWithApi, { api });
	const header = within(await screen.findByRole('banner'));
	await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
	const pane = within(await screen.findByRole('complementary', { name: 'Decisions' }));
	await fireEvent.click(await pane.findByRole('tab', { name: new RegExp(`^${tab}`) }));
	return pane;
}

describe('reopening in the pane', () => {
	it("offers Reopen on an agent's decision and on the operator's own", async () => {
		const { api } = await withDecisions();
		const pane = await openPane(api, 'Decided');
		for (const question of ['Which store?', 'Which port?']) {
			const decision = within(await pane.findByRole('article', { name: question }));
			expect(decision.getByRole('button', { name: 'Reopen' })).toBeTruthy();
		}
	});

	it('offers no Reopen on an open decision', async () => {
		const { api } = await withDecisions();
		const pane = await openPane(api, 'Open');
		const decision = within(await pane.findByRole('article', { name: 'Which name?' }));
		expect(decision.queryByRole('button', { name: 'Reopen' })).toBeNull();
	});

	it('reopens a decision, which then leaves Decided and shows under Open', async () => {
		const { api, reopened } = await withDecisions();
		const pane = await openPane(api, 'Decided');
		const decision = within(await pane.findByRole('article', { name: 'Which port?' }));
		await fireEvent.click(decision.getByRole('button', { name: 'Reopen' }));
		expect(reopened).toEqual(['D-2']);
		expect(await pane.findByRole('tab', { name: 'Decided 1' })).toBeTruthy();
		expect(pane.queryByRole('article', { name: 'Which port?' })).toBeNull();
		await fireEvent.click(pane.getByRole('tab', { name: 'Open 2' }));
		expect(await pane.findByRole('article', { name: 'Which port?' })).toBeTruthy();
	});

	it('says the decision was not reopened when the reopen fails', async () => {
		const { api: working } = await withDecisions();
		const api: Api = {
			...working,
			reopen: async () => {
				throw new Error('offline');
			}
		};
		const pane = await openPane(api, 'Decided');
		const decision = within(await pane.findByRole('article', { name: 'Which store?' }));
		await fireEvent.click(decision.getByRole('button', { name: 'Reopen' }));
		expect((await decision.findByRole('alert')).textContent).toContain(
			'The decision was not reopened.'
		);
	});

	it('says why in the pane when the reopen is refused', async () => {
		const { api: working } = await withDecisions();
		const api: Api = {
			...working,
			reopen: async () => {
				throw new ApiError('not_found');
			}
		};
		const pane = await openPane(api, 'Decided');
		const decision = within(await pane.findByRole('article', { name: 'Which store?' }));
		await fireEvent.click(decision.getByRole('button', { name: 'Reopen' }));
		expect((await decision.findByRole('alert')).textContent).toContain(
			'That ticket, comment or decision is no longer on the board.'
		);
	});
});
