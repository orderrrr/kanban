// @vitest-environment jsdom
import { fireEvent, render, screen, within } from '@testing-library/svelte';
import { afterEach, describe, expect, it, vi } from 'vitest';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import { stubObservers } from '../lib/stub-observer';
import type { DecisionOption } from '../lib/types';
import { decisionPageDecisions } from '../lib/types';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

afterEach(() => {
	localStorage.clear();
	location.hash = '';
	vi.unstubAllGlobals();
});

const options: DecisionOption[] = [
	{ label: 'Keep it', cost: 'No setup', recommended: true },
	{ label: 'Move it', cost: 'An hour to set up', recommended: false }
];

function fakeApi(): Api {
	return createFakeApi(localStorage, testToday, () => new Date('2026-11-25T09:12:00Z'));
}

// Renders the page under `api` and opens the decisions pane at the top level.
async function openPane(api: Api) {
	render(PageWithApi, { api });
	const header = within(await screen.findByRole('banner'));
	await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
	return within(await screen.findByRole('complementary', { name: 'Decisions' }));
}

describe('the decisions pane', () => {
	it('shows an open decision: its ticket, who asked, the question and the options', async () => {
		const api = fakeApi();
		await api.askDecision('TL-2', 'Where should it go?', options, 'agent-a');
		const pane = await openPane(api);
		expect(pane.getByRole('heading', { level: 2, name: 'Decisions' })).toBeTruthy();
		const decision = within(await pane.findByRole('article', { name: 'Where should it go?' }));
		expect(decision.getByRole('link', { name: 'Write the design note' }).getAttribute('href')).toBe(
			'#TL-2'
		);
		expect(decision.getByText(/asked by agent-a/)).toBeTruthy();
		const listed = within(decision.getByRole('list', { name: 'Options' })).getAllByRole('listitem');
		expect(listed.map((item) => item.textContent?.replace(/\s+/g, ' ').trim())).toEqual([
			'Keep it Recommended No setup',
			'Move it An hour to set up'
		]);
	});

	it('says a decision on the board is on the board, with no link', async () => {
		const api = fakeApi();
		await api.askDecision(null, 'Which board?', options, 'agent-a');
		const pane = await openPane(api);
		const article = await pane.findByRole('article', { name: 'Which board?' });
		const decision = within(article);
		expect(decision.getByText(/^on the board · asked by agent-a ·/)).toBeTruthy();
		expect(decision.queryByRole('link')).toBeNull();
	});

	it('says a decided decision on the board is on the board, with no link', async () => {
		const api = fakeApi();
		await api.recordDecision(null, 'Which board?', options, 'agent-b', { option: 0 }, '');
		const pane = await openPane(api);
		await fireEvent.click(pane.getByRole('tab', { name: /^Decided/ }));
		const decision = within(await pane.findByRole('article', { name: 'Which board?' }));
		// A decided decision's line names only where it is: who asked, and when,
		// shows on open decisions alone.
		expect(decision.getByText('on the board')).toBeTruthy();
		expect(decision.queryByRole('link')).toBeNull();
	});

	it('shows the tabs with their counts, and a decided decision on the Decided tab', async () => {
		const api = fakeApi();
		await api.askDecision('TL-2', 'Still open?', options, 'agent-a');
		await api.recordDecision(
			'TL-2',
			'Where should it go?',
			options,
			'agent-b',
			{ option: 1 },
			'Cheaper.'
		);
		const pane = await openPane(api);
		await pane.findByRole('article', { name: 'Still open?' });
		const openTab = pane.getByRole('tab', { name: 'Open 1' });
		expect(openTab.getAttribute('aria-selected')).toBe('true');
		await fireEvent.click(pane.getByRole('tab', { name: 'Decided 1' }));
		const decided = within(await pane.findByRole('article', { name: 'Where should it go?' }));
		expect(decided.getByText('Move it')).toBeTruthy();
		expect(decided.getByText(/Decided by agent \(agent-b\)/)).toBeTruthy();
		expect(decided.getByText('Cheaper.')).toBeTruthy();
		expect(pane.queryByRole('article', { name: 'Still open?' })).toBeNull();
	});

	it('shows an Other answer, and says so when nothing is waiting', async () => {
		const api = fakeApi();
		await api.recordDecision('TL-2', 'How?', options, 'agent-b', { other: 'Both' }, '');
		const pane = await openPane(api);
		expect(await pane.findByText('Nothing is waiting on you.')).toBeTruthy();
		await fireEvent.click(pane.getByRole('tab', { name: /^Decided/ }));
		expect(await pane.findByText('Other: Both')).toBeTruthy();
	});

	it("shows only the open level's decisions on a ticket's level", async () => {
		const api = fakeApi();
		await api.askDecision('TL-2', 'Under login?', options, 'agent-a');
		await api.askDecision('TL-8', 'Under search?', options, 'agent-a');
		location.hash = '#TL-1';
		render(PageWithApi, { api });
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		await fireEvent.click(screen.getByRole('button', { name: /^Decisions/ }));
		const pane = within(await screen.findByRole('complementary', { name: 'Decisions' }));
		expect(await pane.findByRole('article', { name: 'Under login?' })).toBeTruthy();
		expect(pane.queryByRole('article', { name: 'Under search?' })).toBeNull();
	});

	it('loads the next page when the last loaded decision shows', async () => {
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		const api = fakeApi();
		const total = decisionPageDecisions + 3;
		for (let count = 0; count < total; count += 1) {
			await api.askDecision('TL-2', `Question ${count + 1}?`, options, 'agent-a');
		}
		const pane = await openPane(api);
		await pane.findByRole('article', { name: `Question ${decisionPageDecisions}?` });
		expect(pane.getAllByRole('article')).toHaveLength(decisionPageDecisions);
		const last = observers.watching()!;
		last.observer.show(last.element);
		await vi.waitFor(() => expect(pane.getAllByRole('article')).toHaveLength(total));
	});

	it('keeps its pages, read once, when the address names the same level again', async () => {
		const working = fakeApi();
		await working.askDecision('TL-2', 'Where should it go?', options, 'agent-a');
		let reads = 0;
		const api: Api = {
			...working,
			listDecisions: (scope, tab, after) => {
				reads += 1;
				return working.listDecisions(scope, tab, after);
			}
		};
		const pane = await openPane(api);
		await pane.findByRole('article', { name: 'Where should it go?' });
		window.dispatchEvent(new HashChangeEvent('hashchange'));
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(pane.getByRole('article', { name: 'Where should it go?' })).toBeTruthy();
		expect(reads).toBe(1);
	});

	it(`asks for no further page when the tab holds exactly ${decisionPageDecisions}`, async () => {
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		const working = fakeApi();
		for (let count = 0; count < decisionPageDecisions; count += 1) {
			await working.askDecision('TL-2', `Question ${count + 1}?`, options, 'agent-a');
		}
		let reads = 0;
		const api: Api = {
			...working,
			listDecisions: (scope, tab, after) => {
				reads += 1;
				return working.listDecisions(scope, tab, after);
			}
		};
		const pane = await openPane(api);
		await pane.findByRole('article', { name: `Question ${decisionPageDecisions}?` });
		expect(observers.watching()).toBeNull();
		expect(reads).toBe(1);
	});

	it('says why its decisions could not be read', async () => {
		const working = fakeApi();
		const api: Api = {
			...working,
			listDecisions: async () => {
				throw new Error('offline');
			}
		};
		await openPane(api);
		expect((await screen.findByRole('alert')).textContent).toContain(
			'The decisions could not be read.'
		);
	});

	it('takes away its failure message when it closes', async () => {
		const working = fakeApi();
		const api: Api = {
			...working,
			listDecisions: async () => {
				throw new Error('offline');
			}
		};
		const pane = await openPane(api);
		await screen.findByRole('alert');
		await fireEvent.click(pane.getByRole('button', { name: 'Close decisions' }));
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('closes on a press outside, which does nothing else, as every sidebar does', async () => {
		const pane = await openPane(fakeApi());
		await pane.findByText('Nothing is waiting on you.');
		const card = within(screen.getByRole('article', { name: /^TL-1 / }));
		const name = card.getByRole('button', { name: 'Login page' });
		const pressed = await fireEvent.pointerDown(name, { button: 0, isPrimary: true });
		await fireEvent.click(name, { detail: 1 });
		expect(pressed).toBe(false);
		expect(screen.queryByRole('complementary', { name: 'Decisions' })).toBeNull();
		expect(location.hash).toBe('');
		const button = within(screen.getByRole('banner')).getByRole('button', { name: /^Decisions/ });
		await vi.waitFor(() => expect(document.activeElement).toBe(button));
	});

	it('drops an answer that lands after the pane closed or moved to another level', async () => {
		const working = fakeApi();
		await working.askDecision('TL-2', 'Under login?', options, 'agent-a');
		const held: (() => void)[] = [];
		const api: Api = {
			...working,
			listDecisions: (scope, tab, after) =>
				new Promise((resolve) => {
					held.push(() => resolve(working.listDecisions(scope, tab, after)));
				})
		};
		await openPane(api);
		await vi.waitFor(() => expect(held).toHaveLength(1));
		location.hash = '#TL-8';
		await screen.findByRole('heading', { level: 1, name: 'Search index' });
		await vi.waitFor(() => expect(held).toHaveLength(2));
		// The top level's answer lands last, for a pane now on TL-8.
		held[1]?.();
		const pane = within(await screen.findByRole('complementary', { name: 'Decisions' }));
		expect(await pane.findByText('Nothing is waiting on you.')).toBeTruthy();
		held[0]?.();
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(pane.queryByRole('article', { name: 'Under login?' })).toBeNull();
		await fireEvent.click(pane.getByRole('button', { name: 'Close decisions' }));
		expect(screen.queryByRole('alert')).toBeNull();
	});

	it('asks for a page under way only once, though its tab is shown again', async () => {
		const working = fakeApi();
		const asked: string[] = [];
		const held: (() => void)[] = [];
		const api: Api = {
			...working,
			listDecisions: (scope, tab, after) => {
				asked.push(tab);
				return new Promise((resolve) => {
					held.push(() => resolve(working.listDecisions(scope, tab, after)));
				});
			}
		};
		const pane = await openPane(api);
		await fireEvent.click(pane.getByRole('tab', { name: /^Decided/ }));
		await fireEvent.click(pane.getByRole('tab', { name: /^Open/ }));
		expect(asked).toEqual(['open', 'decided']);
		for (const release of held) release();
		expect(await pane.findByText('Nothing is waiting on you.')).toBeTruthy();
	});

	it('keeps the tab it shows when it follows the operator to another level', async () => {
		const api = fakeApi();
		await api.recordDecision('TL-2', 'Where should it go?', options, 'agent-b', { option: 0 }, '');
		const pane = await openPane(api);
		await fireEvent.click(pane.getByRole('tab', { name: /^Decided/ }));
		await pane.findByRole('article', { name: 'Where should it go?' });
		location.hash = '#TL-1';
		await screen.findByRole('heading', { level: 1, name: 'Login page' });
		const moved = within(await screen.findByRole('complementary', { name: 'Decisions' }));
		expect(moved.getByRole('tab', { name: /^Decided/ }).getAttribute('aria-selected')).toBe('true');
		expect(await moved.findByRole('article', { name: 'Where should it go?' })).toBeTruthy();
	});

	it('moves to its last tab with End and back to the first with Home', async () => {
		const pane = await openPane(fakeApi());
		await fireEvent.keyDown(pane.getByRole('tab', { name: /^Open/ }), { key: 'End' });
		const decidedTab = pane.getByRole('tab', { name: /^Decided/ });
		expect(decidedTab.getAttribute('aria-selected')).toBe('true');
		await fireEvent.keyDown(decidedTab, { key: 'Home' });
		expect(pane.getByRole('tab', { name: /^Open/ }).getAttribute('aria-selected')).toBe('true');
	});

	it('moves between its tabs with the arrow keys', async () => {
		const pane = await openPane(fakeApi());
		const openTab = pane.getByRole('tab', { name: /^Open/ });
		expect(openTab.getAttribute('tabindex')).toBe('0');
		await fireEvent.keyDown(openTab, { key: 'ArrowRight' });
		const decidedTab = pane.getByRole('tab', { name: /^Decided/ });
		expect(decidedTab.getAttribute('aria-selected')).toBe('true');
		await vi.waitFor(() => expect(document.activeElement).toBe(decidedTab));
	});
});
