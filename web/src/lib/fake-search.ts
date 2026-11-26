import type { Mark, SearchMatch, SearchPage, SearchResult, Ticket, TicketComment } from './types';
import {
	ApiError,
	charCount,
	commentNumber,
	generatedNumber,
	missingCharWordCharsMin,
	searchQueryCharsMax,
	searchQueryCharsMin,
	searchResultsMax,
	snippetCharsMax,
	snippetLeadChars,
	trimText,
	wrongCharWordCharsMin
} from './types';

// The fields of a ticket a search reads, in the order a match in them ranks.
const fieldOrder = ['name', 'id', 'description', 'comment'] as const;

// A field that matched: where, its marks, and whether every word matched
// exactly.
interface FieldMatch {
	match: SearchMatch;
	exact: boolean;
}

// Searches the tickets and comments by the search rules the server follows
// too: the best match of each ticket, the best tickets first. A query over `searchQueryCharsMax` is `too_long`.
export function searchBoard(
	tickets: Ticket[],
	comments: TicketComment[],
	query: string
): SearchPage {
	const trimmed = trimText(query);
	if (charCount(trimmed) > searchQueryCharsMax) throw new ApiError('too_long');
	if (charCount(trimmed) < searchQueryCharsMin) return { results: [] };
	const words = trimmed.split(/[ \t\r\n]+/).map(folded);
	// The index finds a word by three characters at a time, and a NUL ends an
	// index query's text, so only a word that long without one can be found
	// there; the others must still match.
	const findable = (word: string[]) => word.length >= searchQueryCharsMin && !word.includes('\0');
	if (!words.some(findable)) return { results: [] };
	const found = tickets.flatMap((ticket) => {
		const best = bestMatch(ticket, ownComments(comments, ticket.id), words);
		return best === null ? [] : [{ ticket, best }];
	});
	const ranked = found.toSorted(
		(first, second) =>
			rank(first.best) - rank(second.best) ||
			ticketNumber(second.ticket) - ticketNumber(first.ticket)
	);
	const results = ranked.slice(0, searchResultsMax).map(({ ticket, best }): SearchResult => ({
		ticketId: ticket.id,
		ticketName: ticket.name,
		column: ticket.column,
		match: best.match
	}));
	return { results };
}

// Gives the ticket's own comments, newest first.
function ownComments(comments: TicketComment[], ticketId: string): TicketComment[] {
	return comments
		.filter((comment) => comment.ticketId === ticketId)
		.toSorted((first, second) => commentNumber(second.id) - commentNumber(first.id));
}

// Gives the ticket's first field where every word matches exactly, or else its
// first field where every word matches at all, or null.
function bestMatch(
	ticket: Ticket,
	comments: TicketComment[],
	words: string[][]
): FieldMatch | null {
	const fields: (() => FieldMatch | null)[] = [
		() => markedMatch(ticket.name, words, (marks) => ({ in: 'name', marks })),
		() => markedMatch(ticket.id, words, (marks) => ({ in: 'id', marks })),
		() =>
			snippetMatch(ticket.description, words, (text, marks) => ({
				in: 'description',
				text,
				marks
			})),
		...comments.map(
			(comment) => () =>
				snippetMatch(comment.text, words, (text, marks) => ({
					in: 'comment',
					text,
					marks,
					commentId: comment.id,
					at: comment.at
				}))
		)
	];
	let fuzzy: FieldMatch | null = null;
	for (const field of fields) {
		const matched = field();
		if (matched === null) continue;
		if (matched.exact) return matched;
		fuzzy ??= matched;
	}
	return fuzzy;
}

// Exact matches rank before fuzzy ones; then by field.
function rank(best: FieldMatch): number {
	return (best.exact ? 0 : fieldOrder.length) + fieldOrder.indexOf(best.match.in);
}

function ticketNumber(ticket: Ticket): number {
	const number = generatedNumber(ticket.id);
	if (number === null) throw new Error(`${ticket.id} is not a generated ticket ID`);
	return number;
}

// Gives the match of a name or an ID, marked in the whole text.
function markedMatch(
	text: string,
	words: string[][],
	make: (marks: Mark[]) => SearchMatch
): FieldMatch | null {
	const found = fieldMarks(text, words);
	return found === null ? null : { match: make(found.marks), exact: found.exact };
}

// Gives the match of a description or a comment, as a snippet of its text.
function snippetMatch(
	text: string,
	words: string[][],
	make: (text: string, marks: Mark[]) => SearchMatch
): FieldMatch | null {
	const found = fieldMarks(text, words);
	if (found === null) return null;
	const snippet = snippetOf(text, found.marks);
	return { match: make(snippet.text, snippet.marks), exact: found.exact };
}

// Gives the marks of every word in `text`, overlapping ones joined, and
// whether every word matched exactly; or null when a word does not match.
function fieldMarks(text: string, words: string[][]): { marks: Mark[]; exact: boolean } | null {
	const characters = folded(text);
	const found: { mark: Mark; exact: boolean }[] = [];
	for (const word of words) {
		const match = wordMatch(characters, word);
		if (match === null) return null;
		found.push(match);
	}
	const sorted = found.map(({ mark }) => mark).toSorted((first, second) => first[0] - second[0]);
	const marks: Mark[] = [];
	for (const [start, end] of sorted) {
		const last = marks.at(-1);
		if (last !== undefined && start < last[1]) last[1] = Math.max(last[1], end);
		else marks.push([start, end]);
	}
	return { marks, exact: found.every((match) => match.exact) };
}

// Gives the first place `word` is in `text` exactly, or else the first place
// it is with one character different or missing, as the search rules allow.
function wordMatch(text: string[], word: string[]): { mark: Mark; exact: boolean } | null {
	const length = word.length;
	for (let start = 0; start + length <= text.length; start++) {
		if (differences(text.slice(start, start + length), word) === 0) {
			return { mark: [start, start + length], exact: true };
		}
	}
	const wrongForgiven = length >= wrongCharWordCharsMin;
	const missingForgiven = length >= missingCharWordCharsMin;
	for (let start = 0; start + length <= text.length; start++) {
		const same = text.slice(start, start + length);
		if (wrongForgiven && differences(same, word) === 1) {
			return { mark: [start, start + length], exact: false };
		}
		const longer = text.slice(start, start + length + 1);
		if (missingForgiven && longer.length === length + 1 && oneMore(longer, word)) {
			return { mark: [start, start + length + 1], exact: false };
		}
	}
	return null;
}

// Gives how many places two runs of the same length differ in.
function differences(first: string[], second: string[]): number {
	return first.filter((character, at) => character !== second[at]).length;
}

// Says whether `longer` is `word` with one character more.
function oneMore(longer: string[], word: string[]): boolean {
	return longer.some((_character, at) => differences(longer.toSpliced(at, 1), word) === 0);
}

// Gives the whole text when it is short enough, or else `snippetCharsMax`
// characters from `snippetLeadChars` before the first mark, kept within the text,
// with the marks that start inside it, cut to its end.
function snippetOf(text: string, marks: Mark[]): { text: string; marks: Mark[] } {
	const characters = [...text];
	if (characters.length <= snippetCharsMax) return { text, marks };
	const first = marks[0]?.[0] ?? 0;
	const start = Math.min(
		Math.max(0, first - snippetLeadChars),
		characters.length - snippetCharsMax
	);
	const end = start + snippetCharsMax;
	const kept = marks
		.filter(([markStart]) => markStart < end)
		.map(([markStart, markEnd]): Mark => [markStart - start, Math.min(markEnd, end) - start]);
	return { text: characters.slice(start, end).join(''), marks: kept };
}

// Gives the text's characters, each in its simple lower case, as the server
// compares them. Only "İ" has a lower case of two characters ("i" and a dot
// above); its simple lower case is the first of them, "i".
function folded(text: string): string[] {
	return [...text].map((character) => [...character.toLowerCase()][0] ?? character);
}
