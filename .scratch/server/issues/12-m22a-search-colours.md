# M22a: search and ticket colours

Type: task
Labels: wayfinder:task
Mode: HITL
Status: plan approved by the operator on 26/11/2026, as written, with light tints only. Server items
  1 to 12: work-decisions. Web items 13 to 26: work-web (items 24 and 25 wait for the server items on main). Resolved: items 1 to 28 done, web and server gates passed; the operator signed it off on 02/12/2026 (search bounded by a 100,000-row cap and a 5 s limit).
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-179 (under TL-2), with items M22a.1 to M22a.26 as TL-180 to TL-205 in To do.
  TL-108 (search) and TL-111 (ticket colours) stay under TL-2, as the board
  cannot move a ticket to another parent; each has a comment that points here.
Blocked by: none. It runs beside M22 (the operator, 26/11/2026).

## Goal

Two features the operator asked for on the board:

- **Search (TL-108).** A "Search" button in the header of every view, and
  Cmd+K or Ctrl+K, open a search dialog. Typing finds text across the whole
  board: ticket names, IDs, descriptions and comments. Part words match, and a
  word with one letter wrong or missing still finds the text. Each result
  shows the ticket's name, its ID, its stage and where the match is (name,
  ID, description or comment, with the matched words marked). Up and Down
  choose a result; Enter or a click opens the ticket. A comment match opens
  the ticket with its comments sidebar on that comment.
- **Ticket colours (TL-111).** The operator gives a ticket one of six colours,
  or none, in the ticket's details panel. A coloured ticket's whole card is
  tinted: the tint is its background, with a 1px border one shade darker so it
  stays apart from the grey column. Agents set it through MCP.

The proposal is in `.scratch/web/mockups/Search-and-colours.html`: artboard A
(search as a dialog, chosen by the operator on 26/11/2026), artboard B (search
in the right sidebar, not chosen), artboard C (the tinted cards and the colour
row) and artboard D (the six tints and None, light and dark, each with a
decision line, a selected, a hovered, an overdue and a carried card).

### The tints (checked 26/11/2026)

| Colour | Light tint, border | Dark tint, border |
|---|---|---|
| None | `#ffffff`, none (as today) | `#161b22`, `#30363d` |
| Red | `#ffebe9`, `#ffcecb` | `#3a1d21`, `#6e2b30` |
| Orange | `#fff0e0`, `#ffd1ac` | `#3a2414`, `#6b3c1c` |
| Yellow | `#fff8c5`, `#eed888` | `#33290d`, `#5c4a12` |
| Green | `#dafbe1`, `#aceebb` | `#15301f`, `#22543a` |
| Blue | `#ddf4ff`, `#b6e3ff` | `#122a40`, `#1f4a70` |
| Purple | `#f5ecff`, `#e0cffc` | `#2b1f40`, `#4b3473` |

On every tint (WCAG 2.2, 1.4.3 and 1.4.11):
- card text (`#1f2328`; dark `#e6edf3`): light 13.8 to 15.8, dark 12.1 to 14.6, so 4.5:1 or more;
- the ID and "done" text (`--text-muted`; dark `#9198a1`): light 5.3 to 6.1, dark 4.9 to 5.9, so 4.5:1 or more;
- the red "Overdue" label (`--danger`, text): 4.67 or more, so 4.5:1 or more;
- the four stage colours in the progress bar, the selection outline, the
  overdue border and the decision line's border: 3:1 or more each.

The states on a tinted card:
- **Decision line:** keeps its own orange pill (border, background and text),
  so it reads the same on every tint.
- **Selected:** the blue outline inside the card, as today.
- **Hovered:** the edit and remove buttons show; the strip behind them takes
  the card's tint (today it is white).
- **Overdue:** the red border replaces the tint's border.
- **Carried:** the card keeps its tint, with today's shadow and tilt.

Contrast is checked by a unit test from the values themselves (item 14), so a
changed value cannot drop below its ratio unseen.

Done when:
- `zig build test` passes, with tests for migrations 7 and 8, the search index
  kept in the same transaction as each change, the search rules (part words,
  one wrong letter, IDs, best first, the limits at the edge and one past it),
  the colour change and its refusals, and the query-plan test (search uses the
  index; no full scans).
- `npm run check` and `npm test` pass, with the contract suite run against the
  fake and the real binary.
- A browser check against the real binary and a real build passes in Zen and
  Chromium (`.scratch/web/checks/search.mjs`).
- The bench measures search at full size and the write cost the index adds to
  each change (the extra time is recorded on the ticket; see Risks).
- The gate is passed: server items get `mr-review`, `STYLE.md` and
  `TIGER_STYLE.md`; web items get `mr-review` and `WEB_STYLE.md`, each in a
  separate subagent. M22a is resolved only after the operator signs it off.

## The shapes

```
TicketColour = "red" | "orange" | "yellow" | "green" | "blue" | "purple"
Ticket, added: colour: TicketColour | null
TicketCard, added: colour: TicketColour | null

SearchResult: {
  ticketId: "TL-162", ticketName: "M21.17d: close store on stop", column: "in_progress",
  match: { in: "name", marks }                      (marks in ticketName)
       | { in: "id", marks }                        (marks in ticketId)
       | { in: "description", text, marks }         (text: a snippet)
       | { in: "comment", text, marks, commentId: "C-412", at: "…" }
}
marks: [start, end][]   (one or more, always, a fuzzy match included: it marks the parts
                         that matched; offsets into the marked text, [start, end), in
                         order, not overlapping, one may end where the next starts; changed in M22a.13 so a name or ID match is
                         marked too, as the mockup shows)
```

The unit of a mark's offsets, a snippet's length and the query's length is
the Unicode code point: the "character" every other limit in `types.ts` uses
(`charCount`), which the Zig server already counts for names and texts. Not
UTF-8 bytes (the server's strings) and not UTF-16 code units (a JS string's
index): the page turns code points into string positions itself (`[...text]`).
A mark never splits a code point.

```
SearchPage: { results: SearchResult[], capped: boolean }
                                                   (at most 50, best first; one result per ticket;
                                                    capped: the search stopped at rule 9's cap, M22a.27)
```

Limits (`types.ts` and `board.limits`): a query is 3 to 100 characters after
the trim. A query under 3 characters is answered with no results (not an
error): the dialog shows nothing under its box (it said "Type 3 or more
characters" until TL-263 took the hint out). Over 100 is `too_long`.
A snippet is at most 160 characters.

### The search rules (the fake and the server both follow them)

Rules 1 to 3 as amended on 26/11/2026 (comms decided; the operator may change
it): a wrong letter from 6 characters, not 5; no results for a query with no
word of 3 or more; the Unicode version of the lower-case table.

1. **The query.** Trimmed as a name is. Over 100 characters: `too_long`.
   Under 3: no results. Otherwise it is split into words at runs of ASCII
   space, tab, carriage return and line feed. A query with no word of 3 or
   more characters (such as "a b c") gives no results: the index finds text by
   three characters at a time. A shorter word beside a word of 3 or more is
   still checked. A word that holds U+0000 does not count as a word of 3 or
   more (U+0000 ends an FTS5 query's text, so the index cannot look it up), but
   it must still match (decided 26/11/2026 in item 7's review).
2. **Case.** Each code point is compared in its simple lower case (Unicode's
   one-code-point mapping; a code point with none stays as it is). "É"
   matches "é", and "İ" matches "i". The fake takes the first code point of
   JavaScript's `toLowerCase` of each code point, which gives the same. The server
   holds a table of Unicode 16.0's one-code-point lower cases, generated from
   its `UnicodeData.txt`.
3. **A word matches a text** where the text holds the word as a part word.
   A word of 6 or more characters also matches where the text holds it with
   one character different (same length). A word of 5 or more characters also
   matches where the text holds it with one character more (the word is
   missing that character). The match is the run of the text that matched.
   An exact match anywhere in the text wins; else the fuzzy match with the
   earliest start, and at the same start a wrong character (same length)
   before a missing one (one longer).
   (A wrong letter in the middle of a 5-character word leaves none of its
   trigrams, so finding it would read every row.)
4. **A field matches** when every word of the query matches in it. Its marks
   are each word's first match, in order, with overlapping marks joined
   (touching marks stay apart).
5. **The fields of a ticket,** in this order: its name, its ID, its
   description, then its own comments, newest first (not its sub-tickets'
   comments: each ticket is a result of its own).
6. **A ticket's best match** is its first field that matches with every word
   matching exactly (rule 3, first sentence); if none, its first field that
   matches at all. A ticket with no matching field is not a result.
7. **The order of results:** exact matches before fuzzy ones; then by field
   (name, ID, description, comment); then by ticket number, highest (newest)
   first. At most 50.
8. **A snippet** (description and comment matches) is the whole text when it
   has 160 characters or fewer. Otherwise it is the 160 characters starting
   40 before the first mark (from the start if that is less than 40 in, and
   ending at the text's end if that is less than 160 after), with the marks
   that start inside it, each cut at its end. No "…" is added.
9. **The cap** (the operator, 01/12/2026, from the server gate; M22a.27). A
   search reads at most 100,000 rows of the index, over both passes. Every
   row the index proposes counts, a row of a ticket already among the
   results too. When the index has one more row to give past the cap, the
   search stops there and answers with the results it has, with `capped:
   true`; else `capped` is false. The index gives the newest rows first, so
   a capped search can miss only older matches. The cap bounds the rows the
   search reads, not FTS5's own work inside a step (measured in item 27:
   the slowest searches still take 11 to 21 s under load). The
   page shows a capped answer as one quiet line under the results: "Showing
   the newest matches only".
10. **The time limit** (the operator, 01/12/2026, after item 27's
   measurement; M22a.28). A search also stops once it has run 5 s, inside
   FTS5's own work too, and answers with the results it has by then, with
   `capped: true`, as at the cap. The bench's client waits 10 s, as does
   the server's socket timeout (the page waits until an answer comes), so a
   stopped search still answers well inside that. Which results a search
   gives by its time limit depends on the machine's load; the cap (rule 9)
   does not.

Routes and tools:

| Method and path | `Api` method | Body or query | Answer | MCP tool |
|---|---|---|---|---|
| `PUT /api/tickets/{id}/colour` | `setColour` | `{ colour }` (a colour or null) | `Ticket` | `set_ticket_colour` |
| `GET /api/search?q=` | `searchTickets` | | `SearchPage` | `search_tickets` |

New refusal code: `bad_colour` (422), after `bad_answer`, by the existing
order rule (a request's rules before the state of what is changed).

## Seams with the server and M22

- **Server half (work-decisions, decided 26/11/2026).** Items 1 to 12 below are server work. They
  follow the design's "Room to grow" steps (section 9), whose example is this
  search. The web items that need the real binary (24 and 25) wait for them;
  the others run on the fake from the start.
- **FTS5.** The vendored SQLite is built without FTS5 today
  (`vendor/sqlite/build.zig` sets no `SQLITE_ENABLE_FTS5`). Item 1 adds the
  flag. FTS5 is part of the SQLite amalgamation already vendored, so this is
  not a new dependency.
- **The fuzzy rule.** The FTS5 `trigram` tokenizer matches part words and is
  case-insensitive, but it does not forgive a wrong letter. Item 7 adds that:
  each word of the query matches as a part word, or by its trigrams when the
  part-word match finds nothing. work-decisions picks the exact SQL; the tests
  in item 7 fix the behaviour.
- **M22 (live updates).** Neither feature needs a new event kind: both changes
  send `changed`, as every change does. Search results are not live: they are
  read again at the next keystroke. If M22 changes the events, the colour
  change follows whatever the other ticket changes do.
- **The details panel and the card** (web) are M19 and M21b code; the colour
  row and the tint change them in place.
- **Migration numbers.** M22 may add a migration too. Whoever commits first
  takes 7; the other renumbers (the operator, 26/11/2026). Items 3 and 5 say
  7 and 8 for now.

## Plan

Every item gets its reviews (server: `mr-review`, `STYLE.md`, `TIGER_STYLE.md`;
web: `mr-review`, `WEB_STYLE.md`), each in a separate subagent, its findings
applied and its own commit (`M22a.1: FTS5 in SQLite`, and so on).

Server (work-decisions):

- [ ] 1. **FTS5 in SQLite.** `-DSQLITE_ENABLE_FTS5` in `vendor/sqlite/build.zig`.
  Test: `sqlite_compileoption_used('ENABLE_FTS5')` is 1.
- [ ] 2. **Colour and search limits.** `board.limits`: the query's 3 and 100,
  the 50 results, the 160-character snippet; `board.Colour` as an enum of the
  six; `BadColour` in `board.refusal.order`. Tests: the codes match
  `types.ts`'s `ApiErrorCode`; each colour's name round-trips.
- [ ] 3. **Migration 7: colour.** `ticket.colour` (nullable integer with a
  CHECK of 0 to 5). Tests: a new file; a file at version 6 with tickets; the
  schema snapshot.
- [ ] 4. **`store.tickets.set_colour`.** Checks in the error order, sets or
  clears the colour in one transaction; the level reads and `getTicket` give
  it. Tests: set, change, clear, `NotFound`, `BadColour`.
- [ ] 5. **Migration 8: the search index.** An FTS5 table `ticket_search`
  (tokenizer `trigram`) over ticket names, IDs, descriptions and comments,
  filled from the existing rows. One row per ticket (its name, ID and
  description; rowid = the ticket's number) and one row per comment (rowid =
  ticket number × 2^27 + comment number), so reading rowids highest first
  gives rule 7's ticket order and rule 5's newest comment first. Bounds,
  asserted at compile time: ticket and comment numbers are at most
  `generated_number_max` (99,999,999), under 2^27 (134,217,728), so a comment's
  rowid is under 2^54, inside SQLite's signed 64-bit rowid, and above every
  ticket row's rowid. Tests: a new file; a file at version 7 with
  tickets and comments is indexed; the schema snapshot.
- [ ] 6. **The index kept in each change.** Create, rename, describe, remove a
  ticket, add and remove a comment each update `ticket_search` in the same
  transaction (triggers, per the design). Tests: each change, then a search
  that finds or no longer finds the text.
- [ ] 7. **`store.search`.** The query cleaned (trim, limit, FTS5 syntax
  quoted so no query is an FTS5 error), the best 50 tickets, best first, one
  result per ticket (its best match), with the snippet and its marks. Tests:
  a part word; one wrong letter in a word of 6 characters (and not in one of
  5); one missing letter in a word of 5; a query of only short words; marks in code points after "é" and "🙂"; a ticket ID; name before description before comment on equal
  scores; 2, 3, 100 and 101 characters; quotes and FTS5 operators in the
  query; a removed ticket's text not found.
- [ ] 8. **Query-plan test.** Search reads `ticket_search` through its index,
  with no full scan of `ticket` or `comment`.
- [ ] 9. **Routes.** `PUT /api/tickets/{id}/colour` and `GET /api/search?q=`,
  one row each in the route table. Tests: each success and refusal.
- [ ] 10. **MCP tools.** `set_ticket_colour` and `search_tickets`, with their
  contract cases (a success and a refusal each).
- [ ] 11. **Bench.** Search at full size (p99 recorded) and the write time
  each change kind adds with the index (before and after, recorded on the
  ticket).
- [ ] 12. **Server docs.** `design.md` sections 4, 6 and 7 and `server/MILESTONES.md`.

Web (work-web):

Order (decided 26/11/2026, no change in scope): `npm test` runs the contract
suite against the real server binary, so the `colour` field on `Ticket` and
`TicketCard` waits for server items 3 and 4 on main. The web items that do
not change the Ticket shape come first: 13 (without the field), 14, 16, the
search half of 17, 20, 21, 22 and 23. Then the field, 15, 18, 19 and the
colour half of 17.

- [ ] 13. **Types.** `TicketColour` and `ticketColours`; `colour` on `Ticket`
  and `TicketCard`; `SearchResult`, `Mark`, `SearchMatch`, `SearchPage`; the limits;
  `bad_colour` in `apiErrorCodes`. Tests: the type guards on valid, invalid
  and boundary values.
- [ ] 14. **Tint values.** `ticketTints: Record<TicketColour, { tint, border }>`
  beside `stageColours` in `stages.ts`, as the stage colours are kept: one
  place holds the light values of "The tints". Test: on each tint, card text
  and `--text-muted` reach 4.5:1, and the four stage colours, the selection
  blue, the danger red and the decision line's orange reach 3:1, computed
  from the values (a small WCAG contrast helper in the test).
- [ ] 15. **Fake: colour.** `setColour` in `api.ts` and `fake-api.ts`, and
  the colour on the level reads. Tests: set, change, clear, the refusals in
  order.
- [ ] 16. **Fake: search.** `searchTickets` in `api.ts` and `fake-api.ts`,
  with the same rules as item 7. Tests: as item 7's, on the fake.
- [ ] 17. **HTTP: colour and search.** `http-api.ts`'s `setColour` and
  `searchTickets`. Tests: the request each sends; the answers read and
  checked.
- [ ] 18. **The card's tint.** `TicketCard` takes its background and border
  from the ticket's colour (item 14's values); a card with no colour is as
  today. The hover strip behind the edit and remove buttons takes the card's
  background, not white. Overdue keeps the red border. Tests: each colour's
  background and border; none for null; overdue on a tinted card.
- [ ] 19. **The colour row.** `ColourPicker.svelte` in the details panel: a
  radio group of None and the six, named by colour for a screen reader, with
  arrow keys as a radio group has. A pick calls `setColour`; the server's
  answer wins; a refusal is shown as the other edits show it. Tests: pick,
  clear, keyboard, a refusal, focus kept.
- [ ] 20. **The search dialog.** `SearchDialog.svelte`: a modal dialog with
  the query box and the results as a list box (`aria-activedescendant`), each
  result's name, ID, stage (by `columnTitles` in `types.ts`) and match with its marks.
  Under 3 characters: nothing (TL-263; was "Type 3 or more
  characters"); no results: "Nothing found"; a failed read: the page's plain-words message (WEB_STYLE 4.2).
  Reads go through one-under-way, one-queued, so the last keystroke's results
  always land last. Tests: each state; the queue; Up, Down, Enter and Escape.
- [ ] 21. **Search button and Cmd+K.** An icon-only Search button in the
  header of every view (top level and ticket), the shared `HeaderButton`
  that Decisions and Comments use (TL-207), its label and tip "Search (⌘K)"
  on a Mac or "Search (Ctrl+K)" elsewhere. Cmd+K on a Mac, Ctrl+K
  elsewhere, opens the search, but not in a text field outside it, nor with
  Shift or Alt. Escape or a press outside closes the dialog, and focus goes
  back to what had it, or to the Search button. Escape in the search does
  not also close a sidebar under it. Tests: open by button and by key on
  both platforms, keys ignored in a field, close, focus back, a sidebar left
  open.
- [ ] 22. **Open a result.** A ticket, ID, name or description match opens
  the ticket. A comment match opens the ticket with its comments sidebar and
  reads pages until that comment is in, then scrolls to it and marks it for
  2 seconds. A ticket removed since the search: "That ticket is gone", and the
  dialog stays. Tests: each kind; a comment on a later page; a gone ticket.
- [ ] 23. **Phone.** The dialog fills the screen under 700px (the button is
  already an icon). Test: in the browser check (item 25).
- [ ] 24. **Contract cases.** Colour and search cases in
  `api-contract.test.ts`, run against the fake and (once items 1 to 10 are on
  main) the real binary. One case has non-ASCII text before the match in a
  name, a description and a comment (an accented letter, "é", and an emoji
  outside the BMP, "🙂"), and checks the marks' offsets in code points.
- [ ] 25. **Browser check.** `.scratch/web/checks/search.mjs` on the real
  binary in Chromium and Zen: search by part word, typo, ID and comment; open
  each; set and clear a colour; a second window sees the colour through
  `changed`; 1440×900 and 390×844 screenshots beside the mockup.
- [ ] 26. **Web docs and gate.** `web/MILESTONES.md`, the README where it
  names features, and the web gate.

Added after the server gate (the operator, 01/12/2026), board TL-274:

- [ ] 27. **The search row cap (rule 9).** One commit, `M22a.27: cap the
  rows a search reads`, then one for its reviews. Steps, test first:
  - a. `board.limits.search_row_count_max` (100,000) with its reason, and
    `searchRowsMax` beside the other limits in `types.ts`.
  - b. `store.search.search` takes the cap; `Page` counts the rows read over
    both passes and says `capped`. Tests (cap made small): two matching
    tickets read 4 rows (2 a pass), so a cap of 4 is not capped and a cap of
    3 is, with the same results; of five, a cap of 4 gives the 4 newest,
    capped; a page that fills before the cap is not capped.
  - c. `answer.search_page` writes `capped`. Test: the route's body.
  - d. The test seam: `--search-rows <1 to 100,000>` on the binary (default
    the cap), kept on `Site` and passed by the search route and by
    `search_tickets` (through `McpCall`). Tests: the flag's parse and
    bounds; the route and the tool with a small cap.
  - e. `search_tickets`'s description says when `capped` is true.
  - f. `SearchPage.capped` in `types.ts`, checked by `isSearchPage`. Tests:
    the guard with and without it.
  - g. The fake reads rows as the server does (by pass, by field, newest
    first, each row the index would propose) and stops at its cap, a
    parameter of `createFakeApi` (default `searchRowsMax`). Tests: as b.
  - h. Contract cases on the fake and the server, each started with a small
    cap (`ContractTarget.start`'s option; `--search-rows` for the server).
  - i. `SearchDialog`: "Showing the newest matches only" under the results
    when `capped`. Tests: shown when capped, with and without results;
    absent when not.
  - j. `search.mjs`: a step on a server started with a small cap that shows
    the line.
  - k. Docs: design section 6 (and 4's search notes), the web CHANGELOG,
    `web/MILESTONES.md`'s search limits line.
  - Measure: the gate's slow searches and two normal ones over HTTP on a
    clone of the full board, before and after (port 4209).
- [ ] 28. **The search time limit (rule 10).** Board TL-297. One commit,
  `M22a.28: a time limit on a search`, then one for its reviews. Steps, test
  first:
  - a. `sqlite`: `error.Interrupt` for `SQLITE_INTERRUPT`, and
    `Database.progress_handler_set` and `progress_handler_clear`. Tests: a
    handler that says stop interrupts a statement (that it reaches FTS5's
    own reads was measured for item 28); the
    connection runs a statement after it; a cleared handler is not called.
  - b. `board.limits.search_ms_max` (5,000) with its reason (the
    client waits 10 s).
  - c. `store.search.Limits` (the row cap and the time limit) in place of
    the row cap alone; `search` takes it and `io`, sets a progress handler
    with the search's deadline for its read, and clears it before the read
    ends. An interrupt stops the search with `capped`, keeping the results
    found. Tests (deterministic: a limit of 0 ms stops at the handler's
    first check): capped with the results so far; the reader answers a
    search with no limit after it; the handler is cleared after a search,
    an interrupted one too; no limit hit is not capped.
  - d. The test seam: `--search-milliseconds <0 to 5,000>` on the binary
    (default the limit), kept with the row cap in `Site` as
    `store.search.Limits`; `McpCall` borrows the `Site` (decided in the
    reviews: its limits and its io go together). Tests: the flag's parse and bounds; the route and
    `search_tickets` with a limit of 0.
  - e. `search_tickets`'s description names the time limit.
  - f. Docs: rule 10, design sections 3, 6 and 7, the web CHANGELOG (the
    flag's line now has a second cause), `server/BRIEF.md`'s flags.
  - The web does not change: the fake never runs long, and `capped` already
    shows the line. `search.mjs` must still pass.
  - Measure: "commentary", "comment q" and "TL-100000" on a clone of the
    full board, before and after (port 4209).

## Decided (the operator may change any of them)

- **A fixed palette of six, not any colour.** A free colour can drop card
  text below 4.5:1 or hide the stage colours; six checked tints keep every
  ratio (see "The tints") and let an agent set one by name.
- **The whole card tinted** (the operator, 26/11/2026, in place of the
  proposed 4px edge).
- **No inheritance.** A sub-ticket has its own colour or none. Inheriting
  would colour whole levels and lose the point (one ticket stands out).
- **MCP gets both tools.** The design's rule: every change and read has a
  tool (section 9, step 4).
- **The 50 best results, not pages.** TL-108 says "results come in pages". A
  search is for jumping to one ticket; best-first ranking puts it near the top,
  and a cursor over a ranked result is costly in FTS5. If the operator wants
  more, a "More" button can come later.
- **Search results are not live.** They are read again at each keystroke; a
  change while the dialog is open shows at the next keystroke.
- **3 characters minimum.** The trigram index cannot answer fewer without a
  full scan.

- **Search as a dialog over the page** (the operator, 26/11/2026, artboard A).

- **Light tints only** (the operator, 26/11/2026, with the plan's approval).
- **The Search button is an icon, as Decisions and Comments are** (the
  operator's TL-207 rule, 26/11/2026: one header-button component, all one
  size), with the keys in its tip, not the mockup's "Search ⌘K" words.
- **Focus goes back to what had it before the search,** not always to the
  Search button: Cmd+K from a card returns to the card.
- **Escape in the search is marked used,** so a sidebar under the search
  stays open; and a press in an open dialog is not a press outside a
  sidebar.
- **Shift or Alt with K does not open the search** (Ctrl+Shift+K is a
  browser's console in Firefox).
- **Cmd+K is ignored in a text field outside the search, and on a Mac only
  Cmd+K opens it** (the operator, 26/11/2026). Opening the modal search from
  a field would move focus out of it, and the new-ticket line, the name
  editor and the description save on leaving; on a Mac, Ctrl+K in a field is
  the system's "delete to end of line". Elsewhere Ctrl+K opens it.

## Real decisions for the operator (answered)

1. **Dark mode.** Answered 26/11/2026: light tints only. The board has no dark mode today: every colour in the page
   is a light one. The dark tints are chosen and checked (artboard D and "The
   tints"), but recommended: ship the light tints only, and put the dark
   values in when a dark mode is built. Building dark tints now would be code
   no screen shows (WEB_STYLE 1.4, YAGNI). The other option is to add a dark
   mode for the whole page to M22a, which is about every component's colours
   and out of this milestone's scope.

## Risks

- **Index size and write time at full size.** The full-size board holds
  1,000,000 tickets and 10,000,000 comments. A trigram index is about 3 times
  the text it indexes, and each change now writes the index too. Item 11
  measures both. TL-163 (write less per change) and TL-166 (stalls) are open
  already; if the bench shows the index costs too much, the operator decides
  between a smaller index (names and descriptions only) and the cost.

## Web item reviews

- **M22a.13** (`8f7e511`, was `504d4c2` before a rebase). mr-review: the plan's old match shape (updated on
  main, `dc21aeb`, `4055bb7`, `30290b9`: every match has a mark, offsets in
  code points); the `too_long` message no longer names searches (the box's
  `maxlength` stops at 100); tests for touching marks and a comment match
  without its ID or time; one comment reworded. code-style: one `isColumn`
  guard for both column checks; `start`/`end` names in `isMarks`; limits
  from their constants in tests; test names. WEB_STYLE: neutral fixture text
  (6.3); test names and one comment (7.1, 6.2).
- **M22a.14** (`ff211c2`, was `c3ad829`). mr-review: the "Overdue" label
  is text in the danger red, so the test checks it at 4.5:1, not 3:1 (it
  reaches 4.67). code-style and WEB_STYLE: the test copied five page colours
  as literals (Web 2.1); the shared colours moved from `+layout.svelte`'s
  `:root` to `colours.ts`, passed down as the same custom properties, so the
  test reads the page's values; helpers after their users; full-sentence
  comments; a test name.
- **M22a.16, with the search half of 17** (`055d9fd`, was `3d0a293`). mr-review: the tie
  between a wrong and a missing character at one start (rule 3 now says it,
  `7a2f365`, and work-decisions has it); tests for rule 6's fallback, a
  snippet with "é" and "🙂", the ID rank, quotes and operators read as text,
  and a 100-character query that finds; the three shared numbers moved to
  `types.ts`; a lone surrogate sent as U+FFFD; `searchTickets` after
  `reopen` in all three files. code-style: names with the qualifier last,
  early returns, a loop with its checks hoisted, a ticket number that cannot
  be missing fails fast, import order. WEB_STYLE: no reference to the plan
  in a comment (6.3); a test at the snippet's 160 and 161 (7.1).
- **M22a.20** (`27d4e0f`, was `c3e8ced`). mr-review: the chosen result scrolls into view;
  a press on a result keeps focus in the box; a status line, always
  mounted, says the hint, the count or "Nothing found" to a screen reader;
  a `<label>` for the box (Web 5.1); a browser close reaches the owner; a
  text selection let go outside is not a press outside; a note on
  `maxlength`. code-style: a fault is reported even when a newer search
  hides it (with a test); `failureMessage` takes the text for other
  failures, so one function does that job; the test stub gives focus as a
  browser does, so the dialog keeps no box reference. WEB_STYLE: the
  failure uses `Problem` (1.2); no unused `close` stub (1.4); marks found by
  role (7.2); `isPageFault` decides what is reported.
- **M22a.21** (`580db65`). Two review rounds. Round 1 mr-review: Escape in
  the search also closed a sidebar under it (now marked used, with a test);
  Cmd+K in a text field (the operator chose to ignore it there, and Cmd only
  on a Mac); the `sidebarOpeners` comment; Shift and Alt with K. Round 1
  code-style and WEB_STYLE: `controlsId` in place of `sidebarId` (done in
  TL-207's `HeaderButton`), full-sentence comments. Round 2 code-style: one
  `fieldSelector` for the search keys, the sidebars' Escape and the board's;
  the search's own ID in `opensSearch`; comments on `onCancel`,
  `focusOpener` and `HeaderButton`; one `afterEach`. Round 2 mr-review: the
  plan's items 21 and 23 and the decisions (`6165ab9`). Round 2 WEB_STYLE:
  nothing.
- **M22a.22** (`13cd1e5`). mr-review: the scroll to the marked comment
  waits for the update, so the list keeping its place as an older page goes
  in does not undo it (to prove in the browser check, item 25: jsdom cannot
  lay out); a result that comes back after the search closed opens nothing
  (a session count, with a test); the ticket already open gives focus to
  the Search button; a new result drops the sought comment; the mark
  scrolls once and fades out. Decided: the existence check reads the level
  twice (the `Api` has no lighter ticket read; the plan asks the dialog to
  stay open on a gone ticket); the gone ticket shows the shared refusal
  words, "That ticket, comment or decision is no longer on the board."
  (Web 4.2), not the plan's "That ticket is gone". code-style: the sought
  comment carries its ticket, and the mark is derived, not set in an
  effect; one `openComments` for the button and the search. WEB_STYLE: the
  mark colour once, as `--mark`; no test reaches into the structure; tests
  for a gone comment, the mark's two seconds, an ID and a description
  match.
- **M22a.23** (`17a9e73`). mr-review: two close buttons for one job
  (the sidebar's × and a "Close" text button); now one `CloseButton`,
  shared (the operator's rule); `width: 100%` in place of `100vw`, so a
  scrollbar does not cover the button. code-style: the check script's one
  selector, a named box, the swallowed-error comment. WEB_STYLE: nothing.
  `search.mjs` passes in Chromium and Zen at 390 and 1440 px; the sidebar
  check still passes in both.
- **M22a.15, with the colour half of 17** (`5fbf788`). mr-review: the
  fake's refusal order matches the server's `set_colour` (`invalid_id`,
  `not_found`, `bad_colour`); a test that a refusal keeps the old colour.
  code-style: the type check uses `requireString`, as `createTicket` does
  for a value that may be null. WEB_STYLE: nothing. The contract cases are
  item 24.
- **M22a.18** (`82157d9`). mr-review: every state the plan lists checked
  (the decision pill, the selection outline, the hover strip takes the
  tint, the overdue red border wins, the carried card is a TicketCard and
  keeps its tint); the trash icon's hover square was the red tint itself,
  so it was lost on a red card: now the red border shade (decided: a small
  look change on other cards, the icon still turns red). code-style and
  WEB_STYLE: one name for the pair (`shades`) and `--card-border`, no
  `?? null`, a test named for what it checks. Real-browser screenshot of the
  six tints and none, with an overdue card and a decision line, in Chromium.
- **Rebased twice onto main** (TL-207's header fix, then main at
  `f4b0c21`): the branch commits are now, by item: 13 `9839a6c`, 14
  `0b7ac71`, 16 `2fec220`, 20 `fe1119e`, 21 `d18e516`, 22 `c446c48`, 23
  `7600c92`, 15 `5a4b656`, 18 `82157d9`.
- **M22a.19** (`991e9df`). mr-review: tests that focus stays on the
  choice and that the board's answer wins (a fake that answers Blue to
  Red); forced colours (high contrast) get a thick border on the checked
  swatch and a text-coloured line on None; the row moved under the name,
  as artboard C has it. Decided: the arrow keys move the check one colour at
  a time, so one change is under way and only the last one chosen is sent
  after it (the server answers on several threads, so answers could land
  out of order). The arrow keys themselves go into the browser check (item
  25): jsdom does not move radios. code-style: the checked choice is one
  writable `$derived`, not a DOM loop; None's line centred with `calc`;
  one `{@const}` for the shades. WEB_STYLE: a test name.
- **M22a.16 follow-up** (`4fa0535`): a query word with U+0000 does not
  count as one the index can find (work-decisions, for item 7); reviewed at
  the gate.
- **Taken over on 01/12/2026** by a new session, from item 24's uncommitted
  start. Rebased onto main at `d579b15` (M22, M22a items 9 and 10, UI audit
  2's V3, V5, V6, V7 and V11). Conflicts in item 21 only: V3's rename of
  `sidebar-keys.ts` to `overlay-keys.ts` (imports moved, both comments
  merged, `fieldSelector` kept), and V3's shared `closeOnPressOutside`, which
  now holds item 21's "a press in an open dialog is the dialog's own" rule,
  so the trail's hidden-steps list keeps it too (else a press on a search
  result with that list open would drop the click). The branch commits are
  now, by item: 13 `6b00861`, 14 `403b944`, 16 `a55ad93`, 20 `74c915c`, 21
  `3411899`, 22 `388d0d3`, 23 `63ff4eb`, 15 `ca31f32`, 18 `110c3a5`, 16
  follow-up `1044970`, 19 `daf7fcf`, 26 (docs) `be59f62`.
- **M22a.24** (`d273166`). mr-review: the removed-ticket case could not
  fail (now "walrus" and its comment's "narwhal", after a reload too); the
  malformed `setColour` cases moved into "malformed requests" with an
  unknown ID and an ID that is not text; the 50 results are the newest 50
  (`TL-51` to `TL-2`); the query limit in code points ("🙂" × 100 taken, ×
  101 `too_long`, through the URL) and after the trim; cases for rules 3 to
  6 and 8 on both targets (every word in one field, joined and touching
  marks, the fuzzy tie breaks, the newest comment, a sub-ticket's comment,
  the best field, a name before an ID, the snippet's edges, a cut mark,
  emoji in a snippet) and the NUL word; "É" folded to "é". Decided: no
  contract case for a query that is not text: no typed caller can send one,
  and `http-api.ts` fails on it before a request. Deferred to the gate
  (server, unverified): the search target's budget in `limits.zig` does not
  count spaces round a query, so 100 four-byte characters with about 270
  spaces round them may be malformed on the server and not on the fake.
  WEB_STYLE: the limits from their constants in names and values (2.1); the
  snippet at exactly 160 and with a mark near the start (7.1).
- **M22a.25** (`db39dac`). `search.mjs` passes in Chromium and Zen at 390
  and 1440 px on the real binary and a real build (run with its own server
  port, `CHECK_PORT`, and a private copy of `browser.mjs` on its own
  debugging ports). It proves item 22's scroll: the comments list overflows,
  is not at its newest end, and holds the marked comment in sight after the
  older page is read. The second window waits for a rename from another
  client first, so its stream is open and the colour comes through
  `changed`. mr-review: that wait; the mockup's artboards A and C shot
  beside the page's; the scroll proof; the seed's page-size dependency
  named, and more than 50 comments loaded; "its mark goes again" (the two
  seconds are a unit test); `refuseOperatorBoard`; targets scrolled into
  sight before a click, and the Colour row's own legend; waits that end the
  check when they fail. WEB_STYLE: `bounds`, not `rect` (6.1); comments as
  sentences (6.2); `call` as the folder's other checks name it. Kept:
  `CHECK_PORT` (1.4 flagged it), as workers run checks side by side now.
  Compared by eye with the mockup: the search matches artboard A, with the
  decided icon button and no quotes or "…" round a snippet (rule 8); the
  mockup's line under a name match ("Name · Kanban › M21b") is not built,
  as item 20 did not ask for it. The tints match artboard C. Item 19's
  arrow keys and the search's Down and Enter were checked once with real
  keys in both browsers (Right from None picks Red, then Orange, focus
  stays on the checked choice, Left twice back to None; Down then Enter
  opens the second result), through a private copy of the uncommitted
  `page.key` in the main checkout's `browser.mjs`; `search.mjs` cannot use
  it until that change is committed. Seen at the gate: on a phone the
  search box shows the browser's own clear button (Chromium's blue ×)
  beside the Close ×.
- **M22a.26** (docs: `be59f62` and the commit after `db39dac`). The web
  README names search and colours. mr-review: the trash icon's darker hover
  square in Changed (item 18); the `Api` changes and the search limits in
  the changelog; the search limits in `MILESTONES.md`'s limits list; Search
  among the header's buttons; how the search closes; "a word of 3 or more
  characters" in place of "from 3 characters". WEB_STYLE: nothing (its
  rules cover code, not docs). The web gate is the caller's, once server
  items 11 and 12 are on main.
- **Rebased again onto main at `5892659`** (UI2.V10 and V5): one
  conflict, `Board.svelte`'s imports (both kept); `npm run check`, `npm
  test` and `search.mjs` in both browsers pass again. On main by
  fast-forward; the commits are now, by item: 13 `de40adb`, 14
  `40524b3`, 16 `78b0b83`, 20 `d5e3087`, 21 `44889ef`, 22
  `e5b927b`, 23 `f281672`, 15 `557dae7`, 18 `308ddc1`, 16 follow-up
  `ab81049`, 19 `b52abf0`, 26 (docs) `9f42e8d`, 24 `f5aabc3` (was
  `d273166`), 25 `9337709` (was `db39dac`), 26 `47a7fb8`.

## Web gate

Run on 01/12/2026 in a worktree from main at `9d85ce8`, over the web items
13 to 26. Each round: `mr-review` and a `WEB_STYLE.md` pass, in separate
subagents; `npm run check` and `npm test` after each chunk; `search.mjs` in
Chromium and Zen on its own server (port 4198) with a private copy of
`browser.mjs` (ports 9391 and 9392).

- **Round 1.** WEB_STYLE: the trash hover's `#ffcecb` copied
  `ticketTints.red.border` (2.1): now passed as `--remove-shade`
  (`7944a01`). mr-review: the selection outline and the decision line's
  border were literals, while the tint test checks `pageColours.link` and
  `stageColours.in_progress` (2.1): the card now uses those values
  (`73b6457`); the browser's own clear button beside the Close button on a
  phone: the box is now `type="text"` with `enterkeyhint="search"` and
  `autocomplete="off"` (`3b7f90c`); the colour row's check went back to an
  answered colour while a later choice waited: it now stays on the waiting
  choice, with a test that fails without the fix (`3f34f36`); two stale
  changelog lines (`88f2173`). Decided: "ab cd" shows "Nothing found", not
  the hint (rule 1 allows it; left).
- **Round 2.** WEB_STYLE: the header's Decisions count and button border
  still copied the In progress orange (2.1): the layout passes it once as
  `--waiting` for the card, `HeaderButton` and `DecisionsButton`
  (`0649086`); the colour row's header comment (6.2) and a test for a refused
  last choice in a queue (7.1) (`ccc7cbb`). mr-review: the editor's dashed
  outline comment said 3:1 on a card, but it is 2.65 to 2.82 on the tints
  (comment corrected, the outline kept light by its stated choice); a note
  on `autocomplete`; changelog wrap (`3c0b901`).
- **Round 3.** WEB_STYLE: the card's comment said "the pill" where the
  ticket and `stages.ts` say "the decision line" (6.1) (`963e29f`).
  mr-review: nothing new.
- **Round 4.** mr-review and WEB_STYLE: nothing new.
- **Points left for the gate.** The clear button: fixed (above). The trash
  literal: fixed (above). Item 19's arrow keys: still no committed browser
  check, as `page.key` is uncommitted in the main checkout; a private run
  with it passed in Chromium and Zen after the gate's fixes (Right three
  times from None checks Yellow with focus on it, Left three times back to
  None; Down then Enter in the search opens the second result). The mockup's
  second line under a name match: not built (a scope question for the
  operator). The server's search budget: confirmed on the binary: 100 "🙂"
  after 278 encoded spaces is a 2,048-byte target and answers 200; after 280
  spaces, 2,054 bytes, it answers 400, where the fake trims and answers. The
  page cannot send it (its box stops at 100 UTF-16 units); server code, for
  the server gate.
- **Seen, not M22a.** `Board.svelte.test.ts`'s "scrolls as far in the same
  time at 60 and at 120 frames a second" (UI2.V5) timed out at 5 s twice
  under a loaded machine and passed on rerun, on main's code too.
- `search.mjs` passes in Chromium and Zen at 390 and 1440 px after the last
  fix; `npm run check` 0 errors, 0 warnings; `npm test` 1,296 passed.
- **After the gate: two fixes the operator saw on the live board**
  (01/12/2026, a worktree from main at `0d7b9a7`). Each had `mr-review`
  and a `WEB_STYLE.md` pass in separate subagents.
  - **TL-263, the 3-character hint** (`be0d362`, was `1a871ef` before a rebase onto `e329055`). The operator: the hint
    does not need to be in the UI. Under 3 characters the search now shows
    nothing under its box; the 3-character rule stays. The status line is
    hidden while it is empty, which also removes an empty padded line above
    a failure message. Test first: the dialog test failed on main.
    mr-review: nothing new. WEB_STYLE: nothing.
  - **TL-262, the focus ring cut at the top** (`bc9dbb4`, was `2ef911a`). The dialog's
    `border-radius` with its `overflow: auto` clipped the box's square ring
    at the two top corners. The box now takes the dialog's radius at its
    top corners, from one `--corner` value (0 on a phone). Test first: a
    new `search.mjs` step measures the focused box's ring against each box
    that clips it; it failed on main at 1440 px in Chromium and Zen. A
    headless Zen draws no focus ring, so there it measures the box's edge.
    mr-review: nothing new. WEB_STYLE: nothing (an aside on one-letter
    names in the check's helper, outside WEB_STYLE's scope, was applied).
  - `npm run check` 0 errors, 0 warnings; `npm test` 1,308 passed;
    `search.mjs` 26 checks pass in Chromium and Zen at 390 and 1440 px,
    on its own server (port 4202) with a private copy of `browser.mjs`
    (ports 9401 and 9402). After the rebase onto `e329055`: `npm test`
    1,314 passed, and `search.mjs` passes again in both browsers.

## Server item reviews

Items 9 to 12 were taken over by a new session on 01/12/2026, from the
uncommitted item 9 work, rebased onto main at `903d9cc` (M22 in).

- **M22a.9** (`705411f`). Decided: the request target rises from 1 KiB to
  2 KiB, and a query value may be as long as the target, so a search of 100
  characters of 4 bytes, percent-encoded (1,214 bytes), is read, and any
  longer search that fits a target is `too_long` (422); a target over 2 KiB
  is malformed (400). The page alone sends at most 914 bytes (its box stops
  at 100 UTF-16 units), but the contract is 100 code points, for every
  client. The bench client's write buffer grows to 4 KiB to hold the head.
  mr-review: the colour test's malformed cases now use `tl-1`, so they prove
  400 comes before `invalid_id`; route cases for `POST /api/search`,
  `/api/search/x` and `GET .../colour`; search cases for an empty `q`, a
  padded query, and bad encoding past 100 characters (400 before
  `too_long`); the limit comments say what holds past 2 KiB; the result
  limit named, not "50". Not changed: `search_result` switches on the match
  twice, as the JSON's key order puts `marks` between the two kinds' fields.
  STYLE.md: nothing. TIGER_STYLE: assertions in the answer writers (the
  ticket number, the mark count and each mark's end) and a postcondition in
  each new route; a comment as a sentence; a test comment made exact.
- **M22a.10** (`195f167`). Decided: the search tool's argument is `query`
  (plainer for an agent than the route's `q`); `set_ticket_colour` takes
  `colour` always, null to clear it, as the route's body does; the
  `too_long` sentence names the search's 100 too. mr-review: the schema's
  colour enum and the description's colour words built from `board.Colour`;
  the description says a query is trimmed and needs a word of 3 or more; a
  contract case for a comment match (`text`, `commentId`, `at`); a refusal
  case for "Red". STYLE.md: nothing (its note on literal limits applied).
  TIGER_STYLE: the search description's five numbers built from the
  board's limits; the test's expected sentence from the limit; a paired
  assertion that null clears the colour; one name, `query_long`, for the
  too-long query in both test files. Deferred to the gate: the `too_long`
  sentence names the name, description, comment and search limits, but a
  decision's question, option or note can be too long too, and the
  sentence does not name theirs (before this item; it fits its 128-byte
  buffer at about 103 bytes).
- **M22a.11** (`3236c10`, round 7 fixes `6a4df50`). Seven review rounds.
  Round 1 mr-review: the six search kinds missed the worst case (a word
  whose half is in every name or comment but which matches none reads
  every row that half finds); the search time held the connect; probe G
  merged once a round, not every 4 changes; cold clones; one histogram for
  all kinds. Decided: the worst-case searches ("ticketing", "commentary")
  are timed on the store in probe G, not over HTTP, as at full size one may
  outlast a client's 10 s wait and hold a request thread; the bench's case
  times found and fuzzy searches as `search_found` and `search_fuzzy`, 300
  each (600 samples, so each p99 is about the third-longest), after an
  untimed pass of the same searches, connect untimed; probe G's two clones
  take turns, one seed, with a merge step every
  `search_merge_commit_count` changes and a log fold after each (more often
  than the server, said in its header); a clone with the wrong trigger
  count is refused; the index size from `dbstat` by named shadow tables,
  printed last. Later rounds: a failed search is counted and the case goes
  on, so the load run's results are kept (a failed search still misses the
  run); the 2xx check in one place in `Client` (`send_now_connect_untimed`);
  `Merger`, `Times`, `Clones` (with `Paths`) as their own types; shared
  helpers (`write_probe.integer_read`, `store_open`, `load.test_shape`,
  `seed.name_prefix`, `comment_filler`, `number_digits_max`); compile-time
  ties; names, order, blank lines and assertions by TIGER_STYLE. Round 7:
  nothing must-fix; one rename and one dead `errdefer`. Not run (the brief):
  the full-size bench and probe G. To record when the operator runs them:
  the search p99s, probe G's table, the slow searches' times and the index
  size. Note for that run: the histogram's buckets stop at 1 s, so a p99
  over 1 s shows as the longest time.
- **M22a.12** (`1879ffa`). design.md sections 3 (migrations 7, 9 and 10
  and the search read), 4 (the search case and probe G), 6 (routes, shapes,
  `bad_colour`, the 2 KiB target, the worker at about 745 KB, measured), 7
  (the two tools and their hints) and 10 (an M22a row); server/BRIEF.md
  (eighteen tools, the search case, probe G and how to run it, the modules);
  server/MILESTONES.md (an M22a row). Review: mr-review, with the STYLE.md
  and TIGER_STYLE.md checks that apply to prose in the same pass (no
  separate code passes: the item changes no code). Round 1 found the stale
  worker size (626 KB since M21b), the `bad_colour` sentence, the missing
  section 10 row, section 3 and BRIEF; all applied. Sections 3 and 10 and
  BRIEF were outside the plan's named sections; updated as they were stale.

## Server gate

Run on 01/12/2026 in a worktree from main at `897c667` (server items 1 to
12), branch `m22a-gate-server`. Other work ran on the machine the whole time
(web test runs, browser checks, other servers); nothing was paused, so all
times below may hold noise from it. zig is judged by its exit code only.

### Measurements at full size

The board file is `board-v11-t999680-l32-p50-c10.db` (999,680 tickets,
9,996,800 comments, schema 11, 8,800.5 MiB). Files in
`~/wrk/devex/kanban-bench`: `m22a-gate-run{1,2}.{out,log}`,
`report-m22a-gate-run{1,2}.txt`, `slow-sends-m22a-gate-run{1,2}.txt`,
`m22a-gate-run2.load` (the load average before and after run 2),
`m22a-gate-probe-g.{out,log}` (probe G ran on `897c667`'s code).

- **Bench, run 1** (`zig build bench -- --dir ~/wrk/devex/kanban-bench`,
  60 s, 10 clients, then the search case). Missed. The load run missed every
  change and board read target (p99 6.4 to 83.6 ms; 1,208 sends over 5 ms;
  226 connects over 5 ms; 238 sends held by their own previous answer; 74
  slow checkpoints, 2 slow merge steps). The M22 gate's runs, on the same
  file and the same server code for every change, gave p99s of 1.0 to 6.5
  ms, so this run's load times are the machine's load, not M22a's, and are
  not a result (inferred). The one-level case stopped on `AnswerTimeout` in
  its re-key (6.35 s in M22's run; the client waits 10 s); the re-key writes
  no index (the update trigger is on `name` and `description` only), so this
  is inferred to be the load too.
- **Bench, run 2** (the same, after round 1's fixes, at 12:38; load
  average 26 to 40 on 10 cores during it). Missed: 8 of the 10 change kinds
  missed 5 ms at p99 (4.3 to 9.7 ms), the board reads met 10 ms (p99 5.4 to
  6.3 ms); 453 sends over 5 ms, 125 slow connects, 61 slow checkpoints. The
  one-level case met every target (re-key 5.82 s). Again inferred to be the
  machine's load.
- **Search over HTTP** (the bench's case, one client, warm, after the load):

  | Run | `search_found` p50 | p99 | failures | `search_fuzzy` p50 | p99 | longest |
  |---|---|---|---|---|---|---|
  | 1 | 92.30 ms | 8,174.27 ms | 1 | 0.74 ms | 2.79 ms | 4.80 ms |
  | 2 | 56.60 ms | 9,195.46 ms | 0 | 0.54 ms | 4.14 ms | 4.85 ms |

  - The histogram's buckets stop at 1 s, so each found p99 is the longest
    time: at least 3 found searches a run took over 1 s. Run 1's failure had
    no answer within the client's 10 s. Run 1's case took about 11 minutes
    for its 1,200 searches (two passes).
- **Which searches are slow** (by hand, `curl` on a server over the probe's
  first clone after probe G, each twice; the second time in brackets):
  - Fast: "ticket 123456" 0.09 s (0.04), "TL-123456" 0.12 s (0.07),
    "number 0001234567" 0.08 s (0.05), "tickt" 9 ms, "tocket" 3 ms, "zebra"
    6 ms. 45 random name, ID and comment searches: all 0.18 s or less.
  - Slow: a number whose half is common. "ticket 100000" 2.7 s (2.4),
    "TL-100000" 4.6 s (4.9), "number 0000000042" 3.9 s (4.0), "number
    0000012345" 1.1 s (0.5). Each finds fewer than 50 exact matches, so the
    fuzzy pass runs and reads every row with a half such as "100" or
    "00000".
  - Slow: a short word beside a common one (round 1's mr-review finding,
    below). "ticket 12" 3.1 s (2.8), "ticket q" 3.8 s (3.4), "comment q"
    63.3 s (31.4): a word under 3 characters is not in the index query, so
    every row with "ticket" or "comment" is read in each pass.
- **Probe G** (`KANBAN_PROBE_SEARCH_DIR`, two APFS clones, ReleaseSafe, 1,000
  rounds each, µs; "added" is the difference of two percentiles):

  | Kind | p50 with | p50 without | added | p99 with | p99 without | added |
  |---|---|---|---|---|---|---|
  | rename | 580 | 250 | 330 | 5,560 | 5,230 | 330 |
  | description | 130 | 20 | 110 | 1,660 | 1,440 | 220 |
  | comment_add | 2,410 | 1,820 | 590 | 13,490 | 8,440 | 5,050 |
  | comment_remove | 380 | 320 | 60 | 1,410 | 1,240 | 170 |
  | ticket_create | 450 | 320 | 130 | 1,530 | 990 | 540 |
  | ticket_remove | 440 | 380 | 60 | 1,450 | 1,250 | 200 |
  | move_first (control) | 90 | 80 | 10 | 1,970 | 1,670 | 300 |

  The control's 300 µs at p99 is the noise floor. The index adds at most 0.6
  ms at p50 to any change; at p99 it adds about 5 ms to `comment_add` and at
  most 0.5 ms to the others.
  - The slowest searches, on the store (5 runs each): "ticketing" 1.59 to
    2.36 s; "commentary" 27.9 to 62.3 s. Both find nothing.
  - The index: 3,375,415,296 bytes (3.1 GiB) from `dbstat`, about 37% of
    the file.

### Review rounds

Each round: `mr-review` (the skill, invoked each round), a `STYLE.md` pass
and a `TIGER_STYLE.md` pass, each in its own subagent, over items 1 to 12
(round 1) and then over the gate's fixes. `zig build test` after each chunk.

- **Round 1.** STYLE.md: `Query.parse` left the last query's words when it
  gave no results (3.1): it clears `word_count` first; `colour_words` nested
  an `if` in an `else` (5.4). TIGER_STYLE: `Refused.format` went to 71 lines
  with the gate's longer `too_long` sentence (70-line limit): the sentence is
  built at compile time, its size asserted at compile time; the test's list
  named `phrases` and checks "an option's label"; `snippet_make` changed the
  result's marks while it gave the snippet ("keep leaf functions pure"): now
  a pure `snippet_text`; `/ 2` as `@divFloor` with why in fold.zig; a test
  name (`four`, not `five`); a compound condition in `Database.zig`'s
  function callback. mr-review: the `search_tickets` description said a
  query over 100 gives no results (it is refused as `too_long`); "an answer
  in words" in the `too_long` sentence, as the tool schema says; design.md's
  grammar; design.md now says a ticket created, renamed or described, or a
  comment added, by another program fails on `search_fold`; and a short word
  beside a common word reads every row the common word finds (a real
  decision, below). Found while reading the probe's output: probe G printed
  each time with a "+" (Zig's width on a signed number): times now unsigned.
  Commits `7e99813`, `ab65bef`, `348dad1`, `e79d2e3`, `fb43809`.
- **Round 2** (over round 1's fixes). STYLE.md and TIGER_STYLE: the new
  `result_read` built an unused range for a name or ID and switched on the
  field twice (5.1, 5.2; "centralize control flow"): one switch sets the
  marks and the match; STYLE.md 5.4: round 1's nested `if` put the callback's
  return inside an expression: the input now comes from the optional, with a
  flat length check. mr-review: no test proved `Query.parse` clears its
  words (tests after no results and after `TooLong` now); the comments on
  `fold.bytes_max` and `sentence_bytes_max`. TIGER_STYLE: a comment above
  the `too_long` test; the 278 spaces in `target_bytes_max`'s comment
  asserted at compile time; a blank line. Decided: migration 10's SQL
  comment ("a write of a ticket or comment from any other program fails")
  stays: each migration's SQL is checksummed in a file's history, so an edit
  would refuse every board at schema 10 or later; design.md has the exact
  words. Kept: the `too_long` test builds its phrases from the same limits
  (one source). Commits `9ced303`, `5ca4728`.
- **Round 3** (over round 2's fixes). STYLE.md 3.5: the callback folded a
  null pointer into `""` and found it again by length: now `orelse` on the
  optional, as the output is read. STYLE.md 3.4, TIGER_STYLE and mr-review:
  the snippet arm switched on the field and then tested it again with an
  `if`, and set the mark count twice; `result_read` was at 69 of 70 lines:
  the match and its mark count now come from `match_make`, one exhaustive
  switch, with `snippet_cut` for a description or comment (`result_read` is
  49 lines). TIGER_STYLE and mr-review: the 1,214 bytes asserted as well as
  the 278. TIGER_STYLE: a test line of 106 bytes (97 columns) moved into a
  `sql` constant. Commit `08f9d5f`.
- **Round 4** (over round 3's fixes). TIGER_STYLE: `chars` passed as
  `usize` through two functions (now `u32`, cast once); the helpers'
  results had no upper bound asserted (now `mark_count <= marks.len` in
  `snippet_cut` and in `result_read`); `placed` named as a participle (now
  `result_match`). mr-review: `match_make`'s comment now says it moves the
  marks in place. Kept: the callback's `(input_start orelse {...})[0..n]`,
  the same shape as the output line below it (TIGER_STYLE asked for a
  labelled block, which round 2's STYLE.md pass had asked to remove); a
  `SnippetText` returned by value through two helpers (TIGER_STYLE marked
  it accepted: bounded copies, and an out pointer would put the state change
  back in a helper); `match_make` as a pure function, not a `Result` method
  (STYLE.md marked it optional; round 3 chose pure helpers by TIGER_STYLE).
  mr-review, deferred and unverified: SQLite may give a null pointer with 0
  bytes when converting a number or a blob to text runs out of memory; the
  callback then gives `""`. The board only folds UTF-8 text, which needs no
  conversion. Commit `1b381cc`.
- **Round 5** (over round 4's fix). STYLE.md and mr-review: nothing new.
  TIGER_STYLE: `snippet_cut` did not assert its `chars` against its text
  (now `chars <= text.len`). Commit `39b5932`.
- **Round 6** (over round 5's fix). mr-review, STYLE.md and TIGER_STYLE:
  nothing new (mr-review checked that the fold gives one code point for each
  code point, so the new assertion holds). The gate's rounds end here.
- **Points left for the gate.** The MCP `too_long` sentence now names a
  decision's question, an option's label and cost, an answer in words and a
  note, with a test (`7e99813`). The 2 KiB target limit counts the target as
  sent, before the trim: documented in `api/limits.zig` and design.md section
  6 (`348dad1`), with the 278 spaces asserted at compile time (round 2); no
  rule asks for the trim first, and the page cannot send such a target.

- **Result.** `zig build test` passes after every chunk (zig's exit code
  0). Gate passed, with one real decision open (below). M22a and TL-179 stay
  open for the operator's sign-off.

### Real decision for the operator (answered 01/12/2026: option 1, item 27; reopened by item 27's measurement; answered again 01/12/2026: both, item 28)

**A search that reads every row a common half or a common word finds.**
Measured at full size above: "commentary" 27.9 to 62.3 s on the store, and
"comment q" 31.4 to 63.3 s over HTTP; "ticketing" 1.6 to 2.4 s; ordinary
searches such as "TL-100000", "ticket 100000", "ticket 12" and "number
0000000042" 2.4 to 4.9 s. The client waits 10 s, and the search holds one of
the 8 request threads (and a reader) for its whole time, so a few such
searches at once hold up every page's reads. The page sends a search at each
keystroke, so typing "comment" and then " q" sends one. The cause: the index
proposes candidates, and the rules check each one; a fuzzy half ("comme",
"100", "00000") or a word left out of the index query (under 3 characters)
lets the index propose a large part of 10,000,000 rows.

Options:
1. **A cap on the index rows one search reads (recommended),** for example
   100,000 over both passes, with the results found by then. Reading runs at
   about 160,000 to 360,000 comment rows a second here ("commentary": 10
   million rows in 28 to 62 s), so 100,000 rows is about 0.3 to 0.6 s, and
   the cap is the same on every machine, so a test can prove it. It covers
   both causes. Cost: such a search can miss an older match past the cap
   (the newest are read first, by rule 7's order); the answer does not say
   it stopped unless a flag is added to `SearchPage` (a contract change for
   the page and the fake). A rule 9 in the plan.
2. **A time limit,** for example 1 s, through SQLite's progress handler or a
   clock check in the read loop, with the results found by then. It bounds
   the time directly, but the results then depend on the machine's load, and
   a test cannot prove the edge without a fake clock.
3. **Leave it, and record it.** No change; such searches stay slow and hold
   a thread, and the client gives up at 10 s.

Recommended: option 1. It is deterministic, testable at the edge, and
bounds both causes the gate found. The cap's value is the operator's choice
of how far back a search may look against how long it may take.

Measured in item 27 ("Item 27: the search row cap", below): the cap bounds the rows read, not the time.
FTS5 merges the lists of common trigrams inside a step, before it gives a
row, and the cap cannot count that work. Capped, the slowest searches
still take 11 to 21 s under load (a cap of 1 row: 10 to 17 s), against 72
to 132 s before. So the reason for option 1 over option 2 (a time limit
through the progress handler, which runs inside a step) no longer holds
in full: an open question for the operator.

Answered by the operator on 01/12/2026: keep the row cap and add a time
limit of 5 s a search, through SQLite's progress handler, which runs inside
FTS5's work. A search stopped by it sets the same `capped`, so the page
shows "Showing the newest matches only" with the results found by then
(rule 10, item 28).

## Item 27: the search row cap

Done on 01/12/2026 in the worktree `m22a-cap` from main at `32b1894`
(board TL-274). Commits `f344fb6` (`M22a.27: cap the rows a search reads`)
and the reviews' commit after it.

- **Decided.** The flag is `capped: boolean` on `SearchPage`, in the route,
  the fake and `search_tickets`. The test seam is `--search-rows <1 to
  100000>` on the binary (the same code path, a smaller value), carried on
  `Site` and `McpCall`; `createFakeApi` and `ContractTarget.start` take the
  cap too. A row counts once stepped, a row of a ticket already found too;
  a row past the cap sets `capped`, so reading exactly the cap and then
  nothing more is not capped. With results, the line "Showing the newest
  matches only" shows under them (`aria-hidden`; the status says it to a
  screen reader); with nothing found the status shows "Nothing found.
  Showing the newest matches only". The MCP description prints "100000",
  as the usage text does.
- **Measured** (by hand, `curl` over HTTP on port 4209, ReleaseSafe, a
  `cp -c` clone of `board-v11-t999680-l32-p50-c10.db`, each search twice;
  other work ran on the machine, load averages in brackets):

  | Search | Before (5.6 to 9.5) | Before, same window as after (13 to 21) | After (13 to 24) | Cap of 1 row (20) |
  |---|---|---|---|---|
  | "commentary" | 37.4, 41.1 s | 72.0 s | 14.2, 11.5 s (capped, 0 found) | 9.7, 10.3 s |
  | "comment q" | 55.1, 50.2 s | 132.0 s | 21.4, 16.9 s (capped, 0 found) | 16.7, 16.8 s |
  | "TL-100000" | 2.16, 1.84 s | 5.05 s | 5.80, 4.84 s (50 found, not capped) | 2.82, 2.70 s |
  | "ticket 12" | 0.014, 0.004 s | | 0.020, 0.009 s (50, not capped) | |
  | "ticket 123456" | 0.37, 0.05 s | | 0.61, 0.13 s (50, not capped) | |
  | "TL-123456" | 0.038, 0.026 s | | 0.096, 0.058 s (50, not capped) | |

  The cap cuts "commentary" and "comment q" by about 5 to 8 times under the
  same load, but not to the 0.3 to 0.6 s the gate estimated: with a cap of
  1 row they still take 10 to 17 s. That time is FTS5's own work inside a
  step (it merges the lists of the common trigrams before it gives a row),
  which the cap cannot count. "TL-100000" is not capped (it fills 50
  results), and its time did not change. "ticket 12" was fast on this clone
  before too (2.8 to 3.1 s at the gate was on probe G's changed clone). The
  normal searches did not change beyond the load. So the cap bounds the
  rows read, not the time: a real decision for the operator (above).
- **Tests.** `zig build test` exits 0 (601 tests of 606 run, 5 skipped, as
  round 1's reviewer counted). `npm run check` 0 errors, 0 warnings; `npm
  test` 1,354 passed. `search.mjs` passes in Chromium and Zen (28 checks,
  with the new step on a server started with `--search-rows 40`), on port
  4209 with a private copy of `browser.mjs` (ports 9415 and 9416).
- **Round 1** (`mr-review`, `STYLE.md` and `TIGER_STYLE.md` on the server;
  `mr-review` and `WEB_STYLE.md` on the web). STYLE.md and WEB_STYLE:
  nothing. TIGER_STYLE: the postcondition in `fill` was skipped on its early
  returns (now in `search`, with `capped` implying the cap was read); the
  cap's two fields were reset in two places (now both in `search`);
  `Server.start` asserts the cap's range; `parse` lost its port assert
  (back, with the cap's); the `Site` default (removed, with the
  `Server.Options` one, so every builder names the value); `Read` renamed
  `Flags`, `value_read` `parse_value`; a comment on a test. mr-review
  (server): the cap's time claim was unproven (measured: it does not hold,
  the comments now say it bounds rows, not time); the store test checks the
  same results at both caps; probe G says when a search was capped and
  design section 4 says so. mr-review (web): the status says the cap to a
  screen reader; a contract case where fuzzy halves propose rows in names,
  a description and comments (9 rows, the fake and the server agree);
  `createFakeApi` refuses a cap outside 1 to 100,000. Raised for the
  operator: "Nothing found" beside the cap line (now one status sentence).
- **Round 2.** STYLE.md, WEB_STYLE: nothing. TIGER_STYLE: the rows-a-second
  sketch back in the cap's comment; probe G asserts `capped` agrees across
  runs. mr-review (server): this record says the measurement undoes the
  reason for option 1 over option 2. mr-review (web): a contract comment,
  the changelog line, `foundLine` in place of an inline function.
- **Round 3.** STYLE.md, WEB_STYLE: nothing. TIGER_STYLE: probe G's test
  checks `capped` is false. mr-review: this record's heading and pointer,
  "11 to 14 s" (10 s was the cap of 1); a stale comment above the status.
- **Round 4.** STYLE.md, WEB_STYLE and the web mr-review: nothing new.
  TIGER_STYLE: probe G's test asserts at compile time that its board is
  under the cap, and its description names the check. mr-review: "5 to 8
  times", as the table gives.
- **Round 5.** STYLE.md: nothing. TIGER_STYLE: the bound in probe G's
  test built from the passes and fields, not literals, through `shape`,
  above the loop. mr-review: nothing new.
- **Round 6** (over round 5's fix). STYLE.md and mr-review: nothing new.
  TIGER_STYLE: the bound in a `comptime` block with `u32` counts, the
  comment field asserted last, and the comment says why the bound matters.
- **Round 7** (over round 6's fix). STYLE.md and mr-review: nothing new
  (mr-review's two nits applied with TIGER_STYLE's). TIGER_STYLE: the
  comment says the cap counts both passes; the field count does not depend
  on the comment field's place; the comment says the rounds keep the counts.
- **Round 8** (over round 7's fix). STYLE.md and TIGER_STYLE: nothing new.
  mr-review: the comment says "at most" (the scans read only the rows the
  index gives); the field count back to `len - 1`, as the loop proved no
  more (STYLE.md's pass and mr-review both noted it).
- **Round 9** (over round 8's fix). mr-review, STYLE.md and TIGER_STYLE:
  nothing new. The reviews end here.

## Item 28: the search time limit

Done on 02/12/2026 in the worktree `m22a-time`, from main at `cee13cd`,
rebased onto `193fb05` (board TL-297). Commits: `M22a.28: a time limit on a
search` and the reviews' commit after it.

- **Decided.** The limit is `board.limits.search_ms_max` (5,000), with its
  reason: a client waits 10 s (the bench's, and the server's socket
  timeout; the page waits until an answer comes). `store.search.Limits`
  holds the row cap and the time limit, each defaulting to the board's own
  (STYLE.md 3.6; TIGER_STYLE's call-site rule speaks of library options).
  `Site` keeps the limits and `McpCall` borrows the `Site`, as the limits
  and the io their time is read through go together. The test seam is
  `--search-milliseconds <0 to 5000>`; 0 stops a search at the handler's
  first look. The handler looks at the clock every 1,000 steps of SQLite's
  virtual machine; its first look's place depends on the reader's earlier
  work, so the tests check what holds whatever the load: a search past its
  limit is `capped` and keeps only the newest matches, the reader answers
  after it, and no handler is left after any search.
- **Measured before building.** A Python probe on a clone of the full
  board with a progress handler every 1,000 steps: the fuzzy index queries
  of "commentary" on the name, ID and description columns, which take 1 to
  5 s and give no row, were stopped at 0.5 s, the handler called about 250
  times a second inside FTS5's reads. A handler with no clock added no time
  to FTS5's queries (1.4 s with it, 1.5 s without).
- **Measured** (curl over HTTP, ReleaseSafe, a `cp -c` clone of
  `board-v11-t999680-l32-p50-c10.db`, port 4209, before = main `193fb05`,
  after = this item; two sets, before and after taking turns, load average
  3 to 4):

  | Search | Before | After |
  |---|---|---|
  | "commentary" | 7.2, 3.7, 3.6, 3.6 s (capped by rows, 0 found) | 4.3, 3.7, 3.7, 3.6 s (capped, 0 found) |
  | "comment q" | 8.5, 6.3, 6.3, 6.4 s (capped by rows, 0 found) | 5.0 s each of four (capped, 0 found) |
  | "TL-100000" | 2.4, 1.9, 1.9, 1.8 s (50, not capped) | 1.8, 1.8, 1.8, 2.0 s (50, not capped) |

  Under load (load average 40 to 56, other work on the machine), every one
  of these took longer: "commentary" and "comment q" stopped at 5.0 s, and
  "TL-100000" took 5.2 to 7.4 s before; after, two of three runs stopped
  at 5.0 s with 1 result, capped, and one gave its 50 in 4.9 s. So under
  load a search for an ID can show "Showing the newest matches only" with
  one result.
- **Tests.** `zig build test` exits 0. `npm run check`: 0 errors, 0
  warnings. `npm test`: 1,424 passed. `search.mjs`: 28 checks pass in
  Chromium and Zen, on port 4209 with a private copy of `browser.mjs`
  (ports 9415 and 9416).
- **Round 1** (`mr-review`, `STYLE.md`, `TIGER_STYLE.md` on the server;
  `mr-review` with `WEB_STYLE.md` on the web docs). STYLE.md: a
  parameter-bag `operations.Searched` (removed); `Limits.full` and a test
  constructor in place of field defaults (defaults now). TIGER_STYLE: a
  line over 100 columns; the lost row-cap postcondition (now asserted in
  `search_snapshot`, with `!capped` before an interrupt); `Page.capped`'s
  comment; `milliseconds` where the code says `ms`; one handler at a time
  asserted (`progress_handler_active`); test and local names. mr-review:
  probe G asserted equal runs that a time limit can stop differently (it
  now counts capped runs); "a short statement is never stopped" was false
  (SQLite counts a statement's steps over its runs; the comment and design
  say so); the sqlite test's name claimed "inside FTS5"; rule 10's wait
  named the page; the `Interrupt` doc named a search; a test for a search
  within its limits. Web: two comments said `capped` means only the row cap.
- **Round 2.** STYLE.md and the web: nothing new. TIGER_STYLE: an alias in
  `routes.search`; `close` asserts no handler is left; the test helper
  checks the flag; the `Limits` doc; a joined line. mr-review: the test now
  checks the flag after each search; probe G's and design's wording; plan
  item 28a's test wording.
- **Round 3.** STYLE.md: a nested `if`. mr-review: a failed expectation in
  the sqlite test could leave the handler set and stop the whole run at
  `close` (now a block with `defer`); a stale test comment; a check made
  twice; probe G stopped checking after one capped run. TIGER_STYLE: blank
  lines round the handler's set and clear; the field defaults (kept,
  above); the file's test openings (kept, as every test opens so).
- **Round 4.** STYLE.md: nothing new. TIGER_STYLE: a blank line before a
  `prepare`; a compound negated condition (now two guard clauses, which
  also meet STYLE.md 5.4). mr-review: two comments.
- **Round 5.** STYLE.md: nothing new. TIGER_STYLE: the first stop checks
  exactly one handler call. mr-review: a plan item named in a code comment
  (and one more found in `search.zig`).
- **Round 6.** STYLE.md and TIGER_STYLE: nothing new. mr-review: nothing
  new (it checked in SQLite's source that the handler is called once); a
  comment's wrap, rewrapped. The reviews end here.
