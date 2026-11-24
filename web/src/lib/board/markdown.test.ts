import { describe, expect, it } from 'vitest';
import type { Inline } from './markdown';
import { parseInline, parseMarkdown } from './markdown';

const text = (value: string): Inline => ({ kind: 'text', text: value });

describe('parseInline', () => {
	it('keeps plain text as one text part', () => {
		expect(parseInline('Plain words, nothing more.')).toEqual([text('Plain words, nothing more.')]);
	});

	it('reads bold, italic and code', () => {
		expect(parseInline('a **bold** b *slanted* c `code` d')).toEqual([
			text('a '),
			{ kind: 'bold', children: [text('bold')] },
			text(' b '),
			{ kind: 'italic', children: [text('slanted')] },
			text(' c '),
			{ kind: 'code', text: 'code' },
			text(' d')
		]);
	});

	it('reads underscores as italic only at word edges, so snake_case stays text', () => {
		expect(parseInline('_slanted_ and list_all_tickets')).toEqual([
			{ kind: 'italic', children: [text('slanted')] },
			text(' and list_all_tickets')
		]);
	});

	it('keeps code as typed, markers inside it included', () => {
		expect(parseInline('`a **b** <i>`')).toEqual([{ kind: 'code', text: 'a **b** <i>' }]);
	});

	it('reads a link to a web or mail address, with Markdown in its label', () => {
		expect(parseInline('see [the **design**](https://example.com/a?b=1) now')).toEqual([
			text('see '),
			{
				kind: 'link',
				href: 'https://example.com/a?b=1',
				children: [text('the '), { kind: 'bold', children: [text('design')] }]
			},
			text(' now')
		]);
		expect(parseInline('[mail](mailto:someone@example.com)')).toEqual([
			{ kind: 'link', href: 'mailto:someone@example.com', children: [text('mail')] }
		]);
	});

	it('keeps a link to any other kind of address as text', () => {
		for (const link of ['[x](javascript:alert(1))', '[x](data:text/html,hi)', '[x](/local)']) {
			expect(parseInline(link)).toEqual([text(link)]);
		}
	});

	it('keeps unclosed or empty markers as text', () => {
		for (const typed of ['**open', '*open', '`open', '[label](', '****', '**', 'a * b * c']) {
			expect(parseInline(typed)).toEqual([text(typed)]);
		}
	});

	it('does not close bold or italic inside a code span or a link address', () => {
		expect(parseInline('*glob `*.ts` files*')).toEqual([
			{ kind: 'italic', children: [text('glob '), { kind: 'code', text: '*.ts' }, text(' files')] }
		]);
		expect(parseInline('**use `a**b` here**')).toEqual([
			{ kind: 'bold', children: [text('use '), { kind: 'code', text: 'a**b' }, text(' here')] }
		]);
		expect(parseInline('*see [a](https://x/*)*')).toEqual([
			{
				kind: 'italic',
				children: [text('see '), { kind: 'link', href: 'https://x/*', children: [text('a')] }]
			}
		]);
	});

	it('closes a single star after a bold inside it, not on the bold', () => {
		expect(parseInline('*a **b** c*')).toEqual([
			{
				kind: 'italic',
				children: [text('a '), { kind: 'bold', children: [text('b')] }, text(' c')]
			}
		]);
	});

	it('keeps an underscore pair that ends inside a word as text', () => {
		expect(parseInline('_a_b')).toEqual([text('_a_b')]);
	});

	it('reads a link scheme in any case, and stops the address at its closing bracket', () => {
		expect(parseInline('[x](HTTPS://a.com)')).toEqual([
			{ kind: 'link', href: 'HTTPS://a.com', children: [text('x')] }
		]);
		expect(parseInline('[x](https://a)b)')).toEqual([
			{ kind: 'link', href: 'https://a', children: [text('x')] },
			text('b)')
		]);
	});

	it('keeps HTML as text', () => {
		expect(parseInline('<script>alert(1)</script>')).toEqual([text('<script>alert(1)</script>')]);
	});

	it('gives nothing for empty text', () => {
		expect(parseInline('')).toEqual([]);
	});
});

describe('parseMarkdown', () => {
	it('reads paragraphs split by blank lines, keeping line breaks inside one', () => {
		expect(parseMarkdown('First line\nsecond line\n\nNext **one**')).toEqual([
			{ kind: 'paragraph', lines: [[text('First line')], [text('second line')]] },
			{ kind: 'paragraph', lines: [[text('Next '), { kind: 'bold', children: [text('one')] }]] }
		]);
	});

	it('reads headings of one to three hashes, and keeps more, or none with no space, as text', () => {
		expect(parseMarkdown('# One\n## Two\n### Three')).toEqual([
			{ kind: 'heading', level: 1, children: [text('One')] },
			{ kind: 'heading', level: 2, children: [text('Two')] },
			{ kind: 'heading', level: 3, children: [text('Three')] }
		]);
		expect(parseMarkdown('#### Four')).toEqual([
			{ kind: 'paragraph', lines: [[text('#### Four')]] }
		]);
		expect(parseMarkdown('#tag')).toEqual([{ kind: 'paragraph', lines: [[text('#tag')]] }]);
	});

	const item = (line: string, subList: unknown = null) => ({ lines: [[text(line)]], subList });

	it('reads lists, plain or numbered, from their first number', () => {
		expect(parseMarkdown('- a\n* b')).toEqual([
			{ kind: 'list', ordered: false, start: 1, items: [item('a'), item('b')] }
		]);
		expect(parseMarkdown('3. a\n4) `b`')).toEqual([
			{
				kind: 'list',
				ordered: true,
				start: 3,
				items: [item('a'), { lines: [[{ kind: 'code', text: 'b' }]], subList: null }]
			}
		]);
	});

	it('keeps a deeper list inside its item, so a numbered list keeps its numbers', () => {
		const subList = (...lines: string[]) => ({
			ordered: false,
			start: 1,
			items: lines.map((line) => item(line))
		});
		expect(parseMarkdown('1. A\n   - r1\n   - r2\n2. B\n   - r3\n3. C')).toEqual([
			{
				kind: 'list',
				ordered: true,
				start: 1,
				items: [item('A', subList('r1', 'r2')), item('B', subList('r3')), item('C')]
			}
		]);
	});

	it('folds items deeper than two levels into the second', () => {
		expect(parseMarkdown('- a\n  - b\n    - c')).toEqual([
			{
				kind: 'list',
				ordered: false,
				start: 1,
				items: [item('a', { ordered: false, start: 1, items: [item('b'), item('c')] })]
			}
		]);
	});

	it('keeps an indented line in the item above it, and a blank line between items in one list', () => {
		expect(parseMarkdown('- item one\n  continues here\n\n- item two')).toEqual([
			{
				kind: 'list',
				ordered: false,
				start: 1,
				items: [
					{ lines: [[text('item one')], [text('continues here')]], subList: null },
					item('item two')
				]
			}
		]);
	});

	it('lets only a bullet or a list starting at 1 break into a paragraph', () => {
		expect(parseMarkdown('We shipped in\n2026. Next year')).toEqual([
			{ kind: 'paragraph', lines: [[text('We shipped in')], [text('2026. Next year')]] }
		]);
		expect(parseMarkdown('- ')).toEqual([{ kind: 'paragraph', lines: [[text('-')]] }]);
	});

	it('ends a paragraph where a list or heading starts, and a list where other text starts', () => {
		expect(parseMarkdown('Intro:\n- a\nAfter\n# Head')).toEqual([
			{ kind: 'paragraph', lines: [[text('Intro:')]] },
			{ kind: 'list', ordered: false, start: 1, items: [item('a')] },
			{ kind: 'paragraph', lines: [[text('After')]] },
			{ kind: 'heading', level: 1, children: [text('Head')] }
		]);
	});

	it('starts a new list when the kind changes', () => {
		expect(parseMarkdown('- a\n1. b')).toEqual([
			{ kind: 'list', ordered: false, start: 1, items: [item('a')] },
			{ kind: 'list', ordered: true, start: 1, items: [item('b')] }
		]);
	});

	it('closes a code block only on a bare fence, and opens none on inline triple backticks', () => {
		expect(parseMarkdown('```zig\na\n```zig\nmore\n```')).toEqual([
			{ kind: 'code', text: 'a\n```zig\nmore' }
		]);
		expect(parseMarkdown('```foo``` is inline\nnext')).toEqual([
			{
				kind: 'paragraph',
				lines: [[text('``'), { kind: 'code', text: 'foo' }, text('`` is inline')], [text('next')]]
			}
		]);
	});

	it('keeps a fenced code block as typed, to its closing fence or the end', () => {
		expect(parseMarkdown('```zig\nconst a = **b**;\n\n# not a heading\n```\nAfter')).toEqual([
			{ kind: 'code', text: 'const a = **b**;\n\n# not a heading' },
			{ kind: 'paragraph', lines: [[text('After')]] }
		]);
		expect(parseMarkdown('```\nopen to the end')).toEqual([
			{ kind: 'code', text: 'open to the end' }
		]);
	});

	it('reads Windows line ends as plain ones', () => {
		expect(parseMarkdown('a\r\nb')).toEqual([
			{ kind: 'paragraph', lines: [[text('a')], [text('b')]] }
		]);
	});

	it('gives nothing for empty or blank text', () => {
		expect(parseMarkdown('')).toEqual([]);
		expect(parseMarkdown(' \n\n ')).toEqual([]);
	});
});
