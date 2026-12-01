# TL-272: faster re-read of deep columns

Type: task
Labels: wayfinder:task
Mode: HITL
Status: plan approved by the operator on 01/12/2026 as written: items 1 to 13 (the `first=n` column read, n up to 2,000, sent beside the level read; `content-visibility: auto` on card rows). The done-when is met under the bench's load; the 12 busy processes are a harder case, recorded but not required. Items 1 to 13 done; gate passed 01/12/2026. Resolved: the operator signed it off on 01/12/2026, keeping the 2,000-card cap.
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-272 (under TL-2), In progress.
Blocked by: none for the plan.

Found by the M23 gate (TL-215, [M23](13-m23-live-updates.md), "Gate" and
item 3). The operator asked for this ticket on 01/12/2026.

## Goal

A change made elsewhere shows within 200 ms on a page with a column
scrolled deep, also when the machine is busy. Today, after `changed`, the
page reads the level and then each further page of a scrolled column one
after another, and then draws every loaded card again. With Backlog scrolled
20 pages (1,950 cards) this misses 200 ms under load: 206 to 848 ms in the
M23 gate.

## Done when

- The deep case of `.scratch/web/checks/live-real.mjs` (a column scrolled 20
  pages, a rename by the HTTP API and by MCP) passes the 200 ms check in
  Chromium and Zen under the bench's load (real decision 2), in each of 3
  runs in each browser. The times before and after are on TL-272.
- The other lines of `live-real.mjs` still pass.
- The contract cases for the new read pass against the fake and the real
  server; `zig build test`, `npm run check` and `npm test` pass.
- Design sections 4, 5 and 6 and the web changelog say what changed.
- The gate is passed (the Zig gate for the server items, the web gate for
  the web items) until a round finds nothing new. TL-272 is resolved only
  after the operator signs it off.

## What the page does after `changed` today

From `web/src/routes/+page.svelte` (main at 48a4823):

1. `watch` calls back; the callback marks the sidebar and the decisions pane
   stale and calls `requestRead` (one read under way, one queued).
2. `readPage` awaits `readLevel(id)`: one `GET /api/levels/{id}` (the
   level's first 50 cards of each column).
3. `readLoadedPages` then reads, for each column, the pages after the level's
   first page until the column holds as many cards as the page showed
   (`wantedAgain`), or to its end when it was shown to its end. The columns
   go side by side (`Promise.all`), but within a column `readColumnPages`
   awaits each `listColumn` before it sends the next, as each page's cursor
   comes from the page before. For Backlog at 1,950 cards: 19 requests, one
   after another.
4. Each page goes through `withPage` (a copy of the column and a `Set` of
   its IDs), then `load` takes the new level whole. Every card is a new
   object.
5. Svelte updates: each `Column` gets a new `tickets` array, so its keyed
   `{#each}` reconciles all 1,950 rows. The rows have `animate:flip`, so
   Svelte measures every row before the update and again after it
   (`getBoundingClientRect`), which forces a full layout. Each `TicketCard`
   gets a new `ticket` object, so its effects run again, and its row's
   `{@attach grabbableFor(ticket)}` takes its pointer handler off and puts
   it back.
6. The browser draws the frame: a second full layout, as the list is a flex
   column of 1,950 rows, then paint.

## Findings (measured 01/12/2026)

Set-up: the server and web build of main (48a4823; server in ReleaseSafe)
on port 4208, on a copy of `one-level-v11-t999999.db` (deleted after),
Chromium and Zen headless on debugging ports 9413 and 9414. TL-1's Backlog
scrolled to 1,950 cards. Each run renames the last card through the HTTP
API and times it as `live-real.mjs` does: from just before the request to
the paint after the new name shows. The split comes from the page's own
resource timings. "Load" is the load average on 10 cores. "Busy" means 12
extra `yes > /dev/null` processes; other work ran on the machine as well.

### Before (main)

| Where | Total | 20 reads | Render (last read to paint) |
|---|---|---|---|
| Plain client (Node), 20 reads, quiet | | 13 to 18 ms (first 47) | |
| Plain client, busy | | 24 to 82 ms | |
| Chromium, quiet (load 3 to 5) | 94 to 133 ms | 23 to 59 ms | 74 to 90 ms |
| Chromium, during a bench run (load 21 to 23) | 110 to 159 ms | 25 to 51 ms | 85 to 116 ms |
| Chromium, busy (load 33 to 43) | 346 to 986 ms | 206 to 950 ms | 110 to 135 ms |
| Zen, busy (load 33) | 133 to 302 ms | 33 to 204 ms | 84 to 106 ms |

The 20 reads carry 412 KB. A page that deep took 0.5 to 1 ms on the server
side (the plain client), so the server is not the cost.

### Where the main thread's time goes

A Chromium performance trace of one quiet run (122 ms in all, 96 ms to the
DOM change) and a CPU profile of an unminified build:

- The reads: about 1 to 2.5 ms each in flight when quiet, with 3 to 7 ms
  between them in all. Under load each request costs 30 to 100 ms in
  Chromium, against 1 to 4 ms per page from the plain client at the same
  time: each request crosses the renderer, the network process and the
  server, and each crossing waits for a turn on a busy CPU. Twenty in a row
  pay that twenty times.
- After the last read, one 59 ms task (74 ms under load):
  - 34 ms of script: Svelte's effect updates for 1,950 cards (29 ms in the
    profile), as every card is a new object.
  - 23 ms in `animate:flip`'s measuring: `getBoundingClientRect` on all
    1,950 rows (24 ms in the profile), with a forced full layout of 19 ms.
- Then the frame: 26 ms (42 ms under load), of which a full layout of the
  list is 16 ms (24 ms under load).

### One request against twenty, in the page

In the page, under load (about 28, busy), 10 tries each: the level and 19
pages one after another, against the level and one answer of the same 1,900
cards (a static file of 400 KB served by the same server, as a stand-in for
one request):

| Browser | 20 reads | 2 reads |
|---|---|---|
| Chromium | 39 to 974 ms | 4 to 77 ms (one at 172) |
| Zen | 27 to 47 ms (one at 1,145) | 7 to 90 ms (one at 992) |

### Render prototypes (in a scratch copy only)

Render is the time from the last read's end to the paint.

| Change | Chromium, quiet | Total, quiet |
|---|---|---|
| None (main) | 74 to 90 ms | 94 to 133 ms |
| (a) A re-read keeps each shown card object whose fields did not change | 52 to 67 ms | 80 to 102 ms |
| (a) and (b) the `{#each}` keyed by a list of IDs that changes only when a row comes, goes or moves | about 41 to 77 ms | 62 to 118 ms |
| (c) `content-visibility: auto` and `contain-intrinsic-size: auto 80px` on each row | 26 to 31 ms | 45 to 54 ms |
| (a), (b) and (c) | 20 to 25 ms | 43 to 59 ms |

(c) lets the browser skip layout and paint for rows out of sight, so both
full layouts go (the frame drops from 23 to 32 ms to 1 to 4 ms, and
`flip`'s measuring is cheap). In Zen, quiet, (c) gives a render of 34 to
43 ms (total 50 to 67 ms). With (c) alone under load (busy, 29 to 48):

| Browser | Total | 20 reads | Render |
|---|---|---|---|
| Chromium | 676 to 2,017 ms (all fail) | 624 to 1,958 ms | 43 to 50 ms |
| Zen | 104 to 543 ms (5 of 8 pass) | 32 to 407 ms | 51 to 77 ms |

So a cheaper render alone cannot pass in Chromium under load: the 20 round
trips are the cost there.

### The three options

1. **One request for a column's loaded cards.** It removes 19 of the 20
   round trips: under load, the reads go from 206 to 950 ms to about 4 to
   77 ms in Chromium. It is the only option that removes the part that grows
   with load. It touches the server (a query on the column route, a store
   read, the answer writer), the `Api`, the fake, `http-api.ts`, the
   contract cases, the page's re-read and the docs. MCP need not change.
2. **Parallel or partial re-read.**
   - Parallel is not possible with the cursors as they are: each page's
     cursor comes from the page before. Re-reading with the cursors the page
     kept from scrolling can skip a card: when a ticket is added inside page
     2, page 2 (100 cards) ends one card earlier, and page 3 still starts
     after page 2's old last card, which no page then gives. The browser
     also sends at most about 6 requests to one host at a time, one of them
     the event stream.
   - Partial (only the pages that changed) needs the event kinds that M23
     left out: about 15 to 20 items over the server and the page (M23's
     table).
3. **A cheaper render.** Prototype (c) is two lines of CSS and removes about
   two thirds of the render (74 to 135 ms down to 26 to 50 ms), but does
   nothing for the reads. (a) and (b) save another 5 to 10 ms for a new
   function and a change to the `{#each}`.

## Recommendation

Option 1, in a form that needs no cursor, with option 3's (c):

- A new query on the column route: `GET /api/levels/{top or id}/columns/{column}?first=<n>`
  gives the column's first `n` cards (1 to 2,000) and the cursor after them.
  As it needs no cursor, the page sends it side by side with the level
  read, so a re-read is one round trip, not two. A column shown past 2,000
  cards goes on with `after=` pages as today.
- `content-visibility: auto` on each card row, so a re-read lays out and
  paints only the rows in sight.

Expected for the deep case under load in Chromium: about 4 to 77 ms of
reads and 43 to 50 ms of render, so about 50 to 130 ms, against 346 to
986 ms today. Item 11 measures it.

## The new read

```
GET /api/levels/{top or id}/columns/{column}?first=<n>   1 ≤ n ≤ 2,000
→ ColumnPage: { cards: TicketCard[] (the column's first n, or all when it holds fewer), next: cursor | null }
Api: listColumnFirst(parent: string | null, column: Column, count: number): Promise<ColumnPage>
types.ts: columnFirstCardsMax = 2000
```

- `first` and `after` together, neither, `n` of 0, over 2,000 or not a whole
  number written plainly (`01`, `1e3`, `+5`) is a malformed request, as a
  bad cursor is today. A parent that is not an ID is `invalid_id`; one not
  on the board is `not_found`.
- The server reads the column page by page (100 cards), each page in its
  own read transaction, and writes each page into the answer as it goes.

## Seams

- The main checkout has someone's uncommitted `.scratch/web/checks/browser.mjs`.
  Item 11 uses `browser.mjs` as `live-real.mjs` does, from a clean worktree
  of the commit under test.
- `+page.svelte`, `Column.svelte`, `http-api.ts` and the contract tests are
  shared with other web work. Each item starts from main as it is then.

## Plan

Each item gets its reviews (Zig items: `mr-review`, `STYLE.md` and
`TIGER_STYLE.md`; web items: `mr-review` and `WEB_STYLE.md`; each in its own
subagent), its findings applied and its own commit (`TL-272.1: …`). Tests
come first (the `tdd` skill). Real decisions 1 and 2 are answered as recommended.

Server:

- [x] 1. **Store: the first page of a column.** `store.levels.list_column_first(reader, column, page)`:
  the first 100 cards of one column and the cursor after them, in one read
  transaction, checked against the column's count as a level's first page
  is. Tests: the cards are the level's first 50 and the next page's first
  50, with the same cursor; a column of fewer than 100 gives all, `next`
  null; an empty column; a parent not on the board is `NotFound`.
- [x] 2. **Operation.** `api.operations.list_column_first`, with the same
  asserts as `list_column`, so the route calls the store once per page
  through `operations`, as every route does.
- [x] 3. **The column read's query, one type.** `ColumnRead`, a tagged
  union of `after` (a cursor) and `first` (a count from 1 to
  `board.limits.column_first_card_count_max`, 2,000, with its comptime
  asserts), read from the query. `Query` takes `first` as a name, and the
  column route takes either name but not both. Tests: each case under "The
  new read" that is malformed, and the two good forms.
- [x] 4. **The answer, page by page.** A writer in `answer.zig` that begins
  a `ColumnPage`, adds one page's cards at a time and ends it with `next`.
  Test: two pages written through it give the same JSON as one
  `column_page` with the same cards.
- [x] 5. **The route.** `routes.column` with `first`: reads the first page
  and then pages after its cursor until it has `n` cards or the column
  ends, writing each page as it goes; the last page is cut to `n`, with
  `next` after the last card given. Tests (`test_routes`): `first=n` equals
  the level and pages read one by one, for `n` inside a page, at a page's
  end and across pages; past the column's end gives all and `next` null;
  `first=1`; malformed, `invalid_id` and `not_found` cases.

Web:

- [x] 6. **The `Api` and the fake.** `columnFirstCardsMax` in `types.ts`;
  `listColumnFirst` in `api.ts` with its contract comment, and in
  `fake-api.ts` (the fake's `columnPage` from index 0). Tests in
  `fake-api.test.ts`.
- [x] 7. **`http-api.ts`.** `listColumnFirst` sends `?first=`, and refuses
  an answer with more cards than asked or a card from another column or
  parent (`notTheShape`), as `listColumn` does. Tests in
  `http-api.test.ts`.
- [x] 8. **Contract cases.** In `api-contract.test.ts`, run against the
  fake and the real server: the first `n` cards equal the level and pages;
  `n` past the end; each malformed form; `invalid_id`; `not_found`.
- [x] 9. **The page's re-read.** `readPage` sends one `listColumnFirst`
  for each column that showed more than its first page, side by side with
  the level read, and takes that column's cards and `next` from it (the
  count from the level). A column shown past 2,000 cards goes on with
  `listColumn` from that cursor. When the level read gives another level
  (the open ticket was removed), the column reads are dropped, and so is
  their `not_found`. Tests (`live-reload.svelte.test.ts`, with a counting
  `Api`): a column at 20 pages re-reads with one column request; a column
  at its first page makes none; a column shown to its end and longer than
  the cap; a removed open ticket shows the top level with no fault.
- [x] 10. **Rows out of sight are not drawn.** `Column.svelte`: each row
  gets `content-visibility: auto` and `contain-intrinsic-size: auto <h>`,
  with `<h>` the measured height of a card with a one-line name. In
  Chromium and Zen, with screenshots: the selection outline, a focus ring,
  a carry and its drop, and scrolling to load pages still look and work as
  before (`page-scroll-paging.mjs`, `column-end.mjs`, `drag-scroll.mjs`,
  `drag-clipping.mjs`, `tab-drop.mjs`).
- [x] 11. **The 200 ms check, before and after.** `live-real.mjs` as it is,
  in Chromium and Zen, on a copy of the one-level file, quiet and under the
  load of real decision 2, from a clean worktree; 3 runs each on main and on
  the result. The times go on TL-272.
- [x] 12. **Docs.** Design section 4 ("Level reads and paging": the new
  read and its cap), section 5 (the M20 re-read bullet: one request per
  deep column, beside the level; the M23 block's deep-case times), section
  6 (the route table); `web/BRIEF.md`'s list of reads; the web changelog.
- [x] 13. **The gate.** The Zig gate over items 1 to 5 and the web gate
  over items 6 to 10, until a round finds nothing new; `zig build test`,
  `npm run check` and `npm test` pass; item 11 again on the result.

## Item reviews

- **TL-272.1 Store: the first page of a column** (01/12/2026). `store.levels.list_column_first` reads a column's first 100 cards and the cursor past them in one read transaction: the parent checked (`NotFound`), the count read by a new `column_count_of` (0 for a column never counted, `Corrupt` past the board's limit), then `Page.read_first`, which checks the page against the count as a level's first page is. Three tests, red first (they did not compile): the first page equals the level's 50 and the first 50 of the page after the level's cursor, with the same cursor; a column of exactly 100, of 7, and an empty one under a ticket give all and no cursor, and a missing parent is `NotFound`; a count above the rows, below them, and past the limit is `Corrupt`, and the reader is ready after. Reviews (mr-review, STYLE.md, TIGER_STYLE.md, each in its own subagent):
  - Applied: a 101-column line wrapped (Tiger Style); the stale comments on `ColumnPage` ("after the first") and `list_column` ("comes with its level") now name the first page; the file comment re-wrapped; the count read moved into `column_count_of` beside `rekey_count_of`, so the snapshot reads as three steps, as `list_column_snapshot` does.
  - STYLE.md: nothing found.
  - `zig build test-store`: exit 0.

- **TL-272.2 Operation** (01/12/2026). `api.operations.list_column_first` fills the worker's result slot with a column's first page, with `list_column`'s asserts on the page (none on a cursor, as it takes none). Test, red first: 120 tickets give the first 100 with the cursor on the last given; a missing parent is `NotFound`. Reviews (mr-review, STYLE.md, TIGER_STYLE.md, each in its own subagent):
  - Applied: the test checks the cursor against the last card given, not a literal 100 (mr-review nit).
  - STYLE.md and TIGER_STYLE.md: nothing found.
  - `zig build test-api`: exit 0.

- **TL-272.3 The column read's query, one type** (01/12/2026). `board.limits.column_first_card_count_max` (2,000) with comptime asserts (a whole number of pages, at least one, at most the board's tickets); `Query` takes `first` and gives the first pair's name (`name_first`); `api.ColumnRead`, a union of `after` (a cursor) and `first` (1 to 2,000), with `ColumnRead.read(query)`; `column_cursor.parse_count` made public, so `first=` is read as a cursor's counts are. Tests, red first (they did not compile): each malformed form under "The new read" (neither name, both in either order, a name twice, empty, 0, 2,001, `01`, `1e3`, `+5`, `-5`, `5.0`, an encoded `5x`, past `u32`, a bad cursor, another name); the two good forms, a count at 1, at 2,000 and percent-encoded; `name_first` for each name and its refusals. The route uses it in item 5. Reviews (mr-review, STYLE.md, TIGER_STYLE.md, each in its own subagent):
  - Applied, STYLE.md: `read` is a function of `ColumnRead` (2.2), and `root.zig` exports the type itself, `api.ColumnRead` (1.3).
  - Applied, TIGER_STYLE.md: `name_first` gives `Malformed` for a missing or empty query in place of null, as its one caller did that (simpler return type); asserts on the slicing in `name_first`, and on the count's upper bound in `read`; the name's text named once.
  - Applied, mr-review: the comptime comment said a read "gives whole pages", which `first=150` does not; it now says the cap is a whole number of pages. `parse_count`'s comment no longer names a caller.
  - `zig build test-api test-board`: exit 0.

- **TL-272.4 The answer, page by page** (01/12/2026). `answer.ColumnPageWriter`: `begin` opens the page, `add` writes one store page's cards, `end` writes `next`, checked against the last card added; `column_page` is now `begin`, one `add` and `end`, so one writer makes every column answer. Test, red first (it did not compile): three cards in two adds with an empty add between, and an empty column's one empty add, give the same JSON as `column_page`, whose own literal test is unchanged. Reviews (mr-review, STYLE.md, TIGER_STYLE.md, each in its own subagent):
  - Applied, STYLE.md 3.6: `card_count` and `number_last` take their defaults where declared.
  - Applied, TIGER_STYLE.md: the cursor goes by `*const` (76 bytes) to `end`, `cursor_or_null` and `page_cards`; the compound assert in `end` split; `end` asserts the count's cap and that `number_last` is null exactly while no card is added; a comment on why `end` poisons the writer; the test adds an empty page.
  - Applied, mr-review: the empty case calls `add` as the route will; `column_page` made with the writer, so the two paths cannot drift.
  - Not applied: a literal in place of the second writer in the test (mr-review nit). The test now proves that split adds equal one add; the literal test above it pins the JSON.
  - `zig build test-api`: exit 0.

- **TL-272.5 The route** (01/12/2026). `routes.column` reads `ColumnRead`: `after=` as before, `first=n` through `column_first`, which reads the first page (before the answer begins, so `invalid_id` and `not_found` are answered as such), then pages after each cursor, each in its own read transaction into the worker's one result slot, written through `ColumnPageWriter` as they come. To cut the last page to `n` with a true cursor (its re-key count is known only inside the store's transaction), the store's `list_column`, `list_column_first`, `Page.read_first` and `Page.read_after`, and the two operations, take a `card_count_limit` (1 to a page); MCP, the bench, the level read and the tests pass a whole page, so they read as before. Tests, red first (they did not compile): `first=n` at the top and under a ticket for n of 1, 30, 50, 100, 150, 200, 250, 260, 261 and 2,000 on a column of 260 (cards in order; the page after `next` starts at the next ticket; past the end, all and `next` null); for n of 50, 150 and 250, the same text as the level and its pages read one by one, joined (every card's fields, and the cursor with its re-key count); the error order for `first=0`, `first=2001`, both names, `invalid_id` and `not_found`; in the store, a first page of 1, then 30, 100 and 30 after it, and a limit past a short column's end. Reviews (mr-review, STYLE.md, TIGER_STYLE.md, each in its own subagent):
  - Decided (mr-review challenged it, then agreed): the limit on the store reads, as above, rather than a cursor made in the route.
  - Decided (mr-review finding 1): a page after the first that fails cannot change the status, which is sent. When its parent was removed meanwhile (`NotFound`), the answer ends with the cards given and the cursor past them; the level read beside it meets the removal. Any other failure is logged and the answer is cut off before its JSON closes, so the client takes it as a fault and says so (Web 4.2), rather than taking a silently shorter column. Not tested: no test can fail a read between two pages of one request; the store's own failure paths are tested.
  - Applied, STYLE.md 3.1 and TIGER_STYLE.md: one count of the cards given, the writer's own, not a second local. STYLE.md 2.2: the operations check a page with the page's `assert_limited`.
  - Applied, TIGER_STYLE.md: asserts on the limit in both operations, and `>= 1` in `assert_limited` and `read_first_end`; asserts after the loop (a cursor only after exactly n cards); `@divExact` for the page count, declared next to its use; `card_count_limit`, not `limit`; the new test helper takes its three counts in a struct. The older `expect_column_paged` keeps its form (outside this item).
  - Applied, mr-review: the joined test above (finding 2); a limit past a short column's end (finding 3); `assert_limited`, not `expect_limited`, as `expect_` names test checks here (finding 4); a doc comment re-wrapped (finding 5). `assert_limited` stays `pub`, as the operations call it.
  - `zig build test` (before the review fixes): exit 0. `zig build test-store test-api test-mcp` after them: exit 0.

- **TL-272.6 The `Api` and the fake** (01/12/2026). `columnFirstCardsMax` (`20 * columnPageCards`) in `types.ts`; `listColumnFirst(parent, column, count)` in `api.ts`, with its contract comment (the first `count` cards, or all when fewer, the cursor after the last given or null; a count that is not a whole number from 1 to the cap is malformed); the fake reads its `columnPage` from index 0, after the same checks as `listColumn`. Tests in `fake-api.test.ts`, red first (19 failed): the first 1, 30, 50, 100, 150 and 259 of 260 with the page after the cursor starting at the next; 260, 261 and the cap give all with no cursor; equal to the level and a page joined; the top level and an empty column; 0, -1, 1.5, the cap plus one, NaN and Infinity malformed, before a malformed ID; `invalid_id`, then `not_found`. `npm run check` passes from item 7, which gives `http-api.ts` the method. Reviews (mr-review, WEB_STYLE.md with code-style, each in its own subagent):
  - Applied: the range check in one named value; the cap written as `20 * columnPageCards`, and "the board page" in its comment; one `wide` helper for the two `describe` blocks.
  - mr-review: nothing else.
- **TL-272.7 `http-api.ts`** (01/12/2026). `listColumnFirst` sends `?first=<count>` through `levelPath` (so `top` is refused unsent); it and `listColumn` share `columnPageAt`, which refuses more cards than asked, or a card of another column or parent, as not the shape. Tests, red first (6 failed): the path, the top level, `top` refused unsent, as many cards as asked and one more, another column or parent, not a page. Reviews (mr-review, WEB_STYLE.md with code-style, each in its own subagent):
  - Applied: a test that `listColumn` takes a page of `columnPageCards` and fails one more (its cap is now an argument); one card fixture for the column tests; the `columnPageAt` comment says what it compares with.
  - `npm run check`: 0 errors, 0 warnings. `http-api.test.ts` and `fake-api.test.ts`: 211 tests pass.

- **TL-272.8 Contract cases** (01/12/2026). In `api-contract.test.ts`, run against the fake and the real server: on 260 top-level tickets, `first=150` equals the level and its next page joined, cards and cursor; `first=1` and `first=200` (cut inside the second page) give the first cards, and the page after their cursor starts at the next ticket; 260, 261 and the cap give all with no cursor; an empty column at the top and under a ticket, and a short one whole; 0, -1, 1.5, the cap plus one, NaN and Infinity malformed, before a malformed ID; `invalid_id`, then `not_found`. Reviews (mr-review, WEB_STYLE.md with code-style, each in its own subagent):
  - Applied: a cut inside a later page (mr-review 1), the hardest part of the route; an empty column under a ticket, and a name that says the short column too (Web 7.1); "at or past the end"; Infinity among the malformed counts; `topLevelIds` beside `topLevelTickets`, one source for the IDs.
  - `api-contract.test.ts`: 192 tests pass, both targets.

- **TL-272.9 The page's re-read** (01/12/2026). `readPage` starts `readFirstCards` before it awaits the level read: one `listColumnFirst` for each column of the shown level that holds more than the level's first page, as many cards as it loaded, or up to the cap when it was loaded to its end. Its promise never rejects; a failure is kept. `readLoadedPages` drops the reads when the level read gave another level (the open ticket removed, so no `not_found` shows and nothing is logged); otherwise it throws a kept failure, faults a read that gives a cursor and no cards (as a page does), puts each column's first cards and cursor in place with `withFirstCards` (new in `level.ts`; the count stays the level's), then goes on with `listColumn` from that cursor while the column was loaded further. Tests, red first on the old page (5 failed): a column at its third page is read again with one `listColumnFirst` (sent while the level read is held), no `listColumn`; a column shown to its end asks for the cap, and a first read that stops short goes on a page at a time to the card added at the end; a column at its first page sends neither; the open ticket removed shows the top level with "removed elsewhere", no fault and nothing logged (it passes on the old page too, and guards the new path against an unhandled rejection); `withFirstCards` in `level.test.ts`. Four tests that failed a re-read's `listColumn` now fail its `listColumnFirst`. Decided: the test reads a column at 3 pages (250 cards), not 20: the path is the same at any depth under the cap (mr-review agreed), and 1,950 cards in jsdom only add time. Reviews (mr-review, WEB_STYLE.md with code-style, each in its own subagent):
  - Applied: a comment that `readFirstCards` maps the address to a level as `readLevel` does; "one round trip for a column within the cap"; the import in order; a blank line between tests.
  - Deferred (as before this change, mr-review): when the open ticket is removed between the level read and a later page, "Could not refresh" shows until the removal's own change reads the top level.
  - `npm run check`: 0 errors, 0 warnings. `npm test`: 59 files, 1,404 tests pass (before the nits; the two changed files again after them).

- **TL-272.10 Rows out of sight are not drawn** (01/12/2026). `Column.svelte`: each row has `content-visibility: auto` and `contain-intrinsic-block-size: auto 64px`. A one-line card's row measured 64 px in Chromium and 66 px in Zen on the one-level board's sub-tickets, every row the same. Checks in Chromium and Zen (this branch's build, private debugging ports 9417 and 9418): `page-scroll-paging.mjs` 6 of 6 in each (its own server on port 4211); `column-end.mjs` 4 of 4, `drag-scroll.mjs` 10 of 10, `drag-clipping.mjs` 8 of 8 and `tab-drop.mjs` 5 of 5 in each, on a board of their own on port 4212 (TL-1 with 150 sub-tickets: on the one-level board `column-end.mjs` never reaches the end of 999,999 cards). Screenshots, after scrolling TL-1's Backlog to 450 cards on the one-level copy: a selected card's outline draws whole in both; a card name's focus ring draws whole in Chromium. Zen shows no ring for a scripted focus, with the row's `content-visibility` on or off, so the rule does not cause it. Reviews (mr-review, WEB_STYLE.md with code-style, each in its own subagent):
  - Applied, mr-review: the comment says the row now clips what draws past its edges, so a card's outlines, rings and shadows must stay inside it (and `TicketCard.svelte`'s outline comment names the row); `contain-intrinsic-block-size`, as only the height is meant.
  - Kept, for the operator: a row never drawn takes 64 px until it is first drawn, so the scroll bar's thumb can shift a little as such rows show (real decision 1), and a move that brings a never-drawn row into sight can make the rows below it jump by the difference during their glide (rare: only for moves past the browser's margin around the rows in sight).
  - WEB_STYLE.md: nothing found. `npm run check`: 0 errors, 0 warnings.

- **TL-272.11 The 200 ms check, before and after** (01/12/2026). `live-real.mjs` as it is, from a private copy of the checks on debugging ports 9417 (Chromium) and 9418 (Zen), against a server on port 4210 on a copy of `one-level-v11-t999999.db`: before, a clean worktree of main at ce4251a; after, a clean worktree of 93e5ac0 (items 1 to 10), each server in ReleaseSafe with its own web build. The bench's load: `zig build bench -- --seconds 900` (the load mix, 10 clients) on fresh APFS copies of both kept files in a scratch folder, with the runs during the load. Other work on the machine (other sessions' builds and tests) kept the load average at 22 to 63 through the runs, and over 100 in the busy runs; each run is given with its load. Deep case (TL-1's Backlog scrolled to 1,950 cards), a rename by the HTTP API and by MCP:

  | Case | Chromium before | Chromium after | Zen before | Zen after |
  |---|---|---|---|---|
  | No bench (load 32 to 36 before, 23 to 31 after) | 165 to 688 ms, 5 of 6 over | 70 to 94 ms, all pass | 176 to 407 ms, 2 of 6 over | 87 to 219 ms, 2 of 6 over (205, 219) |
  | During a bench run (load 22 to 29 before, 50 to 63 after) | 296 to 619 ms, all 6 over | 82 to 194 ms, all 6 pass | 111 to 235 ms, 3 of 6 over | 101 to 206 ms in runs 1 to 3 (one over, 206); 6 runs in all, 2 of 12 over (206, 478) |
  | 12 busy processes (load 40 to 138 before, 100 to 184 after) | 2.6 s to over 3 s | 310 to 1,047 ms | 127 to 191 ms (2 runs) | 86 to 92 ms (1 run) |

  - The other lines (the top level, a ticket's own level) passed in every run without the busy processes, before and after. With them, both builds missed there too (up to about 2 s), and 4 of 12 runs could not start their browser.
  - Split by the page's own resource timings, during the bench run (load 54), 6 renames each: Zen's two reads took 15 to 22 ms in 3 and 166 to 259 ms in the other 3, its render 71 to 143 ms; Chromium's reads 15 to 43 ms, render 58 to 82 ms.
  - Against the done-when: Chromium passes in each of 3 runs under the bench's load, and Zen does not: one line of six at 206 ms, at a load twice what the bench alone gives (21 to 23 in the plan's findings). Main at the bench's own load missed every Chromium run and half of Zen's lines. Item 13 runs the check again on the result.

- **TL-272.12 Docs** (01/12/2026). Design section 4 (`listColumnFirst`, its cap, the page-by-page answer and its failures), section 5 (the M20 re-read bullet, the rows' `content-visibility`, the M23 block's deep case now in the past, and a TL-272 block with item 11's times), section 6 (the route row and the `ColumnPage` rule), section 7 (`listColumnFirst` has no MCP tool, and why); `web/BRIEF.md`'s two lines on reads; the web changelog; the plan's real decisions marked answered. Reviews (mr-review, STYLE.md, each in its own subagent):
  - Applied, STYLE.md 3.1 and 5.3: the event kinds' saving points to the M20 bullet's count rather than the old one per page; the M23 block's "would be new scope" now in the past, with TL-272 named; section 7's tool list names `listColumnFirst` as an operation with no tool; the query rule stated once, in the `ColumnPage` bullet, with the route row pointing there.
  - Applied, mr-review: the times as the plan gives them (the no-bench loads before and after; Zen after's 3 runs and 6; "in 3 of 6 renames"; "some renames had not shown after 3 s"); "in Chromium" for the 30 to 100 ms per request, and Zen's M23 misses beside Chromium's; the placeholder height in each browser; the cost past 2,000 cards; a verb in the brief's sentence; "sections 4 and 6"; the M23 "every case shows" line limited to M23's own check.

## Gate (01/12/2026)

The Zig gate over items 1 to 5 (`mr-review`, a `STYLE.md` pass and a `TIGER_STYLE.md` pass) and the web gate over items 6 to 10 and 12's web docs (`mr-review` and a `WEB_STYLE.md` pass), each in its own subagent, over `git diff main...HEAD`. The branch was rebased onto main before the gate's commits (9bbdf63, then 64f8f57); the item commits' hashes changed with it.

- Round 1, server, applied:
  - mr-review: `server/BRIEF.md` names `list_column_first`, the `first=` read's pages in their own transactions, the page limit on `list_column`, and the operation with no MCP tool; a route test on 2,001 tickets that `first=2000` stops at the cap, 20 pages joined, with the cursor on the 2,000th (the test board's answer buffer is now 512 KiB); the log line for a page that fails mid-answer names the column's parent and stage.
  - STYLE.md: nothing found. Its side note and mr-review's nit, applied: `Page.next_cursor()`, in place of the same unwrap in three places.
  - TIGER_STYLE.md: the joined test writes its JSON with `answer.options`, not the library's defaults; the operations test uses one name for the page's card count.
  - Kept: `column_read.zig` stays its own file (both STYLE.md passes found it fits Rule 1.3's case for a union; mr-review left it to the operator, and the reason, a different concern from the cursor's text, is the file's own).
  - Deferred (as before this change, mr-review): a client that reads its answer slowly holds a request thread for up to 10 s a write; a 400 KB answer gives it more writes to do so.
- Round 1, web, applied:
  - mr-review: one `stuck` rule for every column and decisions page read (the column re-read's first cards and pages, and the decisions pane's), in place of three copies (the sidebar's re-read keeps its own check, on the comments it holds after the merge, which also catches a page of comments it already holds); the `readFirstCards` comment re-wrapped and says it is null when nothing is shown; the TicketCard comment within 100 columns; `web/BRIEF.md` gives the cap.
  - WEB_STYLE.md: no rule broken; its two layout points are the two comments above.
  - Not applied: computing `wantedAgain` once for both functions, and keying `FirstCards.pages` by column (mr-review's spec pass, optional): each is a second shape for one value the two functions already share through `columns` and `shown`.
- Checks: `zig build test` exit 0 before the round's fixes (7 min 45 s); `zig build test-store test-api` exit 0 after them. `npm run check`: 0 errors, 0 warnings. `npm test` before the fixes: 52 files, 1,094 tests pass; 7 files never started, as vitest's workers timed out at a load average near 180. After the fixes: `zig build test-mcp` exit 0; `npm test` 59 files, 1,404 tests pass (69 s).
- Round 2 (on round 1's fixes), applied:
  - TIGER_STYLE.md: `next_cursor` asserts the cursor is on the last card given, as `assert_limited` does; the test board's comment says why its answer buffer is 512 KiB; the cap test's comment says what it checks, not "20 pages joined" (mr-review's nit and STYLE.md's note too); `format_arguments`, not `column_named`.
  - mr-review, web: a comment on why the sidebar's re-read keeps its own check, and this record's round 1 line corrected to say so.
  - STYLE.md and WEB_STYLE.md: nothing found.
- Round 3 (on round 2's fixes and the rebase onto cee13cd, whose one conflict kept main's `search_row_count_max` beside the 512 KiB test buffer): server, nothing found in all three passes, so the Zig gate is passed. Web: WEB_STYLE.md found nothing; mr-review passed, with two nits.
  - Applied: the sidebar comment in three short sentences (both web passes named it).
  - Not applied: the fake's search cap checks its range with `Number.isInteger` and a negated condition, where this branch's count uses `Number.isSafeInteger` and a named check. The search cap is main's (M22a.27), outside this ticket.
- Round 4 (web, on the comment alone): nothing found in either pass. The web gate is passed.
- Checks on the result (rebased onto cee13cd, head e502776 less its comment): `zig build test` exit 0 (3 min 8 s); `npm run check` 0 errors, 0 warnings; `npm test` 59 files, 1,424 tests pass (33 s).
- Item 11 again, on a clean build of 3868003 (round 1's fixes; rounds 2 to 4 changed only asserts, comments and a name), on a fresh copy of the one-level file, debugging ports 9417 and 9418, with fresh copies for the bench. The machine was quieter this time (load 4 to 19):

  | Case | Chromium | Zen |
  |---|---|---|
  | No bench (load 4 to 12) | 38 to 66 ms, all pass | 48 to 121 ms, all pass |
  | During a bench run (load 7 to 19) | runs 1 and 3 to 6 at 1,950 cards: 52 to 138 ms, all pass; run 2 scrolled to 2,050 cards: 191 ms and 355 ms (one over) | 62 to 84 ms, all pass |

  - The other lines passed in every run.
  - Run 2's scroll loaded one page more than the check asks (2,050 cards, then 2,100 kept). Past the cap, the re-read is the 2,000-card read and then a page after it, one after the other, and a render of 2,100 cards: the decided behaviour past the cap, at 21 pages, not the done-when's 20. The operator is asked about the cap (report at the gate).
- Result: every round's findings applied or recorded, the last round of each half finding nothing new; the suites pass; the done-when is met in Chromium and Zen at 20 pages under the bench's load, in each of 3 runs (5 in Chromium), at load 7 to 19. In item 11, at load 50 to 63, Zen missed one line of 6 by 6 ms. Gate passed; TL-272 waits for the operator's sign-off.

## Decided (the operator may change any of them)

- **`first=n`, not a count after a cursor.** It keeps the query's rule of
  one name per request, and as it needs no cursor, the column reads go
  side by side with the level read: one round trip, not two. Under load in
  Chromium each round trip costs 30 to 100 ms.
- **The cap is 2,000 cards** (20 pages, about 400 KB). It covers the deep
  case in one request, and keeps one answer to about 10 to 20 ms of a
  request thread on the one-level file (the plain client's 20 reads took
  13 to 18 ms in all). A column shown further goes on with 100-card pages.
- **Page by page on the server, each in its own read transaction.** The
  route reuses the worker's `ColumnPage` slot, so no fixed memory grows,
  and the cursor rules of design section 4 cover the joins, as they do for
  the 20 requests today. One transaction for all pages would need the whole
  answer in memory, or socket writes inside the transaction.
- **MCP does not change.** Agents read 100 cards at a time with
  `list_column`; nothing there re-reads a deep column (Web 1.4, build only
  what is needed now).
- **The bench does not change.** Its `Rereader` is an upper bound for a
  normal page's re-read; the browser check times the deep case end to end.
- **(a) and (b) are left out.** With (c), they save only another 5 to 10 ms
  quiet, for a new function and a change to the `{#each}`.
- **`live-real.mjs` does not change.** Its deep case already times this.

## Real decisions for the operator (answered 01/12/2026: both as recommended)

1. **Scope.** Recommended: option 1 as `first=n` and option 3's (c)
   (items 1 to 13).
   - Why: in Chromium under load, 206 to 950 ms of the miss is the 20
     round trips, and only option 1 removes them; the render (110 to 135 ms
     under load) is then most of what is left, and (c) cuts it to 43 to
     50 ms with two lines of CSS. Expected 50 to 130 ms, against 346 to
     986 ms today.
   - Option 1 only (items 1 to 9, 11 to 13): the render stays 110 to
     135 ms under load, so a run with slow reads can still miss 200 ms.
   - (c) only (items 10 to 13, web only): Chromium under load still took
     676 to 2,017 ms in every run, so the done-when is not met.
   - Option 1, (c), and also (a) and (b): another 5 to 10 ms, for more code
     in `level.ts` and `Column.svelte`.
   - The cost of (c) the operator may see: a card the page has loaded but
     never drawn takes the estimated height until it scrolls into sight, so
     the scroll bar's thumb can shift a little as such cards first show.
2. **The load for the done-when.** Recommended: the bench's load mix as
   written (a `zig build bench` run on the full-size board, its 10 clients
   for 60 s, with the check run during it), with the load average recorded;
   and the 12 busy processes as a harder case, recorded but not a pass
   condition.
   - Why: it is the load the done-when names, and the one the targets in
     design section 4 are measured at. During one bench run the load
     average was 21 to 23, and main already passed then (110 to 159 ms).
     The M23 gate's misses came at load 12 to 64 from other work on the
     machine, which the 12 busy processes stand in for (load 33 to 43).
   - The other way: the 12 busy processes as the pass condition. It is
     reproducible and harder, but a single stall of about 1 s (seen once
     in each browser, with one request or twenty) would fail a run for a
     reason this ticket does not touch.
