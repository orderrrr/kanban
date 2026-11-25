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
	vi.restoreAllMocks();
});

const options: DecisionOption[] = [
	{ label: 'Keep it', cost: 'No setup', recommended: true },
	{ label: 'Move it', cost: 'An hour to set up', recommended: false }
];

// The page under an `Api` whose `watch` the test drives, with an open
// decision on the "Disk space alert" card's own ticket (TL-17) and one on
// "Write the handler" (TL-5), two levels below the "Login page" card (TL-1).
// Changes made straight through `working` stand for changes made elsewhere.
async function renderWatched(wrap: (working: Api) => Partial<Api> = () => ({})) {
	const working = createFakeApi(localStorage, testToday, () => new Date());
	await working.askDecision('TL-17', 'Which threshold?', options, 'agent-a');
	await working.askDecision('TL-5', 'Which handler?', options, 'agent-b');
	let report = (): void => {};
	const api: Api = {
		...working,
		watch(onChange) {
			report = onChange;
			return () => {};
		},
		...wrap(working)
	};
	render(PageWithApi, { api });
	return { working, changed: () => report() };
}

// Gives the card of the ticket `id` on the board.
async function card(id: string) {
	return within(await screen.findByRole('article', { name: new RegExp(`^${id} `) }));
}

async function openPane() {
	return within(await screen.findByRole('complementary', { name: /^Decisions/ }));
}

describe('the card line', () => {
	it('shows on a card with an open decision on its own ticket or two levels below', async () => {
		await renderWatched();
		for (const id of ['TL-17', 'TL-1']) {
			const name = `Waiting on a decision: ${id}`;
			expect((await card(id)).getByRole('button', { name })).toBeTruthy();
		}
	});

	it('does not show on a card with no open decision on it or below it', async () => {
		const { working } = await renderWatched();
		await working.recordDecision('TL-8', 'Which index?', options, 'agent-c', { option: 0 }, '');
		const search = await card('TL-8');
		expect(search.queryByRole('button', { name: /^Waiting on a decision/ })).toBeNull();
	});

	it("opens the pane on the card's ticket, titled with its name and ID", async () => {
		await renderWatched();
		await fireEvent.click(
			(await card('TL-1')).getByRole('button', { name: /^Waiting on a decision/ })
		);
		const pane = await openPane();
		expect(
			pane.getByRole('heading', { level: 2, name: 'Decisions · Login page TL-1' })
		).toBeTruthy();
		expect(await pane.findByRole('article', { name: 'Which handler?' })).toBeTruthy();
		expect(pane.queryByRole('article', { name: 'Which threshold?' })).toBeNull();
		expect(pane.getByRole('tab', { name: 'Open 1' })).toBeTruthy();
	});

	it("gives way to the open level's pane when the header's button is pressed", async () => {
		await renderWatched();
		await fireEvent.click(
			(await card('TL-1')).getByRole('button', { name: /^Waiting on a decision/ })
		);
		await (await openPane()).findByRole('article', { name: 'Which handler?' });
		const header = within(screen.getByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		const pane = await openPane();
		expect(pane.getByRole('heading', { level: 2, name: 'Decisions' })).toBeTruthy();
		expect(await pane.findByRole('article', { name: 'Which threshold?' })).toBeTruthy();
		expect(pane.getByRole('tab', { name: 'Open 2' })).toBeTruthy();
	});
});

describe('the card line, with the decisions pane open', () => {
	it("moves the pane to that card's ticket with one press, as it opens a sidebar", async () => {
		await renderWatched();
		const header = within(await screen.findByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		await (await openPane()).findByRole('article', { name: 'Which threshold?' });
		const line = (await card('TL-1')).getByRole('button', { name: /^Waiting on a decision/ });
		await fireEvent.pointerDown(line, { button: 0, isPrimary: true });
		await fireEvent.click(line, { detail: 1 });
		const pane = await openPane();
		expect(
			pane.getByRole('heading', { level: 2, name: 'Decisions · Login page TL-1' })
		).toBeTruthy();
	});
});

describe('the card line, with the comments sidebar open', () => {
	it('opens the pane with one click, and the sidebar closes', async () => {
		location.hash = '#TL-4';
		await renderWatched();
		await fireEvent.click(await screen.findByRole('button', { name: /^Comments/ }));
		expect(await screen.findByRole('complementary', { name: /Comments/ })).toBeTruthy();
		const line = (await card('TL-5')).getByRole('button', { name: /^Waiting on a decision/ });
		await fireEvent.pointerDown(line, { button: 0, isPrimary: true });
		await fireEvent.click(line, { detail: 1 });
		const pane = await openPane();
		expect(
			pane.getByRole('heading', { level: 2, name: 'Decisions · Write the handler TL-5' })
		).toBeTruthy();
		await vi.waitFor(() =>
			expect(screen.queryByRole('complementary', { name: /Comments/ })).toBeNull()
		);
	});
});

describe('the pane, when decisions change elsewhere', () => {
	it('drops a decision decided elsewhere from Open, and the card line goes', async () => {
		const { working, changed } = await renderWatched();
		await fireEvent.click(
			(await card('TL-17')).getByRole('button', { name: /^Waiting on a decision/ })
		);
		const pane = await openPane();
		await pane.findByRole('article', { name: 'Which threshold?' });
		await working.decide('D-1', { option: 0 });
		changed();
		expect(await pane.findByText('Nothing is waiting on you.')).toBeTruthy();
		expect(pane.getByRole('tab', { name: 'Decided 1' })).toBeTruthy();
		await vi.waitFor(async () => {
			const disk = await card('TL-17');
			expect(disk.queryByRole('button', { name: /^Waiting on a decision/ })).toBeNull();
		});
	});

	it('reads the pane once more when a change comes during the read after a decide', async () => {
		// The first read after the decide, held back until released.
		const late = { held: false, release: () => {} };
		let reads = 0;
		const { working, changed } = await renderWatched((working) => ({
			listDecisions: async (scope, tab, after) => {
				reads += 1;
				const page = await working.listDecisions(scope, tab, after);
				if (!late.held && reads > 1) {
					late.held = true;
					await new Promise<void>((go) => (late.release = go));
				}
				return page;
			}
		}));
		const header = within(await screen.findByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		const pane = await openPane();
		const decision = within(await pane.findByRole('article', { name: 'Which threshold?' }));
		await fireEvent.click(decision.getByRole('button', { name: /^Keep it/ }));
		await vi.waitFor(() => expect(late.held).toBe(true));
		// Decided elsewhere while the first read after the decide is held.
		await working.decide('D-2', { option: 1 });
		changed();
		late.release();
		expect(await pane.findByText('Nothing is waiting on you.')).toBeTruthy();
		expect(pane.getByRole('tab', { name: 'Decided 2' })).toBeTruthy();
	});

	it("closes a card's pane, and says why, when its ticket is removed elsewhere", async () => {
		const { working, changed } = await renderWatched();
		await fireEvent.click(
			(await card('TL-17')).getByRole('button', { name: /^Waiting on a decision/ })
		);
		await (await openPane()).findByRole('article', { name: 'Which threshold?' });
		await working.removeTicket('TL-17');
		changed();
		await vi.waitFor(() =>
			expect(screen.queryByRole('complementary', { name: /^Decisions/ })).toBeNull()
		);
		expect(
			await screen.findByText('That ticket, comment or decision is no longer on the board.')
		).toBeTruthy();
	});

	it("closes a card's pane, and says why, when its ticket was removed before it opened", async () => {
		const { working } = await renderWatched();
		const line = (await card('TL-17')).getByRole('button', { name: /^Waiting on a decision/ });
		await working.removeTicket('TL-17');
		await fireEvent.click(line);
		expect(
			await screen.findByText('That ticket, comment or decision is no longer on the board.')
		).toBeTruthy();
		expect(screen.queryByRole('complementary', { name: /^Decisions/ })).toBeNull();
	});

	it('fills a pane whose first read failed once the board changes', async () => {
		let failing = true;
		vi.spyOn(console, 'error').mockImplementation(() => {});
		const { changed } = await renderWatched((working) => ({
			listDecisions: async (scope, tab, after) => {
				if (failing) throw new Error('offline');
				return working.listDecisions(scope, tab, after);
			}
		}));
		const header = within(await screen.findByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		expect(await screen.findByText('The decisions could not be read.')).toBeTruthy();
		failing = false;
		changed();
		const pane = await openPane();
		expect(await pane.findByRole('article', { name: 'Which threshold?' })).toBeTruthy();
	});

	it('drops a first page asked for before a change, and shows the read after it', async () => {
		const late = { held: false, release: () => {} };
		const { working, changed } = await renderWatched((working) => ({
			listDecisions: async (scope, tab, after) => {
				const page = await working.listDecisions(scope, tab, after);
				if (!late.held) {
					late.held = true;
					await new Promise<void>((go) => (late.release = go));
				}
				return page;
			}
		}));
		const header = within(await screen.findByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		await vi.waitFor(() => expect(late.held).toBe(true));
		await working.decide('D-1', { option: 0 });
		await working.decide('D-2', { option: 0 });
		changed();
		const pane = await openPane();
		expect(await pane.findByText('Nothing is waiting on you.')).toBeTruthy();
		late.release();
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(pane.queryByRole('article', { name: 'Which threshold?' })).toBeNull();
		expect(pane.getByText('Nothing is waiting on you.')).toBeTruthy();
	});

	it('stops at a page that names a next page but adds nothing', async () => {
		let reads = 0;
		const logged = vi.spyOn(console, 'error').mockImplementation(() => {});
		await renderWatched(() => ({
			listDecisions: async () => {
				reads += 1;
				return { decisions: [], next: 'D-1', counts: { open: 2, decided: 0 } };
			}
		}));
		const header = within(await screen.findByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		expect(await screen.findByText('The decisions could not be read.')).toBeTruthy();
		expect(reads).toBe(1);
		expect(logged).toHaveBeenCalled();
	});

	it('reads the pane after a decide even when the level read fails', async () => {
		let decided = false;
		let levelFails = 0;
		vi.spyOn(console, 'error').mockImplementation(() => {});
		await renderWatched((working) => ({
			decide: async (id, answer) => {
				const saved = await working.decide(id, answer);
				decided = true;
				return saved;
			},
			getLevel: async (parent) => {
				if (decided && levelFails === 0) {
					levelFails += 1;
					throw new Error('offline');
				}
				return working.getLevel(parent);
			}
		}));
		const header = within(await screen.findByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		const pane = await openPane();
		const decision = within(await pane.findByRole('article', { name: 'Which threshold?' }));
		await fireEvent.click(decision.getByRole('button', { name: /^Keep it/ }));
		await vi.waitFor(() =>
			expect(pane.queryByRole('article', { name: 'Which threshold?' })).toBeNull()
		);
		expect(levelFails).toBe(1);
	});

	it('drops a next page asked for before a change, once the read again has landed', async () => {
		const observers = stubObservers();
		vi.stubGlobal('IntersectionObserver', observers.Observer);
		const late = { held: false, landed: false, release: () => {} };
		const { working, changed } = await renderWatched((working) => ({
			listDecisions: async (scope, tab, after) => {
				const page = await working.listDecisions(scope, tab, after);
				if (after !== null && !late.held) {
					late.held = true;
					await new Promise<void>((go) => (late.release = go));
					late.landed = true;
				}
				return page;
			}
		}));
		// Two open already; these fill the first page and three more.
		const extra = decisionPageDecisions + 1;
		for (let count = 1; count <= extra; count += 1) {
			await working.askDecision('TL-17', `Extra ${count}?`, options, 'agent-c');
		}
		const header = within(await screen.findByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		const pane = await openPane();
		const lastShown = `Extra ${decisionPageDecisions - 2}?`;
		await pane.findByRole('article', { name: lastShown });
		const last = observers.watching()!;
		last.observer.show(last.element);
		await vi.waitFor(() => expect(late.held).toBe(true));
		// The last question is decided elsewhere while its old page is held.
		const lastQuestion = `Extra ${extra}?`;
		const decided = await working.listDecisions(null, 'open', `D-${decisionPageDecisions}`);
		await working.decide(decided.decisions.at(-1)!.id, { option: 0 });
		changed();
		await pane.findByRole('tab', { name: `Open ${decisionPageDecisions + 2}` });
		late.release();
		// The check waits until the held page has been handed back, then one
		// more turn, so it never looks before the page could show.
		await vi.waitFor(() => expect(late.landed).toBe(true));
		await new Promise((resolve) => setTimeout(resolve, 0));
		expect(pane.queryByRole('article', { name: lastQuestion })).toBeNull();
	});

	it('stops a read again at a page that gives back its cursor, and reads on later', async () => {
		let broken = false;
		let reads = 0;
		vi.spyOn(console, 'error').mockImplementation(() => {});
		const { working, changed } = await renderWatched((working) => ({
			listDecisions: async (scope, tab, after) => {
				reads += 1;
				// A read without end fails here, rather than running out of memory.
				if (reads > 50) throw new Error('read without end');
				const page = await working.listDecisions(scope, tab, null);
				if (!broken) return working.listDecisions(scope, tab, after);
				// A faulty server: each page names its first decision as the next.
				return { ...page, next: page.decisions[0]?.id ?? null };
			}
		}));
		const header = within(await screen.findByRole('banner'));
		await fireEvent.click(header.getByRole('button', { name: /^Decisions/ }));
		const pane = await openPane();
		await pane.findByRole('article', { name: 'Which threshold?' });
		broken = true;
		reads = 0;
		changed();
		expect(await screen.findByText('The decisions could not be read.')).toBeTruthy();
		expect(reads).toBe(2);
		broken = false;
		await working.renameTicket('TL-17', 'Disk alerts');
		changed();
		expect(await screen.findByRole('button', { name: 'Disk alerts' })).toBeTruthy();
	});
});
