// Test-only: renders the board page under a fake `Api` that keeps the board in
// `localStorage`, as the root layout does until it talks to the server. A
// second call reads what the first one saved, as a reload would.
import { render } from '@testing-library/svelte';
import { createFakeApi } from '../lib/fake-api';
import PageWithApi from './PageWithApi.test.svelte';
import { testToday } from './test-today';

export function renderBoard(): void {
	render(PageWithApi, { api: createFakeApi(localStorage, testToday, () => new Date()) });
}
