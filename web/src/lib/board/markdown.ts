// This module reads a small part of Markdown into a tree, and
// `Markdown.svelte` draws the tree as page elements. Nothing here is ever
// inserted as HTML, so text from the server can only ever show as text.
// Anything outside the subset shows as typed.

// Each `Inline` is one part of a line of text.
export type Inline =
	| { kind: 'text'; text: string }
	| { kind: 'bold'; children: Inline[] }
	| { kind: 'italic'; children: Inline[] }
	| { kind: 'code'; text: string }
	| { kind: 'link'; href: string; children: Inline[] };

// Only these addresses become links; any other, such as `javascript:`, stays
// text, so a description cannot run script when clicked.
const linkSchemes = ['http:', 'https:', 'mailto:'];

const linkPattern = /^\[([^\]\n]+)\]\(([^()\s]+)\)/;

// `parseInline` reads bold (`**`), italic (`*`, or `_` at word edges), inline
// code and links from one stretch of text.
export function parseInline(text: string): Inline[] {
	const parts: Inline[] = [];
	let plain = '';
	let at = 0;
	const flush = (): void => {
		if (plain !== '') parts.push({ kind: 'text', text: plain });
		plain = '';
	};
	while (at < text.length) {
		const found = markupAt(text, at);
		if (found === null) {
			plain += text[at];
			at += 1;
			continue;
		}
		flush();
		parts.push(found.part);
		at = found.end;
	}
	flush();
	return parts;
}

// `markupAt` gives the markup that starts at `at` and where it ends, or null
// when the text there is plain.
function markupAt(text: string, at: number): { part: Inline; end: number } | null {
	const rest = text.slice(at);
	if (rest.startsWith('`')) {
		const close = text.indexOf('`', at + 1);
		if (close <= at + 1) return null;
		return { part: { kind: 'code', text: text.slice(at + 1, close) }, end: close + 1 };
	}
	if (rest.startsWith('**')) {
		const inner = closed(text, at + 2, '**');
		if (inner === null) return null;
		return { part: { kind: 'bold', children: parseInline(inner.text) }, end: inner.end };
	}
	if (rest.startsWith('*')) {
		const inner = closed(text, at + 1, '*');
		if (inner === null) return null;
		return { part: { kind: 'italic', children: parseInline(inner.text) }, end: inner.end };
	}
	if (rest.startsWith('_') && !isWordCharacter(text[at - 1])) {
		const inner = closed(text, at + 1, '_');
		if (inner === null || isWordCharacter(text[inner.end])) return null;
		return { part: { kind: 'italic', children: parseInline(inner.text) }, end: inner.end };
	}
	const link = linkPattern.exec(rest);
	if (link !== null) {
		const [whole, label, href] = link;
		if (label === undefined || href === undefined) return null;
		if (!linkSchemes.some((scheme) => href.toLowerCase().startsWith(scheme))) return null;
		return { part: { kind: 'link', href, children: parseInline(label) }, end: at + whole.length };
	}
	return null;
}

// `closed` gives the text between a marker that opens at `start` and its
// closing `marker`, or null when there is none. As in Markdown, the text may
// not start or end with a space, so `a * b * c` stays plain. A marker inside
// a code span or a link's address does not close it. Each search looks ahead
// once, so a text full of unclosed markers costs time in proportion to its
// length squared; the text limits (4,000 and 2,000 characters) keep that to
// a few milliseconds.
function closed(text: string, start: number, marker: string): { text: string; end: number } | null {
	if (start >= text.length || /\s/.test(text.charAt(start))) return null;
	let at = start;
	while (at < text.length) {
		const skip = skippedFrom(text, at);
		if (skip !== null) {
			at = skip;
			continue;
		}
		// A single `*` must not close on either half of a `**`.
		const halfOfBold = marker === '*' && (text[at + 1] === '*' || text[at - 1] === '*');
		if (text.startsWith(marker, at) && !halfOfBold) {
			if (at === start || /\s/.test(text.charAt(at - 1))) return null;
			return { text: text.slice(start, at), end: at + marker.length };
		}
		at += 1;
	}
	return null;
}

// `skippedFrom` gives where a code span or a whole link that starts at `at`
// ends, so a search for a closing marker passes over it, or null when none
// starts there.
function skippedFrom(text: string, at: number): number | null {
	if (text[at] === '`') {
		const close = text.indexOf('`', at + 1);
		return close > at + 1 ? close + 1 : null;
	}
	if (text[at] !== '[') return null;
	const link = linkPattern.exec(text.slice(at));
	return link === null ? null : at + link[0].length;
}

function isWordCharacter(character: string | undefined): boolean {
	return character !== undefined && /[\p{L}\p{N}_]/u.test(character);
}
