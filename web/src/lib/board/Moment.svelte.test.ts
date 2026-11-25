// @vitest-environment jsdom
import { render } from '@testing-library/svelte';
import { describe, expect, it } from 'vitest';
import { displayTime } from './dates';
import Moment from './Moment.svelte';

describe('a moment', () => {
	it('shows the local time of the moment it holds, and holds that moment', () => {
		const at = '2026-11-25T09:12:00.000Z';
		const { container } = render(Moment, { at });
		const time = container.querySelector('time');
		expect(time?.getAttribute('datetime')).toBe(at);
		expect(time?.textContent).toBe(displayTime(at));
	});
});
