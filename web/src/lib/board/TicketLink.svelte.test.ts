// @vitest-environment jsdom
import { render, screen } from '@testing-library/svelte';
import { describe, expect, it } from 'vitest';
import TicketLink from './TicketLink.svelte';

describe('a ticket link', () => {
	it('says which ticket, and its name opens it through the address', () => {
		const { container } = render(TicketLink, { id: 'TL-4', name: 'Develop with tests' });
		expect(container.textContent?.replace(/\s+/g, ' ').trim()).toBe('on Develop with tests TL-4');
		expect(screen.getByRole('link', { name: 'Develop with tests' }).getAttribute('href')).toBe(
			'#TL-4'
		);
	});
});
