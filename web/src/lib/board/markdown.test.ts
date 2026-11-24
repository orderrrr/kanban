import { describe, expect, it } from 'vitest';
import type { Inline } from './markdown';
import { parseInline } from './markdown';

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
