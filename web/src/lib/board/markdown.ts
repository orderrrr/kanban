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

// Each `Block` is one part of a text, in reading order. A paragraph keeps its
// line breaks as separate lines.
export type Block =
	| { kind: 'paragraph'; lines: Inline[][] }
	| { kind: 'heading'; level: 1 | 2 | 3; children: Inline[] }
	| ({ kind: 'list' } & List)
	| { kind: 'code'; text: string };

// A list, numbered from `start` when `ordered`. Its items may hold one list
// below them; deeper items join that one, so a list is at most two levels.
export interface List {
	ordered: boolean;
	start: number;
	items: ListItem[];
}

// One item of a list: its lines, and the list below it, if any.
export interface ListItem {
	lines: Inline[][];
	subList: List | null;
}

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
// length squared; the text limits (`descriptionCharsMax` and
// `commentCharsMax`) keep that to a few milliseconds.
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

const fencePattern = /^\s*```[^`]*$/;
const closingFencePattern = /^\s*```\s*$/;
const headingPattern = /^(#{1,3}) (.*\S.*)$/;
const listItemPattern = /^(\s*)(?:([-*])|(\d+)[.)]) (.*\S.*)$/;

// One list item's line, read: how far it is indented, its kind, its number
// and its text.
interface ItemLine {
	indent: number;
	ordered: boolean;
	number: number;
	text: string;
}

// `parseMarkdown` reads a whole text into blocks: paragraphs (split by blank
// lines), headings of one to three `#`, lists (`-`, `*` or a number; see
// `List`), and fenced code blocks, kept as typed.
export function parseMarkdown(text: string): Block[] {
	const lines = text.replace(/\r\n?/g, '\n').split('\n');
	const blocks: Block[] = [];
	let at = 0;
	while (at < lines.length) {
		const line = lines[at] ?? '';
		if (line.trim() === '') {
			at += 1;
			continue;
		}
		if (fencePattern.test(line)) {
			const close = lines.findIndex(
				(other, index) => index > at && closingFencePattern.test(other)
			);
			const end = close === -1 ? lines.length : close;
			blocks.push({ kind: 'code', text: lines.slice(at + 1, end).join('\n') });
			at = end + 1;
			continue;
		}
		const heading = headingPattern.exec(line);
		if (heading !== null) {
			const [, hashes = '', title = ''] = heading;
			const level = headingLevel(hashes.length);
			blocks.push({ kind: 'heading', level, children: parseInline(title.trim()) });
			at += 1;
			continue;
		}
		const first = itemLine(line);
		if (first !== null) {
			const list = readList(lines, at, first);
			blocks.push({ kind: 'list', ...list.list });
			at = list.end;
			continue;
		}
		const paragraph: Inline[][] = [];
		while (at < lines.length && continuesParagraph(lines[at] ?? '')) {
			paragraph.push(parseInline((lines[at] ?? '').trim()));
			at += 1;
		}
		blocks.push({ kind: 'paragraph', lines: paragraph });
	}
	return blocks;
}

// `readList` reads the list whose first item is `first`, on line `start`,
// and gives it with the line after it. An item indented further than the
// first goes in the list below the item before it; an indented line that
// starts no item carries on the last item; a blank line ends the list unless
// an item of the same list follows it.
function readList(lines: string[], start: number, first: ItemLine): { list: List; end: number } {
	const list: List = { ordered: first.ordered, start: first.number, items: [] };
	let last: ListItem | null = null;
	let at = start;
	while (at < lines.length) {
		const line = lines[at] ?? '';
		if (line.trim() === '') {
			const next = lines.findIndex((other, index) => index > at && other.trim() !== '');
			const following = next === -1 ? null : itemLine(lines[next] ?? '');
			if (
				following === null ||
				following.indent > first.indent ||
				following.ordered !== list.ordered
			) {
				break;
			}
			at = next;
			continue;
		}
		const item = itemLine(line);
		if (item !== null && item.indent <= first.indent) {
			if (item.ordered !== list.ordered) break;
			const top: ListItem = { lines: [parseInline(item.text)], subList: null };
			list.items.push(top);
			last = top;
		} else if (item !== null && list.items.length > 0) {
			const owner = list.items[list.items.length - 1];
			if (owner === undefined) break;
			owner.subList ??= { ordered: item.ordered, start: item.number, items: [] };
			const below: ListItem = { lines: [parseInline(item.text)], subList: null };
			owner.subList.items.push(below);
			last = below;
		} else if (last !== null && /^\s/.test(line) && continuesParagraph(line)) {
			last.lines.push(parseInline(line.trim()));
		} else {
			break;
		}
		at += 1;
	}
	return { list, end: at };
}

// `itemLine` reads `line` as a list item, or gives null when it is not one.
function itemLine(line: string): ItemLine | null {
	const match = listItemPattern.exec(line);
	if (match === null) return null;
	const [, indent = '', bullet, number, text = ''] = match;
	return {
		indent: indent.length,
		ordered: bullet === undefined,
		number: number === undefined ? 1 : Number(number),
		text: text.trim()
	};
}

// `continuesParagraph` says whether `line` carries on a paragraph: it is not
// blank and starts no other block. As in Markdown, a numbered line breaks
// into a paragraph only when it starts a list at 1.
function continuesParagraph(line: string): boolean {
	if (line.trim() === '') return false;
	if (fencePattern.test(line) || headingPattern.test(line)) return false;
	const item = itemLine(line);
	return item === null || (item.ordered && item.number !== 1);
}

function headingLevel(hashes: number): 1 | 2 | 3 {
	if (hashes === 1) return 1;
	if (hashes === 2) return 2;
	return 3;
}
