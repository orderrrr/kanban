// @vitest-environment jsdom
import { render, screen } from '@testing-library/svelte';
import { createRawSnippet } from 'svelte';
import { describe, expect, it } from 'vitest';
import Problem from './Problem.svelte';

describe('a problem line', () => {
	it('says why, as an alert that is read out when it shows', () => {
		const children = createRawSnippet(() => ({ render: () => '<span>The dates clash.</span>' }));
		render(Problem, { children });
		expect(screen.getByRole('alert').textContent).toBe('The dates clash.');
	});
});
