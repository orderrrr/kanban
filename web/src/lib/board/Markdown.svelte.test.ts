// @vitest-environment jsdom
import { render, screen, within } from '@testing-library/svelte';
import { describe, expect, it } from 'vitest';
import Markdown from './Markdown.svelte';

// A line break and the kind of a list have no role or text of their own, so
// these read them from an element first found by its role.
function lineBreaks(element: HTMLElement): number {
	return element.querySelectorAll(':scope > br').length;
}

describe('Markdown', () => {
	it('draws paragraphs with their line breaks, and bold, italic and code inside them', () => {
		render(Markdown, {
			text: 'One **bold** and *slanted*\nthen `code`\n\nNext paragraph',
			topHeading: 2
		});
		const [first, second] = screen.getAllByRole('paragraph');
		if (first === undefined || second === undefined) throw new Error('two paragraphs expected');
		expect(within(first).getByRole('strong').textContent).toBe('bold');
		expect(within(first).getByRole('emphasis').textContent).toBe('slanted');
		expect(within(first).getByRole('code').textContent).toBe('code');
		expect(first.textContent).toBe('One bold and slantedthen code');
		expect(lineBreaks(first)).toBe(1);
		expect(second.textContent).toBe('Next paragraph');
	});

	it('draws headings below the heading the text sits under', () => {
		render(Markdown, { text: '# Goal\n## Steps\n### Detail', topHeading: 2 });
		expect(screen.getByRole('heading', { level: 2, name: 'Goal' })).toBeTruthy();
		expect(screen.getByRole('heading', { level: 3, name: 'Steps' })).toBeTruthy();
		expect(screen.getByRole('heading', { level: 4, name: 'Detail' })).toBeTruthy();
	});

	it('starts from the shallowest heading the text has, so no level is skipped', () => {
		render(Markdown, { text: '## Done when\n### Step', topHeading: 2 });
		expect(screen.getByRole('heading', { level: 2, name: 'Done when' })).toBeTruthy();
		expect(screen.getByRole('heading', { level: 3, name: 'Step' })).toBeTruthy();
	});

	it('draws headings a level deeper under a third-level heading', () => {
		render(Markdown, { text: '# Goal\n## Steps\n### Detail', topHeading: 3 });
		expect(screen.getByRole('heading', { level: 3, name: 'Goal' })).toBeTruthy();
		expect(screen.getByRole('heading', { level: 4, name: 'Steps' })).toBeTruthy();
		expect(screen.getByRole('heading', { level: 5, name: 'Detail' })).toBeTruthy();
	});

	it('draws plain and numbered lists', () => {
		render(Markdown, { text: '- a\n- b\n\n1. c', topHeading: 2 });
		const [plain, numbered] = screen.getAllByRole('list');
		if (plain === undefined || numbered === undefined) throw new Error('two lists expected');
		expect(
			within(plain)
				.getAllByRole('listitem')
				.map((item) => item.textContent?.trim())
		).toEqual(['a', 'b']);
		expect(plain.getAttribute('start')).toBeNull();
		expect(numbered.getAttribute('start')).toBe('1');
		expect(within(numbered).getByRole('listitem').textContent?.trim()).toBe('c');
	});

	it("keeps a numbered list's numbers, with a sub-list inside its item", () => {
		render(Markdown, { text: '3. A\n   - r1\n4. B', topHeading: 2 });
		const numbered = screen.getAllByRole('list').find((list) => list.getAttribute('start') === '3');
		if (numbered === undefined) throw new Error('a list numbered from 3 expected');
		const first = within(numbered).getByText('A', { exact: false, selector: 'li' });
		expect(within(within(first).getByRole('list')).getByRole('listitem').textContent?.trim()).toBe(
			'r1'
		);
		expect(within(numbered).getByText('B', { selector: 'li' })).toBeTruthy();
	});

	it('keeps the lines of a list item apart', () => {
		render(Markdown, { text: '- one\n  two', topHeading: 2 });
		const item = screen.getByRole('listitem');
		expect(item.textContent?.trim()).toBe('onetwo');
		expect(lineBreaks(item)).toBe(1);
	});

	it('draws a code block as typed', () => {
		render(Markdown, { text: '```\n**not bold**\n  kept\n```', topHeading: 2 });
		expect(screen.getByRole('code').textContent).toBe('**not bold**\n  kept');
		expect(screen.queryByRole('strong')).toBeNull();
	});

	it('opens a link in a new tab, without giving the new page this one', () => {
		render(Markdown, { text: 'See [the design](https://example.com/design).', topHeading: 2 });
		const link = screen.getByRole('link', { name: 'the design' });
		expect(link.getAttribute('href')).toBe('https://example.com/design');
		expect(link.getAttribute('target')).toBe('_blank');
		expect(link.getAttribute('rel')).toBe('noopener noreferrer');
		expect(screen.getByRole('paragraph').textContent).toBe('See the design.');
	});

	it('shows HTML and script links as text, never as elements', () => {
		const typed = '<script>alert(1)</script> <b>x</b> [go](javascript:alert%281%29)';
		render(Markdown, { text: typed, topHeading: 2 });
		expect(screen.getByRole('paragraph').textContent).toBe(typed);
		expect(screen.queryByRole('strong')).toBeNull();
		expect(screen.queryByRole('link')).toBeNull();
	});
});
