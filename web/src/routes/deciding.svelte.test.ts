// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import type { Answer, DecisionOption } from '../lib/types';
import { ApiError, answerCharsMax } from '../lib/types';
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

// Gives the fake `Api` with one open decision on TL-2, and the answers the
// page decides with.
async function withDecision() {
	const working = createFakeApi(localStorage, testToday, () => new Date());
	await working.askDecision('TL-2', 'Where should it go?', options, 'agent-a');
	const sent: Answer[] = [];
	const api: Api = {
		...working,
		decide: (id, answer) => {
			sent.push(answer);
			return working.decide(id, answer);
		}
	};
	return { api, sent };
}

// Renders the page under `api`, opens the decisions pane and gives the open
// decision.
async function openDecision(api: Api) {
	render(PageWithApi, { api });
	const header = within(await screen.findByRole('banner'));
	await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
	const pane = within(await screen.findByRole('complementary', { name: 'Decisions' }));
	const decision = within(await pane.findByRole('article', { name: 'Where should it go?' }));
	return { pane, decision };
}

describe('deciding in the pane', () => {
	it('decides by an option, and the decision then leaves Open', async () => {
		const { api, sent } = await withDecision();
		const { pane, decision } = await openDecision(api);
		await fireEvent.click(decision.getByRole('button', { name: /^Move it/ }));
		expect(sent).toEqual([{ option: 1 }]);
		expect(await pane.findByText('Nothing is waiting on you.')).toBeTruthy();
		expect(pane.getByRole('tab', { name: 'Decided 1' })).toBeTruthy();
	});

	it('keeps the options disabled until the read after a decide lands', async () => {
		const { api: working } = await withDecision();
		let decided = false;
		let release = () => {};
		const held = new Promise<void>((resolve) => (release = resolve));
		const api: Api = {
			...working,
			decide: async (id, answer) => {
				const saved = await working.decide(id, answer);
				decided = true;
				return saved;
			},
			listDecisions: async (scope, tab, after) => {
				if (decided) await held;
				return working.listDecisions(scope, tab, after);
			}
		};
		const { pane, decision } = await openDecision(api);
		await fireEvent.click(decision.getByRole('button', { name: /^Keep it/ }));
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(decision.getByRole('button', { name: /^Move it/ }).hasAttribute('disabled')).toBe(true);
		release();
		expect(await pane.findByText('Nothing is waiting on you.')).toBeTruthy();
		expect(pane.queryByRole('alert')).toBeNull();
	});

	it('sends an Other answer with Cmd and Enter', async () => {
		const { api, sent } = await withDecision();
		const { decision } = await openDecision(api);
		const box = decision.getByLabelText('Other answer');
		await fireEvent.input(box, { target: { value: 'Both, one after the other' } });
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		expect(sent).toEqual([{ other: 'Both, one after the other' }]);
	});

	it('shows "Use this answer" only once the box has text, and sends it', async () => {
		const { api, sent } = await withDecision();
		const { decision } = await openDecision(api);
		expect(decision.queryByRole('button', { name: 'Use this answer' })).toBeNull();
		const box = decision.getByLabelText('Other answer');
		await fireEvent.input(box, { target: { value: '  ' } });
		expect(decision.queryByRole('button', { name: 'Use this answer' })).toBeNull();
		await fireEvent.input(box, { target: { value: 'Both' } });
		await fireEvent.click(decision.getByRole('button', { name: 'Use this answer' }));
		expect(sent).toEqual([{ other: 'Both' }]);
	});

	it('grows the Other box with its text', async () => {
		const { api } = await withDecision();
		const { decision } = await openDecision(api);
		const box = decision.getByLabelText('Other answer');
		// jsdom lays nothing out, so the text reports its height.
		Object.defineProperty(box, 'scrollHeight', { configurable: true, get: () => 96 });
		await fireEvent.input(box, { target: { value: 'One\nTwo\nThree\nFour' } });
		expect(box.style.height).toBe('96px');
	});

	it('holds the Other box to the answer limit', async () => {
		const { api } = await withDecision();
		const { decision } = await openDecision(api);
		const box = decision.getByLabelText('Other answer');
		expect(box.getAttribute('maxlength')).toBe(String(answerCharsMax));
	});

	it('sends nothing on plain Enter, nor on Cmd and Enter with a blank box', async () => {
		const { api, sent } = await withDecision();
		const { decision } = await openDecision(api);
		const box = decision.getByLabelText('Other answer');
		await fireEvent.input(box, { target: { value: 'Both' } });
		await fireEvent.keyDown(box, { key: 'Enter' });
		await fireEvent.input(box, { target: { value: '   ' } });
		await fireEvent.keyDown(box, { key: 'Enter', metaKey: true });
		expect(sent).toEqual([]);
	});

	it('says the decision was not saved when the decide fails', async () => {
		const { api: working } = await withDecision();
		const api: Api = {
			...working,
			decide: async () => {
				throw new Error('offline');
			}
		};
		const { decision } = await openDecision(api);
		await fireEvent.click(decision.getByRole('button', { name: /^Keep it/ }));
		expect((await decision.findByRole('alert')).textContent).toContain(
			'The decision was not saved.'
		);
	});

	it('says why in the pane when the decision was decided elsewhere', async () => {
		const { api: working } = await withDecision();
		const api: Api = {
			...working,
			decide: async () => {
				throw new ApiError('already_decided');
			}
		};
		const { decision } = await openDecision(api);
		await fireEvent.click(decision.getByRole('button', { name: /^Keep it/ }));
		expect((await decision.findByRole('alert')).textContent).toContain(
			'That decision was already decided with another answer.'
		);
	});

	it('drops the refusal once its decision shows under Decided', async () => {
		const { api: working } = await withDecision();
		const api: Api = {
			...working,
			decide: async (id) => {
				await working.decide(id, { option: 1 });
				throw new ApiError('already_decided');
			}
		};
		const { pane, decision } = await openDecision(api);
		await fireEvent.click(decision.getByRole('button', { name: /^Keep it/ }));
		expect(await decision.findByRole('alert')).toBeTruthy();
		await fireEvent.click(pane.getByRole('tab', { name: /^Decided/ }));
		const decided = within(await pane.findByRole('article', { name: 'Where should it go?' }));
		expect(decided.queryByRole('alert')).toBeNull();
	});
});
