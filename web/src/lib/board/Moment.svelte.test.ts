// @vitest-environment jsdom
import { render, screen } from '@testing-library/svelte';
import { describe, expect, it } from 'vitest';
import { displayTime } from './dates';
import Moment from './Moment.svelte';

describe('a moment', () => {
	it('shows the local time of the moment it holds, and holds that moment', () => {
		const at = '2026-11-25T09:12:00.000Z';
		render(Moment, { at });
		expect(screen.getByText(displayTime(at)).getAttribute('datetime')).toBe(at);
	});
});
