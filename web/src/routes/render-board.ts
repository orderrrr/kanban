// Test-only: renders the board page under a fake `Api` that keeps the board in
// `localStorage`, so component tests need no server. A second render reads
// what the first one saved, as a reload would.
import { render } from '@testing-library/svelte';
import type { Api } from '../lib/api';
import { createFakeApi } from '../lib/fake-api';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

// It renders the page under `api`, or under a fresh fake `Api` when none is
// given.
export function renderBoard(
	api: Api = createFakeApi(localStorage, testToday, () => new Date())
): void {
	render(PageWithApi, { api });
}
