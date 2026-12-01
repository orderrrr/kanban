import { describe, expect, it } from 'vitest';
import type { Api } from './api';
import type { BoardStorage } from './fake-api';
import { MalformedRequest, createFakeApi, storageKey } from './fake-api';
import type { SearchResult } from './types';
import {
	ApiError,
	isSearchPage,
	searchQueryCharsMax,
	searchQueryCharsMin,
	missingCharWordCharsMin,
	searchResultsMax,
	searchRowsMax,
	snippetCharsMax,
	snippetLeadChars,
	wrongCharWordCharsMin
} from './types';

const today = '2026-11-03';

// This is a stand-in for `localStorage`.
class MemoryStorage implements BoardStorage {
	items = new Map<string, string>();

	getItem(key: string): string | null {
		return this.items.get(key) ?? null;
	}

	setItem(key: string, value: string): void {
		this.items.set(key, value);
	}
}

// Gives a clock that moves one second forward on each read, so comments get
// times in the order they are written.
function movingClock(): () => Date {
	let seconds = 0;
	return () => new Date(Date.UTC(2026, 10, 3, 9, 0, seconds++));
}

// Gives a fake `Api` over an empty board, whose searches read at most
// `searchRows` rows of the index.
function emptyApi(searchRows = searchRowsMax): Api {
	const storage = new MemoryStorage();
	const board = { tickets: [], generatedNumberNext: 1, comments: [], commentNumberNext: 1 };
	storage.items.set(storageKey, JSON.stringify(board));
	return createFakeApi(storage, today, movingClock(), searchRows);
}

// Adds a top-level ticket named `name` with `description`, and gives its ID.
async function addTicket(api: Api, name: string, description = ''): Promise<string> {
	const ticket = await api.createTicket(name, null, null);
	if (description !== '') await api.setDescription(ticket.id, description);
	return ticket.id;
}

// Gives the search's results, checked against the shape the API gives.
async function search(api: Api, query: string): Promise<SearchResult[]> {
	const page = await api.searchTickets(query);
	expect(isSearchPage(page)).toBe(true);
	return page.results;
}

describe('searchTickets on the fake', () => {
	describe('the query', () => {
		it(`finds nothing under ${searchQueryCharsMin} characters, after the trim`, async () => {
			const api = emptyApi();
			await addTicket(api, 'ab');
			expect(await search(api, 'ab')).toEqual([]);
			expect(await search(api, '  ab \n')).toEqual([]);
			expect(await search(api, '')).toEqual([]);
		});

		it(`finds nothing when no word has ${searchQueryCharsMin} characters`, async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'a b c abc');
			expect(await search(api, 'a b c')).toEqual([]);
			// A short word beside a longer one is still checked.
			expect((await search(api, 'b abc')).map((result) => result.ticketId)).toEqual([id]);
			expect(await search(api, 'z abc')).toEqual([]);
		});

		it('does not count a word with a NUL as one the index can find, but still matches it', async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'ab\0cde form');
			expect(await search(api, 'ab\0cde')).toEqual([]);
			const [result] = await search(api, 'ab\0cde form');
			expect(result?.ticketId).toBe(id);
			expect(result?.match).toEqual({
				in: 'name',
				marks: [
					[0, 6],
					[7, 11]
				]
			});
		});

		it(`searches from ${searchQueryCharsMin} characters`, async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'abc');
			expect((await search(api, ' abc ')).map((result) => result.ticketId)).toEqual([id]);
		});

		it(`takes ${searchQueryCharsMax} characters and refuses one more as too_long`, async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'Long', 'a'.repeat(searchQueryCharsMax));
			const found = await search(api, 'a'.repeat(searchQueryCharsMax));
			expect(found.map((result) => result.ticketId)).toEqual([id]);
			await expect(api.searchTickets('a'.repeat(searchQueryCharsMax + 1))).rejects.toEqual(
				new ApiError('too_long')
			);
		});

		it('reads quotes and operators as text', async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'Say "back*" OR');
			expect((await search(api, '"back*" OR')).map((result) => result.ticketId)).toEqual([id]);
			expect(await search(api, 'NOT backup')).toEqual([]);
		});

		it('refuses a query that is not text as a malformed request', async () => {
			const api = emptyApi();
			const notText: unknown = 3;
			// @ts-expect-error A typed page cannot send this; the test sends it on purpose.
			await expect(api.searchTickets(notText)).rejects.toBeInstanceOf(MalformedRequest);
		});
	});

	describe('a match', () => {
		it('finds a part word in a name, marked, in any case', async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'Nightly Backup script');
			expect(await search(api, 'BACK')).toEqual([
				{
					ticketId: id,
					ticketName: 'Nightly Backup script',
					column: 'backlog',
					match: { in: 'name', marks: [[8, 12]] }
				}
			]);
		});

		it('compares accented letters in lower case too', async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'Été report');
			expect((await search(api, 'ÉTÉ')).map((result) => result.ticketId)).toEqual([id]);
			// "İ" lowers to "i", one character, so the marks stay in place.
			const dotted = await addTicket(api, 'İzmir trip');
			const [result] = await search(api, 'izmir');
			expect(result).toEqual(
				expect.objectContaining({ ticketId: dotted, match: { in: 'name', marks: [[0, 5]] } })
			);
		});

		it('counts marks in characters, after an accent and an emoji', async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'é 🙂 backup');
			const [result] = await search(api, 'backup');
			expect(result?.ticketId).toBe(id);
			expect(result?.match).toEqual({ in: 'name', marks: [[4, 10]] });
		});

		it('finds a ticket by its ID', async () => {
			const api = emptyApi();
			await addTicket(api, 'First');
			const second = await addTicket(api, 'Second');
			expect(await search(api, second)).toEqual([
				{
					ticketId: second,
					ticketName: 'Second',
					column: 'backlog',
					match: { in: 'id', marks: [[0, 4]] }
				}
			]);
		});

		it('needs every word in one field, and marks each', async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'Nightly backup script', 'Runs at night');
			expect(await search(api, 'script nightly')).toEqual([
				expect.objectContaining({
					ticketId: id,
					match: {
						in: 'name',
						marks: [
							[0, 7],
							[15, 21]
						]
					}
				})
			]);
			// "runs" is only in the description, and "script" only in the name.
			expect(await search(api, 'runs script')).toEqual([]);
		});

		it('joins overlapping marks and keeps touching ones apart', async () => {
			const api = emptyApi();
			await addTicket(api, 'backup');
			const [overlapping] = await search(api, 'back kup');
			expect(overlapping?.match).toEqual({ in: 'name', marks: [[0, 6]] });
			const [touching] = await search(api, 'back up');
			expect(touching?.match).toEqual({
				in: 'name',
				marks: [
					[0, 4],
					[4, 6]
				]
			});
		});
	});

	describe('a fuzzy match', () => {
		it(`finds a word of ${wrongCharWordCharsMin} or more characters with one character different`, async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'The backup script');
			const [result] = await search(api, 'scropt');
			expect(result).toEqual(
				expect.objectContaining({ ticketId: id, match: { in: 'name', marks: [[11, 17]] } })
			);
		});

		it(`finds a word of ${missingCharWordCharsMin} or more characters with one character missing`, async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'The backup script');
			const [result] = await search(api, 'scrpt');
			expect(result).toEqual(
				expect.objectContaining({ ticketId: id, match: { in: 'name', marks: [[11, 17]] } })
			);
		});

		it('forgives a wrong character and a missing one only from their lengths', async () => {
			expect([missingCharWordCharsMin, wrongCharWordCharsMin]).toEqual([5, 6]);
			const api = emptyApi();
			await addTicket(api, 'Paper and backup');
			// One wrong character in a word of 5 is not forgiven; one missing is.
			expect(await search(api, 'papar')).toEqual([]);
			expect(await search(api, 'papr')).toEqual([]);
			expect(await search(api, 'backp')).not.toEqual([]);
			expect(await search(api, 'bakkup')).not.toEqual([]);
		});

		it('takes a wrong character before a missing one at the same start', async () => {
			const api = emptyApi();
			await addTicket(api, 'abcdeXf');
			// "abcdeX" has one wrong character, and "abcdeXf" one more.
			const [result] = await search(api, 'abcdef');
			expect(result?.match).toEqual({ in: 'name', marks: [[0, 6]] });
		});

		it('takes the earliest fuzzy match', async () => {
			const api = emptyApi();
			await addTicket(api, 'bakkup and backap');
			const [result] = await search(api, 'backup');
			expect(result?.match).toEqual({ in: 'name', marks: [[0, 6]] });
		});

		it('does not forgive two characters', async () => {
			const api = emptyApi();
			await addTicket(api, 'The backup script');
			expect(await search(api, 'scrupd')).toEqual([]);
		});
	});

	describe('a description or comment match', () => {
		it('gives the whole text of a short description', async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'Report', 'Runs the backup at night');
			expect(await search(api, 'backup')).toEqual([
				{
					ticketId: id,
					ticketName: 'Report',
					column: 'backlog',
					match: { in: 'description', text: 'Runs the backup at night', marks: [[9, 15]] }
				}
			]);
		});

		it(`gives the whole text up to ${snippetCharsMax} characters, and cuts one more`, async () => {
			const api = emptyApi();
			const atLimit = `backup${'y'.repeat(snippetCharsMax - 6)}`;
			await addTicket(api, 'Report', atLimit);
			expect((await search(api, 'backup'))[0]?.match).toEqual({
				in: 'description',
				text: atLimit,
				marks: [[0, 6]]
			});
			const over = emptyApi();
			await addTicket(over, 'Report', `${atLimit}z`);
			expect((await search(over, 'backup'))[0]?.match).toEqual({
				in: 'description',
				text: atLimit,
				marks: [[0, 6]]
			});
		});

		it(`gives ${snippetCharsMax} characters from ${snippetLeadChars} before the first mark of a long one`, async () => {
			const api = emptyApi();
			const before = 'x'.repeat(100);
			const after = 'y'.repeat(200);
			await addTicket(api, 'Report', `${before}backup${after}`);
			const [result] = await search(api, 'backup');
			expect(result?.match).toEqual({
				in: 'description',
				text: `${'x'.repeat(snippetLeadChars)}backup${'y'.repeat(snippetCharsMax - snippetLeadChars - 6)}`,
				marks: [[snippetLeadChars, snippetLeadChars + 6]]
			});
		});

		it('starts the snippet at the start, or ends it at the end, when the mark is near one', async () => {
			const api = emptyApi();
			const tail = 'y'.repeat(300);
			const head = 'x'.repeat(300);
			await addTicket(api, 'Early', `ab backup${tail}`);
			await addTicket(api, 'Late', `${head}backup zz`);
			const results = await search(api, 'backup');
			const early = results.find((result) => result.ticketName === 'Early');
			const late = results.find((result) => result.ticketName === 'Late');
			expect(early?.match).toEqual({
				in: 'description',
				text: `ab backup${'y'.repeat(snippetCharsMax - 9)}`,
				marks: [[3, 9]]
			});
			expect(late?.match).toEqual({
				in: 'description',
				text: `${'x'.repeat(snippetCharsMax - 9)}backup zz`,
				marks: [[snippetCharsMax - 9, snippetCharsMax - 3]]
			});
		});

		it('cuts a mark that runs past the snippet, and drops one after it', async () => {
			const api = emptyApi();
			const gap = 'y'.repeat(snippetCharsMax - snippetLeadChars - 6 - 4);
			await addTicket(
				api,
				'Report',
				`${'x'.repeat(snippetLeadChars)}alpha ${gap}betagamma ${'z'.repeat(50)}delta`
			);
			const [result] = await search(api, 'alpha betagamma delta');
			expect(result?.match).toEqual({
				in: 'description',
				text: expect.any(String),
				marks: [
					[snippetLeadChars, snippetLeadChars + 5],
					[snippetCharsMax - 4, snippetCharsMax]
				]
			});
		});

		it('counts a snippet in characters, with accents and emoji around the mark', async () => {
			const api = emptyApi();
			// 100 characters before the mark, and 100 after: 206 in all.
			await addTicket(api, 'Report', `${'é🙂'.repeat(50)}backup${'🙂'.repeat(100)}`);
			const [result] = await search(api, 'backup');
			// The snippet ends at the text's end, so it starts 206 - 160 = 46 in.
			expect(result?.match).toEqual({
				in: 'description',
				text: `${'é🙂'.repeat(27)}backup${'🙂'.repeat(100)}`,
				marks: [[54, 60]]
			});
		});

		it("finds the ticket's newest matching comment, with its ID and time", async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'Report');
			await api.addComment(id, 'The backup failed');
			const newer = await api.addComment(id, 'The backup ran');
			await api.addComment(id, 'Nothing to say');
			expect(await search(api, 'backup')).toEqual([
				{
					ticketId: id,
					ticketName: 'Report',
					column: 'backlog',
					match: {
						in: 'comment',
						text: 'The backup ran',
						marks: [[4, 10]],
						commentId: newer.id,
						at: newer.at
					}
				}
			]);
		});

		it("gives a sub-ticket's comment to the sub-ticket, not to its parent", async () => {
			const api = emptyApi();
			const parent = await addTicket(api, 'Parent');
			const child = await api.createTicket('Child', null, parent);
			await api.addComment(child.id, 'The backup ran');
			expect((await search(api, 'backup')).map((result) => result.ticketId)).toEqual([child.id]);
		});
	});

	describe('the results', () => {
		it('give each ticket once, by its best field: name, ID, description, comment', async () => {
			const api = emptyApi();
			const id = await addTicket(api, 'Backup', 'The backup');
			await api.addComment(id, 'Backup again');
			expect(await search(api, 'backup')).toEqual([
				expect.objectContaining({ ticketId: id, match: { in: 'name', marks: [[0, 6]] } })
			]);
		});

		it("give a ticket's exact match in a later field over a fuzzy one in its name", async () => {
			const api = emptyApi();
			const exact = await addTicket(api, 'Backop', 'backup');
			const fuzzy = await addTicket(api, 'Backap');
			expect(await search(api, 'backup')).toEqual([
				expect.objectContaining({
					ticketId: exact,
					match: { in: 'description', text: 'backup', marks: [[0, 6]] }
				}),
				expect.objectContaining({ ticketId: fuzzy, match: { in: 'name', marks: [[0, 6]] } })
			]);
		});

		it('put a name match before an ID match', async () => {
			const api = emptyApi();
			const byId = await addTicket(api, 'Alpha');
			const byName = await addTicket(api, `See ${byId}`);
			const order = (await search(api, byId)).map((result) => result.ticketId);
			expect(order).toEqual([byName, byId]);
		});

		it('put exact matches first, then by field, then the newest ticket first', async () => {
			const api = emptyApi();
			const fuzzyName = await addTicket(api, 'Backop');
			const oldComment = await addTicket(api, 'Old');
			await api.addComment(oldComment, 'backup');
			const description = await addTicket(api, 'Notes', 'backup');
			const newComment = await addTicket(api, 'New');
			await api.addComment(newComment, 'backup');
			const name = await addTicket(api, 'Backup');
			const order = (await search(api, 'backup')).map((result) => result.ticketId);
			expect(order).toEqual([name, description, newComment, oldComment, fuzzyName]);
		});

		it(`stop at ${searchResultsMax}`, async () => {
			const api = emptyApi();
			for (let count = 0; count <= searchResultsMax; count++) await addTicket(api, 'Backup');
			expect(await search(api, 'backup')).toHaveLength(searchResultsMax);
		});

		it('say they did not stop at the cap', async () => {
			const api = emptyApi();
			await addTicket(api, 'Backup');
			expect((await api.searchTickets('backup')).capped).toBe(false);
		});

		it('leave out a removed ticket and a removed comment', async () => {
			const api = emptyApi();
			const gone = await addTicket(api, 'Backup');
			await api.removeTicket(gone);
			const kept = await addTicket(api, 'Report');
			const comment = await api.addComment(kept, 'backup');
			await api.removeComment(comment.id);
			expect(await search(api, 'backup')).toEqual([]);
		});
	});

	// The fake reads the rows the server's index would give, in its order:
	// each pass (exact, then fuzzy) reads each field's rows, newest first.
	describe('the cap', () => {
		it('counts the rows read over both passes', async () => {
			// Each pass reads both names: 4 rows.
			const whole = emptyApi(4);
			const capped = emptyApi(3);
			for (const api of [whole, capped]) {
				await addTicket(api, 'Backup');
				await addTicket(api, 'Backup');
			}
			const results = await search(whole, 'backup');
			expect(results).toHaveLength(2);
			expect((await whole.searchTickets('backup')).capped).toBe(false);
			expect(await capped.searchTickets('backup')).toEqual({ results, capped: true });
		});

		it('gives the newest matches it read', async () => {
			const api = emptyApi(4);
			const ids: string[] = [];
			for (let count = 0; count < 5; count++) ids.push(await addTicket(api, 'Backup'));
			const page = await api.searchTickets('backup');
			expect(page.capped).toBe(true);
			expect(page.results.map((result) => result.ticketId)).toEqual(ids.slice(1).reverse());
		});

		it('is not reached by a page that fills at it', async () => {
			const api = emptyApi(searchResultsMax);
			for (let count = 0; count <= searchResultsMax; count++) await addTicket(api, 'Login');
			const page = await api.searchTickets('login');
			expect(page.results).toHaveLength(searchResultsMax);
			expect(page.capped).toBe(false);
		});

		it(`refuses a cap under 1 or over ${searchRowsMax} rows, as the server's flag does`, () => {
			for (const cap of [0, searchRowsMax + 1, 1.5, Number.NaN]) {
				expect(() => emptyApi(cap)).toThrow('out of range');
			}
			expect(() => emptyApi(1)).not.toThrow();
		});

		it('counts the rows a short word beside a common one does not match', async () => {
			// Each pass reads all three comments, which "q" then fails.
			const whole = emptyApi(6);
			const capped = emptyApi(5);
			for (const api of [whole, capped]) {
				for (let count = 0; count < 3; count++) {
					await api.addComment(await addTicket(api, 'Report'), 'A comment');
				}
			}
			expect(await whole.searchTickets('comment q')).toEqual({ results: [], capped: false });
			expect(await capped.searchTickets('comment q')).toEqual({ results: [], capped: true });
		});
	});
});
