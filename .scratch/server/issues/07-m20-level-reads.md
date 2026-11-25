# M20: the page reads one level at a time

Type: task
Labels: wayfinder:task
Mode: HITL
Status: resolved (signed off by the operator on 25/11/2026)
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: 06 (M18, signed off), 08 (M19, signed off 24/11/2026)

## Goal

The page reads only the level it shows, a page at a time, so a board of 1,000,000 tickets opens as fast as a small one. `Api` gains `getLevel`, `listColumn` and a paged `listComments`, in the fake and over HTTP. The page shows each column's first 50 cards and its total count, and loads 100 more when the operator scrolls within 10 cards of a column's end. The comments sidebar loads 50 comments at a time. `types.ts` and the fake take the limits from design section 4. The temporary whole-board routes, `GET /api/board` and `GET /api/comments`, go from the server.

Done when (design section 10):
- `npm run check`, `npm test` and `zig build test` pass, with the contract suite green against both `Api`s for the new reads.
- In Chromium and Zen, against the built server: a level with 5,000 tickets in one column opens with 50 cards and the count 5,000, and scrolling loads further pages to the end; a drop among loaded cards lands where it was dropped, and stays there after a reload; the sidebar of a ticket with more than 50 comments loads the rest when scrolled. The run is recorded on this ticket.
- `GET /api/board` and `GET /api/comments` answer `400`, as any unknown `/api` route does (design section 6). *Changed on 24/11/2026 from `404`, decided by the communication agent: a special case for the two paths would add code for nothing.*
- The gate is passed: server items get `mr-review`, `STYLE.md` and `TIGER_STYLE.md`; web items get `mr-review` and `WEB_STYLE.md`; each in a separate subagent. M20 is resolved only after the operator signs it off.

## The shapes (from design sections 4 and 6, built on the server in M16)

- `TicketCard`: the `Ticket` without its description, plus `progress: { backlog, todo, in_progress, done }` (its sub-tickets by stage), `commentCount` and `rank` (the position key; clients only compare it).
- `Level`: `{ trail: [{ id, name }], parent: Ticket | null, columns: { <column>: { count, cards, next } } }`. The trail runs from the top down to the parent and is empty at the top. A column gives its first 50 cards.
- `ColumnPage`: `{ cards, next }`, the next 100 cards. `next` is an opaque cursor, or null at the end.
- `CommentPage`: `{ comments, next }`: the ticket's comments and those of every ticket under it, newest first, 50 at a time. `next` is the last comment's ID for `before=`, or null. *Added for M19 (decision A):* each comment in a page also carries `ticketName`, the name of the ticket it was written on.
- *Added for M19 (decision B):* `Level` also carries `parentCommentCount`: the comments on the parent and on every ticket below it, kept by the server, not counted on each read; null at the top level, which has no Comments button. Shape: `{ trail, parent, parentCommentCount, columns }`. Only comment pages carry `ticketName`; the comment that adding one answers with stays `{ id, ticketId, text, at }` (names agreed with work-server, 24/11/2026).

## Test seams (to approve)

- **Pure logic** (Vitest, Node): the fake's limit rules as functions of counts, so a limit of 1,000,000 is tested at its edge without a million tickets; the page's level state (`lib/board/level.ts`): how each change's answer and each new page change what the page holds. Cheap and exact. They miss the components and the server.
- **The answer checks** (`types.ts`, Vitest): `isTicketCard`, `isLevel`, `isColumnPage`, `isCommentPage`, each with a case that fails for each rule, as M18's gate asked.
- **`http-api.ts` with a stub `fetch`**: each new request's path, query and answer, as in M18.
- **The contract suite**: the new reads on the fake and on the server, from an empty board: counts, the first page, paging a column of 260 cards to its end, paging 120 comments to their end, the trail, and the refusals. It catches every difference between the two. Paging while tickets move stays a server test (decision 3).
- **Component tests** (jsdom, the fake `Api` through `PageWithApi`): the board, the columns, the cards and the sidebar on level data. Paging on scroll needs a browser's `IntersectionObserver`, which jsdom lacks: the tests stub it with one the test triggers, so they prove "near the end loads the next page", not the browser's scroll maths.
- **Server**: the removal of the whole-board routes and reads, at the M16 seams (`api.request.handle` route tests, the store tests, the query-plan test).
- **The browsers**: by hand in the last item, for real scrolling and real drops.

## Plan

Limits and the contract's shapes:
- [x] 1. **The new limits.** `types.ts`: `ticketsMax` 1,000,000; `subTicketsMax` and the code `sub_ticket_limit` removed; `commentsMax` 10,000,000; `ticketCommentsMax` 10,000 (comments on one ticket itself). The fake checks them through small functions of counts (`ticketLimitReached(count)` and the like), tested at each limit and one past it; its own limit tests that built full boards go. The page's limit messages (`edits.ts`) follow.
- [x] 2. **The seed and its test.** `seed.ts` drops its 64-sub-ticket case (that limit is gone). `seed.test.ts` checks seed names with the shared `isTicket` instead of its own `isCleanText`, which used `String.trim()` and so was stricter than the API (deferred at M18.3a).
- [x] 3. **The level shapes.** `TicketCard`, `Level`, `ColumnPage` and `CommentPage` in `types.ts`, each with its answer check (`isTicketCard`, `isLevel`, `isColumnPage`, `isCommentPage`). Tests: a whole value passes; each field wrong or missing fails. *For M19's decisions:* `Level.parentCommentCount` and each paged comment's `ticketName` (see the shapes above).

The fake:
- [x] 4. **`getLevel` in the `Api` and the fake.** `api.ts` gains `getLevel(parent)`. The fake builds it from its board: the trail, the parent, and for each column its count, first 50 cards (progress and comment count counted from the board, `rank` from the place in the column) and a cursor. Tests: the top level, a ticket's level, an empty column, a column of 51, `invalid_id` and `not_found`.
- [x] 5. **`listColumn` in the `Api` and the fake.** The next 100 cards after a cursor. The fake's cursor is how many cards came before (decision 3). Tests: paging 260 cards to the end; a cursor that is not one the fake gave is malformed.
- [x] 6. **Paged `listComments` in the `Api` and the fake.** `listComments(ticketId, before)`: the ticket's and its sub-tickets' comments, newest first, 50 at a time. Tests: 120 comments paged to the end; the roll-up from a sub-ticket; `invalid_id`, `not_found`, a `before` that is not a comment ID.

The HTTP `Api`:
- [x] 7. **The new requests.** *Built in items 4, 5 and 6, each with its request (see M20.4).* `getLevel` (`GET /api/levels/top` or `/api/levels/{id}`), `listColumn` (`…/columns/{column}?after=`) and `listComments` (`GET /api/tickets/{id}/comments?before=`), with the cursor and the comment ID encoded in the query, and each answer checked. Stub-fetch tests: each request and each wrong answer.

The contract suite:
- [x] 8. **Contract: level reads.** On both targets: the counts and first cards of each column, a card's progress and comment count, the trail and parent at depth 3, ranks rising down a column, paging 260 cards to the end with nothing skipped or repeated, an empty column, and the refusals in order. The helpers that read the board through `listTickets` move to `getLevel` and `listColumn`.
- [x] 9. **Contract: comment pages.** On both targets: 120 comments over a ticket and its sub-tickets, paged newest first to the end; the refusals in order.

The page:
- [x] 10. **The level state.** `lib/board/level.ts`: what the page holds of one level (trail, parent, and per column its count, loaded cards and cursor), and one pure function per change: a created ticket (added only when Backlog is loaded to its end; the count always), a changed ticket (its card keeps progress and comment count), a move (placed at the index the page asked for, the two counts moved by one), a removal, and a further page (added at the end, a card already shown is skipped). Tests for each.
- [x] 11. **Cards and columns on level data.** `Board`, `Column` and `TicketCard` take the level's cards: progress and the comment count come from the card, and each column's header shows its total count. A move to another column's bottom (Alt and an arrow) sends that column's total count as the index, so it lands at the true bottom. The component tests follow.
  - *Changed for M19:* `ProgressBar` takes counts by stage (a card's `progress`, or the level's column counts), not a list of sub-tickets. A drop on a stage tab (M19.14b) goes to the true bottom too: the column's total count, as Alt and an arrow. The stage tabs (M19.13) show the columns' total counts, not the loaded ones. "No tickets" shows when a column's count is 0, not when nothing is loaded. On a phone only the chosen stage's column shows; a group move takes only the selected cards shown (gate round 1).
- [x] 12. **The page reads a level.** `+page.svelte` calls `getLevel` for the open level (the top, or the ticket in the address) each time it opens, and applies each change through `level.ts`. `TicketView` takes its ticket and trail from the level. A failed read shows "Something went wrong loading the board." Tests: the top, a ticket's level, a reopened level reads again, a failed read.
  - *Changed for M19:* the header's trail (`PageHeader`, names with IDs) comes from `trail`; the open ticket's name, dates and description from `parent`; the header progress bar (M19.14a) and the meta line's "N sub-tickets" from the columns' counts; the tab title from `parent`'s name. An address naming a ticket that `getLevel` answers `not_found` for shows all tickets with no word, as M19 does for an unknown address.
- [x] 13. **Columns load on scroll.** A column watches its tenth card from the end (`IntersectionObserver`, an `$effect` that reaches outside Svelte, Web 3.3); when it shows and there is a cursor, the page calls `listColumn` once and adds the page. Tests with a stubbed observer: near the end loads once; no cursor, no request; a failed page shows the page's message and can be tried again.
  - *Changed for M19:* the observer's root is the column's own list, which scrolls inside a window-high board (M19.6), not the window; on a phone only the shown stage's column pages, and a stage chosen by its tab loads its first page from the level as the others do.
- [x] 14. **The sidebar pages its comments.** The sidebar reads the first 50 comments when it opens, and loads the next 50 when its oldest loaded comment comes into view (decision 2). Adding a comment puts it in place, removing one takes it out. Tests with a stubbed observer.
  - *Changed for M19:* a sub-ticket's comment says "on <name> <ID>", and the Comments button says "Comments N" with the count of the ticket's comments and those below it; with level reads the page has neither the names of tickets it has not loaded nor that count. Both wait on the operator (restart decisions A and B below). The sidebar keeps M19's other behaviour: below the header, Markdown text, a press outside closes it, the unsent comment is kept.
- [x] 12a. **Live reload reads the level** (new for M19's R1 to R5). On each `watch` call the page reads the open level again with the pages it has loaded: `getLevel`, then `listColumn` for each column as far as it was loaded, and the sidebar's loaded comment pages when it is open. Cards are keyed by ID, so nothing remounts: open editors, the fold, the selection, the open sidebar and each column's scroll stay. R3's rules carry over: at most one re-read under way and one queued, and a re-read under way when the page applies a change is dropped and done again. When `getLevel` answers `not_found` for the open ticket, the page says "TL-n was removed elsewhere." and goes to all tickets (as M19 does). Tests with a stub `watch`, as M19's `live-reload.svelte.test.ts`: a card added elsewhere shows in a loaded column; a column loaded to its third page keeps all three; an open editor keeps its text; a burst makes two re-reads; the open ticket removed elsewhere.
- [x] 15. **The whole-board reads go from the web.** `listTickets` and the whole-board `listAllComments` (renamed from `listComments` in item 6) are removed from `Api`, the fake and `http-api.ts`, with anything only they used.
  - *Changed for M19:* M19's re-read (R3) used them; item 12a moves it to level reads first. `watch` and its tests stay as they are.

The server (server reviews):
- [x] 16. **The whole-board routes go.** `GET /api/board` and `GET /api/comments` are removed from `api.route` and `api.routes` (with `BoardStream`); both answer `400`, as any unknown `/api` route does (decided 24/11/2026; the plan first said `404`). Route tests follow.
- [x] 16a. **Comment pages carry the ticket's name** (decision A, added 24/11/2026). The store's paged comment read joins each comment to its ticket by primary key and gives `ticketName`; the HTTP route and MCP's `list_comments` give it. Tests: a page over a ticket and its sub-tickets names each comment's ticket; the query-plan test allows no scan.
- [x] 16b. **A rolled-up comment count** (decision B, added 24/11/2026). A count per ticket of the comments on it and every ticket below it, kept in the same transaction as the `comment_rollup` rows (at most 32 changes per comment added or removed, and taken off up the trail when a ticket is removed with its comments); a migration fills it for an existing board; the counts check covers it. `getLevel` gives it as `Level.parentCommentCount`, null at the top level. Tests: add, remove and remove-with-ticket at depth 1 and 32; the migration; the counts check.
- [x] 17. **The whole-board reads go from the store.** `store.levels.list_all_tickets` and `list_all_comments`, their statements, `BoardTooLarge`, `whole_board_count_max`, and the query-plan test's two allowed full scans. Tests follow; the query-plan test then allows no full scan of `tickets` or `comments`.

Docs, live check and gate:
- [x] 18. **Docs.** Design section 6 (the routes table, the temporary routes, the swap notes) and section 4's note on M20; `web/BRIEF.md`, `README.md`, `MILESTONES.md` and `CHANGELOG.md`; `server/BRIEF.md` and `MILESTONES.md`. No style guide changes without the operator.
  - *Changed for M19:* also the live reload notes (design section 5 and `web/BRIEF.md`: a change re-reads the open level and its loaded pages, not the whole board), and the Web 4.1 amendment the operator approved (decision 1), written in `WEB_STYLE.md` with its date.
- [x] 19. **The board in two browsers.** *Changed for M19:* at 1440×900 and 390×844 in both browsers, as M19 checks; the browser checks in `.scratch/web/checks` run again (`scenario.mjs` reads the server's state through `GET /api/board`, which goes, so it reads levels instead); `tab-drop.mjs` drops on a tab of a stage with more cards than are loaded and checks the card is at the true bottom; a change from a second client shows on the open level within about a second, with a column scrolled to its third page kept. The built server on a new file, filled through the API: a top level with 5,000 tickets in Backlog, a ticket with 120 comments over it and its sub-tickets. In Chromium (CDP 9333) and a separate headless Zen (own profile, `-no-remote`, BiDi 9334): the level opens with 50 cards and the count 5,000; scrolling loads pages to the end; a card dragged between two loaded cards lands there and stays after a reload; the sidebar loads all 120 comments when scrolled; one change in each of create, edit, move, comment and remove still works. `GET /api/board` gets `404`. Recorded on this ticket.
- [ ] 20. **The gate.** As in `CLAUDE.md`, until a round finds nothing new. Stop at "gate passed" for the operator's sign-off.

## Server items 16a and 16b, in small items (work-server, 24/11/2026)

Each item gets `mr-review`, `STYLE.md` and `TIGER_STYLE.md` in separate subagents, its findings applied, and its own commit (`M20.16a.1: ...`). Results go under "Item reviews" below and on TL-71 (16a) and TL-72 (16b). The JSON names are the ones agreed with work-3256 (cb73d07).

Test seams: the store tests on a temporary file (exact rows and counts, `testing.expect_counts` after each change); the query-plan test (every statement, no scan); `api.answer` (exact JSON text); the route tests through `api.request.handle`; the MCP contract suite (each tool against its route, on two boards made the same way); the migration tests (a file at version 3 with comments, migrated).

16a, comment pages carry the ticket's name:
- [x] 16a.1. **The store's page names each comment's ticket.** `levels.CommentPage` holds, per comment, the `Comment` and its ticket's name (one type, `PageComment`, so the two cannot get out of step). `comment_page_first` and `comment_page_after` join `ticket` on its primary key. Tests: a page over a ticket and two sub-tickets names each comment's own ticket; the query-plan test finds no scan.
- [x] 16a.2. **The page's JSON.** `answer.comment_page` writes each comment as `{ id, ticketId, ticketName, text, at }`; a single comment (`POST`'s answer) stays `{ id, ticketId, text, at }`. MCP's `list_comments` uses the same writer. Tests: the exact JSON of a page.
- [x] 16a.3. **Route and contract.** A route test: `GET /api/tickets/TL-1/comments` on a ticket with a sub-ticket's comment gives that sub-ticket's name. The MCP contract case for `list_comments` uses a page with a sub-ticket's comment, so route and tool agree on `ticketName`.

16b, the rolled-up comment count:
- [x] 16b.1. **Migration 4.** `ticket.comment_total`: the comments on the ticket and on every ticket below it, filled for an existing board from `comment_rollup` (one row per comment and ticket on its trail). Tests: a new file; a file at version 3 with comments at depth 1 and 3 migrates to the right totals; the schema snapshot.
- [x] 16b.2. **The counts check.** A check that each ticket's `comment_total` is its count of `comment_rollup` rows; a damage case that only it finds.
- [x] 16b.3. **Adding a comment.** Each roll-up row `add` writes also adds 1 to that ticket's total, in the same transaction. Tests: add at depth 1 and 32, then the counts check.
- [x] 16b.4. **Removing a comment.** The totals of the tickets on the comment's roll-up rows go down by 1 before the cascade takes the rows. Tests: remove at depth 1 and 32, then the counts check.
- [x] 16b.5. **Removing a ticket with comments.** Each ticket above it loses the removed ticket's own comment count (it has no sub-tickets, so that is all its comments). Tests: remove a ticket with comments at depth 1 and 32, then the counts check.
- [x] 16b.6. **The level gives it.** `levels.Level.parent` is a `?LevelParent { ticket, comment_total }` (one optional, so the count is null exactly at the top; built so in place of a separate `parent_comment_count`), read in the level's snapshot; `answer.level` writes `parentCommentCount` after `parent`. MCP's `get_level` uses the same writer. Tests: the store level at the top and under a ticket with comments below it; the exact JSON; the MCP contract case for `get_level`.
- [x] 16c. **Docs.** Design sections 3 (schema: migration 4) and 6 (the shapes: `Level.parentCommentCount`, a comment page's `ticketName`); `server/BRIEF.md`.

## Out of M20

- The event kinds and applying events by `rank`: M22 (scope decided after M21's bench). Until then the page re-reads on M19's `changed` (item 12a) and does not keep `rank` (a card it makes itself after a change has none to keep).
- Proof of scale: M21.

## Decisions for the operator

1. **Counts kept in step on the page.** Recommended: amend Web 4.1 so the page may also move a column's count by one after a create, a move between columns or a removal.
   - Each count follows from the server's answer to that change, and it is what the header shows.
   - Today 4.1 allows only one local change, placing a moved ticket. Without the amendment, the page must read the level again after each change, which loses every loaded page and scrolls the operator back to the top.
   - This is a change to `WEB_STYLE.md`, so it is the operator's.
2. **The sidebar's order.** Recommended: keep it as it is now, oldest at the top and the box at the bottom like a chat, and load older comments when the operator scrolls near the top.
   - The look and reading order stay as the operator knows them; only the loading changes.
   - The server pages newest first, so the page reverses each page it shows.
   - The other choice: newest at the top, loading more at the bottom. That is simpler (no reversing) but changes how the sidebar reads.
3. **The fake's cursor.** Recommended: the fake's cursor is a plain count of the cards already given.
   - The fake is only for tests now. If tickets move between two of its pages, it may skip or repeat one, which the server does not (design section 4).
   - The contract suite pages static columns only; paging while tickets move is already a server test (M14).
   - The other choice: the fake keeps position keys like the server, which is about as much code as the server's `rank` module, for tests that do not need it.
4. **The fake's limits.** Recommended: the fake checks its limits through small functions of counts, tested at each edge with numbers.
   - A fake board of 1,000,000 tickets in `localStorage` is too big to build in a test.
   - The other choice: a limits argument to `createFakeApi` that only tests use, which Web 1.4 asks against.

Decided here (the operator can change them):
- `getTicket` is not added to the web `Api`: `getLevel` already gives the open ticket and its trail, and nothing in the page needs it (Web 1.4). The route stays for MCP.
- `rankBytesMax` is not added to `types.ts`: the page does not use it until M22.
- A created ticket shows only when Backlog is loaded to its end; otherwise only the count changes, as the ticket sits past the loaded cards.
- A further page skips cards already shown, as a card moved to the end of the loaded run can come back in the next page.

Split (24/11/2026): work-3256 builds the web items (1 to 15, 12a, 18, 19) and runs the web half of the gate; work-server builds the server items (16, 16a, 16b, 17) and runs the server half. Order between them: 16a and 16b land before item 14 (the sidebar uses `ticketName`) and item 12 (the page uses `Level.parentCommentCount`) rely on them against the server; items 16 and 17 remove the whole-board routes and reads only after item 15 stops the web using them.

Risks:
- Items 16, 16a, 16b and 17 change `server/`; work-server builds them, and each agent commits only its own paths.
- `npm test` builds `server/` (M18). While items 16 and 17 are in progress, the web tests need the server to compile.

## On the live board

The plan is also on the operator's board (server on 127.0.0.1:4180, `~/.local/share/kanban/board.db`), asked by the operator on 24/11/2026: open it at http://localhost:4173/#TL-2.
- TL-2 "Kanban" (Backlog): the project, with the repo and the design.
- TL-3 "M20: level reads" (Backlog since 24/11/2026; it was To do): the goal, done when, seams and decisions. It moves to In progress when coding starts, and to Done only after the operator's sign-off.
- One sub-ticket per plan item, in Backlog, each with the item's detail, seam and reviews: items 1 to 20 are TL-4 to TL-23 (item n is TL-(n+3)). Item 12a (added for M19) is TL-70, after TL-15; items 16a and 16b are TL-71 and TL-72, after TL-19. TL-3 and the changed items (TL-14 to TL-18, TL-21, TL-22) carry a "Changed for M19" note.
- While M20 runs: an item's ticket moves to In progress when it starts and to Done when it is committed, with a comment giving the commit and the review results.

## Changes for the UI pass (M19)

On 24/11/2026 the operator put a UI pass first. It became M19, and this milestone became M20 (the later milestones moved up by one: proof of scale is M21, live updates M22). This plan was approved before the UI pass, so these items must change once M19 lands. The changes go to the operator with this plan's restart:
- **Item 11 (cards and columns on level data):** M19's cards already show progress as text and a comment count, computed from the whole board; here they take `progress` and `commentCount` from the `TicketCard` instead. M19's columns scroll on their own inside a window-high board, and on a phone only the chosen stage's column shows.
- **Item 12 (the page reads a level):** M19's header trail and the details panel's sub-ticket count come from the whole board; here they come from the level (`trail`, and the columns' counts).
- **Item 13 (columns load on scroll):** the observer's root is the column's own scroll box (M19), not the window; on a phone, only the shown column pages.
- **Item 14 (the sidebar pages its comments):** M19's sidebar marks a sub-ticket's comment with that ticket's name. A comment page gives only `ticketId`, and with level reads the page no longer has every ticket's name. A decision for the restart: the server adds the ticket's name to each comment in a page, or the page shows the ID alone for tickets it has not loaded.
- **Item 19 (live check):** at both sizes, as M19 checks them.

## Changes for M19, applied (24/11/2026)

M19 was signed off on 24/11/2026. The plan above now marks each item M19 changes with *Changed for M19*:
- **Item 11:** `ProgressBar` from stage counts; the tab drop and Alt with an arrow go to the true bottom (the column's total count); the stage tabs and "No tickets" use the total counts.
- **Item 12:** the header trail, the open ticket's details, the header progress bar, the "N sub-tickets" line and the tab title come from the level.
- **Item 13:** the observer's root is the column's own list; on a phone only the shown column pages.
- **Item 14:** the "on <name>" label and the "Comments N" count wait on restart decisions A and B.
- **New item 12a:** live reload reads the open level and its loaded pages, keeping pages and scroll; the open ticket removed elsewhere is read as `not_found`.
- **Item 15:** after 12a moves the re-read off the whole-board reads.
- **Items 18 and 19:** live reload docs; both sizes in both browsers, the existing browser checks moved off `GET /api/board`, the tab drop at the true bottom, a live change with a deep-loaded column.
- Unchanged by M19: items 1 to 10, 16, 17 and 20. Server items 16 and 17 still go through work-kanban before they start, as `server/` is shared.

## Restart decisions for the operator (24/11/2026)

A. **The "on <name>" label on a sub-ticket's comment.** A comment page gives each comment's `ticketId` only, and with level reads the page no longer has every ticket's name.
   - **(a) Recommended:** the server adds the ticket's name to each comment in a page (`ticketName`). It is one primary-key lookup per comment, 50 per page, so it costs little at any board size. The label stays as the operator approved it in M19, and MCP's `list_comments` gets the names too. It adds a server item (16a) and a contract case.
   - (b) The page shows the ID alone ("on TL-6") for any ticket it has not loaded, and the name for those it has. No server change, but the label changes with what happens to be loaded, which reads as inconsistent.
B. **The count on the Comments button** ("Comments 26": the open ticket's comments and those of every ticket below it). The server keeps each ticket's own comment count, not this rolled-up one, and counting it on each read would scan the subtree.
   - **(a) Recommended:** the server keeps a rolled-up count per ticket, updated in the same transaction as the `comment_rollup` rows (at most 32 rows per change, which it already writes), and `getLevel` gives it with `parent`. The button keeps M19's look. It adds a server item (16b), a migration and the counts check.
   - (b) The button shows the open ticket's own comment count, from the data the page has: cheap, but the number no longer matches the sidebar, which shows the comments below it too.
   - (c) The button shows no number. Simplest, but it loses information M19 gave.

Answered on 24/11/2026 (through work-kanban, decided by the communication agent): **A (a)** and **B (a)**. Server items 16a and 16b are in the plan.

Decided here (the operator can change them):
- Live reload re-reads every page already loaded (item 12a), not only the first, so a change never shortens a column the operator scrolled; the cost is one request per loaded page per change, with R3's queue keeping a burst to two re-reads. M22 can replace this with events.
- The tab drop and Alt with an arrow send the column's total count, so both reach the true bottom with pages not loaded.
- Board items for 16a and 16b are added only once decisions A and B choose (a).
- **M20.1 and M20.2** (one commit: item 1 cannot compile without item 2's seed change; mr-review, WEB_STYLE.md):
  - `ticketsMax` 1,000,000; `subTicketsMax` and `sub_ticket_limit` gone; `commentsMax` 10,000,000; `ticketCommentsMax` 10,000, which gives `comment_limit` as the server does. The fake checks them through `ticketLimitReached`, `commentLimitReached` and `boardCountsFit`, tested at each edge; its full-board limit tests are gone. The `comment_limit` message names both limits.
  - Decided: the seed keeps its ticket with 64 sub-tickets, as a plain count, not a limit: removing it would renumber every later seed ticket that many tests name (TL-118, TL-119, the next ID TL-120), and it still gives a column that scrolls. The seed test checks tickets with the shared `isTicket`.
  - WEB_STYLE.md: a test that only a ticket's own comments count toward its limit (7.1); a comment made a sentence (6.2).
  - mr-review: pass; nits applied (a helper's comment, the count check in `isBoard`, a test name, import order).
- **M20.3** (mr-review, WEB_STYLE.md):
  - `TicketCard`, `TrailStep`, `ColumnPage`, `LevelColumn` (a `ColumnPage` with a count), `Level` (a union: the top level, or a ticket's level with `parentCommentCount`), `PagedComment` and `CommentPage`, with `isTicketCard`, `isLevel`, `isColumnPage` and `isCommentPage`. Checked against the live server's level: its cards pass; its level passes once 16b adds `parentCommentCount`.
  - Decided: a card must not carry a description; a level's cards must be in their column and under its parent, its trail must end at the parent, and each count must cover the cards given; a rank is any non-empty text (`rankBytesMax` waits for M22); the tests stay in their own file, `level-shapes.test.ts`, with their fixtures.
  - WEB_STYLE.md: `LevelColumn` extends `ColumnPage` and its check reuses `isColumnPage` (2.1); the count-equals-cards edge (7.1); neutral fixture names (6.3).
  - mr-review: tests for a card under another parent, a malformed trail ID and each missing field; a comment cursor must be the page's last comment, as the server asserts.
- **M20.4** (mr-review, WEB_STYLE.md):
  - `getLevel(parent)` in `api.ts`, the fake and `http-api.ts`; `levelPageCards` (50) in `types.ts`.
  - Decided: the HTTP side of each new read is built in its own item (here, 5 and 6), as `http-api.ts` must implement the whole `Api` to compile; item 7 keeps what is left. The fake's first cursor is "50" (a count, decision 3); its rank is the card's index as 8 digits, so ranks sort as the column does.
  - WEB_STYLE.md: no findings.
  - mr-review: the HTTP side refuses an ID that is not a ticket ID (such as `top`, which the server reads as the top level) as `invalid_id` before sending, as the fake does; a test fixture the server could not give; a comment outside the family in the count test.
- **M20.5** (mr-review, WEB_STYLE.md):
  - `listColumn(parent, column, after)` in `api.ts`, the fake and `http-api.ts`; `columnPageCards` (100). The fake's `levelColumn` reuses its `columnPage`; the HTTP side shares `levelPath` with `getLevel`.
  - WEB_STYLE.md: a test that `0`, the smallest cursor, starts the column (7.1); two comments made sentences (6.2).
  - mr-review: the `api.ts` comment says a cursor not in the API's form is malformed (both sides take any well-formed cursor); the HTTP side checks each card is of the column and level asked for and that the page holds at most 100; a test that a malformed cursor comes before a malformed ID; a comment on why `pathPart` runs first.
- **M20.6** (mr-review, WEB_STYLE.md):
  - Paged `listComments(ticketId, before)` in `api.ts`, the fake and `http-api.ts`; `commentPageComments` (50). Newest first over the ticket and every ticket under it, each with `ticketName`; a page of exactly 50 gives no cursor, as on the server.
  - Decided: the whole-board read is renamed `listAllComments` in every user, so the paged read has the planned name; item 15 removes it. Design sections 6 and 9 name it so.
  - WEB_STYLE.md: no findings.
  - mr-review: pass; nits applied (tests that a malformed cursor comes before a malformed ID and that paging goes on from a removed comment; `matching` for `newest`; an `expectMalformed` helper in the fake's tests).
- **M20.7**: nothing left; its three requests and their wrong-answer tests were built in items 4, 5 and 6.
- Order (24/11/2026): item 8's server target needs `Level.parentCommentCount` (16b), not yet in server/. Item 9 (needs only 16a, live) and items 10 and 11 run first; item 8 runs once 16b lands.
- **M20.9** (mr-review, WEB_STYLE.md): on both targets, 120 comments over a ticket, its sub-ticket and theirs, paged newest first to the end with each `ticketName`; a sub-ticket's page leaves out its parent's; exactly 50 gives a full page and no cursor; an empty page for a ticket with no comments and before the oldest; a malformed cursor before `invalid_id` before `not_found`.
  - WEB_STYLE.md: no findings.
  - mr-review: the exact-50 case checks the whole page; the empty-page case uses a ticket with no comments; the paging loop is bounded.
- **M20.10** (mr-review, WEB_STYLE.md):
  - `lib/board/level.ts`: `LevelState` (a `LevelHead`, now shared with `Level` in `types.ts`, and per column a count, the loaded cards without `rank`, and the cursor) and `levelFrom`, `withCreated`, `withChanged`, `withMoved`, `withRemoved` and `withPage`.
  - Decided: a move to just after the last loaded card shows the card where it was dropped (the page that brings it again skips it); further down it is only counted. A move of a card no longer shown changes nothing, as a re-read that finished first already shows it. A removal leaves `parentCommentCount` to the re-read after every change (item 12a). A created ticket is never added twice.
  - WEB_STYLE.md: the head union kept (2.2: `LevelHead`); `ShownColumn` derived from `LevelColumn` (2.1); the boundary move (7.1).
  - mr-review: a renamed parent renames the trail's last step; no duplicate created card; tests for the boundary, a move down its own column, a change to an unloaded card and the top level; one `shownCard` lookup; `shown` used for one meaning.
  - Deferred to item 13: the fake's cursor is an offset, so after a loaded card leaves its column the fake's next page skips one card until a re-read; the server's cursor does not.
- **M20.11** (mr-review, WEB_STYLE.md):
  - `Board`, `Column`, `TicketCard` and `ProgressBar` take the level's cards and counts (`LevelState`); headers and stage tabs show total counts; Alt with Left or Right and a drop on a stage tab go to the true bottom (the column's count); `stageCounts` takes counts by stage; `columnCounts` and `stageTotal` are shared.
  - Decided: until item 12 the page and `TicketView` build the level from the whole board with `levelOf`, moved from the fake into `tickets.ts` (the fake keeps using it). `levelOf` copies dates by hand: the page's board is Svelte state, which `structuredClone` cannot copy (it hung every page test). Alt with Up or Down moves only among loaded cards. "No tickets" shows when a column shows no cards and has none to load, which keeps M19's look while its only card is carried out. `TicketEditor` and `isOverdue` take only the fields they read.
  - Decided: until item 13 a column shows at most its first 50 cards; the operator's board has no column over 39, so nothing shows differently there. A group dropped just above the 50th card can split until item 12 keeps placed cards (`withMoved`).
  - WEB_STYLE.md: a stale comment.
  - mr-review: a drop below the last loaded card goes just after it, not to the true bottom (a `Place` of before, after the loaded cards, or the bottom); tests for that, a tab drop in the card's own stage (count minus one) and "No tickets" with cards to load; the unused `inStageOrder` export removed; comments made sentences.
- **M20.8** (mr-review, WEB_STYLE.md; run after 16b landed): on both targets, each column's count and first cards at the top and under a ticket, a card's progress and own comment count, `parentCommentCount` (null at the top, rolled up under a ticket), the trail and parent at depth 3, 260 cards paged to the end in order with ranks rising, and the refusals in order for `getLevel` and `listColumn`. `columnIds` reads pages.
  - Decided: the HTTP side refuses only the ID `top` locally (the server reads that path part as the top level); every other bad ID goes to the server, which refuses a malformed cursor before `invalid_id`. The earlier local check broke that order on the server target.
  - WEB_STYLE.md: an assertion that did not fit its test's name removed (7.1).
  - mr-review: test names for the `top` rule and a test that other bad IDs are sent; `listColumn` refusals with each target's own cursor; each column compared whole.
  - Deferred to item 15: other contract tests still read the board through `listTickets`.
- **M20.12** (mr-review, WEB_STYLE.md):
  - `+page.svelte` reads the open level with `getLevel` each time one opens and applies each change through `level.ts` (`send` gives a `PageChange`); `TicketView` takes its trail and sub-ticket counts from the level; an address that is not a ticket ID, or names a ticket no longer there, shows all tickets with no word; a ticket removed elsewhere while open says so; a failed read, or a failed read of a ticket being opened, shows "Something went wrong loading the board."
  - Decided: until item 14 the page still reads the whole board for the comments sidebar only: at the first read and after a change elsewhere, never on an open. Web 4.1 is amended here with the wording the operator approved (the plan had it in item 18), as this is the first item that needs it. `withCreated` changes nothing when the card is already shown. The edits tests compare the changed level with a fresh `getLevel` for each edit.
  - Decided: a card's own comment count after a comment is added or removed on that sub-ticket from the sidebar, and a Backlog count raised twice when a read lands between the server's answer and the page's change, are not kept in step locally: Web 4.1 allows only column counts, and over HTTP the change stream's re-read corrects both within a second.
  - WEB_STYLE.md: the address is checked with `isTicketId` before the read, so only `not_found` falls back and any `invalid_id` is a logged page fault (4.2).
  - mr-review: a failed read of a ticket being opened no longer leaves the old view under a new address; an open reads only the level; the open effect no longer tracks the page's data (it read again after each load); tests for these and for a late read dropped after another ticket opened; `readPage` named for what it reads; `withoutCard` in `level.ts`.
- **M20.13** (mr-review, WEB_STYLE.md):
  - A column watches its tenth card from the end (or its first, with fewer loaded), found by ID, with its own list as the root; when it shows, the page reads the next page with `listColumn` and adds it (`withPage`). No cursor, no observer. On a phone only the shown stage's column pages.
  - Decided: the page asks for each page once per level read (a key of the read, the column and the cursor), so a column read again from its first page can ask anew; a page that lands after another level opened, or after its column's cursor changed, is dropped. A failed page says "Something went wrong loading more tickets." (a read saves nothing) and that message goes once a page loads; the column asks again when its watched card next shows. The jsdom stand-in never fires; tests make their own with `stubObservers` (test-only).
  - WEB_STYLE.md: no module-level state in the stub (3.4: a factory per test); `parentNow` and `levelNow` (6.1); the list found by role (7.2); tests for fewer than ten loaded cards and for a page dropped after another level opened (7.1).
  - mr-review: the guard no longer stops a column paging after a re-read; the read message, cleared after a retry; the watched card found by ID, so a card fading out never counts; tests for the second page's watched card, a column read again while its page was under way, and a phone.
  - Recorded: the fake's offset cursor skips a card after a loaded card leaves its column, until a re-read (the server's keyset cursor does not); a re-read still resets columns to their first page until item 12a.
- **M20.14** (mr-review, WEB_STYLE.md; committed, published together with 12a so 4180 never loses live comments):
  - The sidebar reads 50 comments when it opens and the next 50 when its oldest loaded comment shows (`comment-pages.ts`: `CommentPages`, newest first; the page holds them beside the level). "on <name> <ID>" from `ticketName` (decision A); "Comments N" from `parentCommentCount` (decision B). The page reads no whole board any more.
  - Decided (WEB_STYLE.md 4.1, written rule): comments are never changed locally. After a comment is added or removed, or a ticket removed or renamed, the page reads the level again for the counts and the sidebar's pages again as far as they were loaded (the edit resolves after, so a comment just added is in place). Only the latest comment read is shown. The sidebar shows only pages read for its own ticket (`$derived`, Web 3.3), so another ticket's comments never show under it.
  - WEB_STYLE.md: no local changes to comment pages (4.1); a removed ticket re-reads the counts (4.1); no effect copying state (3.3); tests for a failed read, the last page and the boundary (7.1).
  - mr-review: a renamed sub-ticket's name in the sidebar; a stale first page never overwrites a newer read or a comment just added; the list keeps its place when an older page goes in above (checked again in browsers in item 19); one read message, dropped when stale; tests for each.
- **M20.12a** (mr-review, WEB_STYLE.md; published together with 14):
  - On each change elsewhere the page reads the open level, then each column again as far as it was loaded (side by side), then the open sidebar's pages as far as they were loaded, all within R3's queue. The level is applied only when its pages are in.
  - Decided: a column or a sidebar shown to its end is read to its end again, so something added there shows. A read that lands after a page was loaded by scrolling reads again, so a column never gets shorter under the operator; a scrolled page read before a level was read again is dropped. One sidebar read covers a burst whose changes all came before it.
  - WEB_STYLE.md: `parentShown` (6.1); `subTickets` and a full-sentence comment in the tests (6.1, 6.2); tests for a first page only, a column that got shorter and a failed page re-read (7.1).
  - mr-review: the races above, each with a test, and a change applied while further pages were read; the sidebar's re-read inside the queue; one `parentOf` in `level.ts`; `readLoadedPages`.
- **M20.15** (mr-review, WEB_STYLE.md): `listTickets` and `listAllComments` are gone from `Api`, the fake and `http-api.ts`, with `listOf`. The tests that read the whole board read levels instead: a ticket whole from its own level, each column's count, a ticket's comment page; the fake's tests also check its saved board.
  - WEB_STYLE.md: two comments made sentences (6.2); `emptyColumn` (6.1).
  - mr-review: the removal test proves the comments go, with the rolled-up count (and the fake keeps none in its storage); the `tickets.ts` header says what uses it now; an unused import, a seed check and a duplicate fixture.
  - work-server told it can start items 16 and 17.
- **M20.18** (mr-review; WEB_STYLE.md does not cover prose): design section 4 (the limits as made, the page sizes), section 5 (live reload re-reads the open level and its loaded pages), section 6 (the routes table, the swap note: `getTicket` not needed), section 10's M20 row; `web/BRIEF.md`, `MILESTONES.md` (the limits, an M20 row) and `CHANGELOG.md` (M20 under Changed). The Web 4.1 amendment went in with item 12.
  - Decided: `server/BRIEF.md` and `server/MILESTONES.md` change with work-server's items 16 and 17, which remove what they describe (agreed with work-server); the design's whole-board route row, its "temporary" bullets and the query-plan note on the two full scans are rewritten with items 16 and 17 too.
  - mr-review: `getTicket` in the routes table; no speed claim before M21's bench; item numbers; a long sentence split; line wrapping; plainer limits; no style-guide name in the changelog.
- **M20.19**: recorded in [`../../web/m20-browsers/README.md`](../../web/m20-browsers/README.md). In Chromium and Zen, on a board of 5,000 tickets: 50 cards and the count open in about 1.6 s; a change from another client shows in 55 ms with a third page kept; scrolling loads all 5,000 in order; a drag between loaded cards lands and stays; a phone tab drop goes to the true bottom; the sidebar loads all 120 comments. Every other browser check passes in both. `scenario.mjs` reads levels; `tab-drop.mjs` places its probe by count.
  - "The removed routes answer 400" passes in both browsers, run again after item 16 (f5744eb) on 25/11/2026.
  - Done when changed (24/11/2026, decided by the communication agent): the removed routes answer `400`, as any unknown `/api` route does, not `404`.

## M20 gate (web half)

**Round 1** (mr-review and WEB_STYLE.md reviews of `11e62ff..54dac77 -- web docs`):
- WEB_STYLE.md 4.2: the comment reads, a later level read and a failed first read showed a refusal as a generic failure; each now shows a refusal in its own words, and a read that works clears whatever a failed read said.
- WEB_STYLE.md 2.1: `TicketCard` derives its ticket fields from `Ticket`.
- mr-review: a sidebar re-read no longer drops an older page loaded by scrolling meanwhile (it reads again to it), and it reads back to the oldest comment shown, by comment number, so a comment added elsewhere never pushes one out; a page that adds nothing but gives a cursor stops the read as a fault; a failure for a sidebar or level no longer open says nothing; tests for re-reads with two pages and with all pages loaded, and for a page loaded during a re-read (`+page.svelte`).
- mr-review: `getLevel` answers must be the level asked for, each column a first page at most, and comment pages at most 50, as `listColumn`'s are checked; shared helpers for the scroll observer (`when-shown.ts`), a card that fits its column (`cardFits`) and empty progress (`noProgress`); the design's limits table names its old column "Before M20".
- Decided, not changed: `readsComments` beside `send` stays (one question per edit, read by the page); `levelFrom` and `levelOf` stay apart (one shapes a read for the page, the other builds a level for the fake); `+page.svelte` keeps its readers together, as each needs the page's state.

**Round 2** (mr-review and WEB_STYLE.md reviews of `54dac77..45e4503`):
- WEB_STYLE.md 7.1: tests that a level column and a comment page of exactly a page are taken; that a column page or a comment page that adds nothing but gives a cursor stops the read again and says so; and that a failure for a closed sidebar or a level no longer open says nothing.
- WEB_STYLE.md 6.2: two comments made sentences. Also `noProgressFault` (not the same name as `noProgress()`), `wantedAgain`'s comment says cards, and a test computes its oldest comment from the page size.
- mr-review: a failed sidebar re-read inside a level re-read was cleared at once (round 1's fix); the level's failure now clears before the sidebar is read. Messages carry where they came from: a read clears only a failure of its own kind, so a column page no longer hides "Could not refresh", and a read never clears an edit's refusal of the same words. The sidebar's re-read compares comment numbers both to read back and to keep a page loaded meanwhile, and a reopened sidebar reads only its first page again. A column page that repeats its cursor is a fault too. One `notTheShape` fault in `http-api.ts`; no magic `C-0`. Tests for each; a held read is awaited, not slept on.
- Decided (mr-review's design question): a read clears only a failure of its own kind; the operator keeps the "Could not refresh" warning until the level is read again.

**Round 3** (mr-review and WEB_STYLE.md reviews of `45e4503..cebb233`):
- WEB_STYLE.md 6.2: four comments made sentences; the message's comment sits with it again.
- mr-review: a change that works took away every message, "Could not refresh" too; now it takes away only an edit's refusal or a notice. A failed column page repeating its cursor had no test, and the edit-refusal test passed without its fix; both are real now. The fault text names a repeated cursor; `readComments`' comment says what it reads; held reads are awaited, not slept on; `showReadFailure` logs and shows a failed read in one place; `MessageSource` for `Said`.
- Decided (mr-review's design question, option b): a level read that works also takes away a failed column page, as it replaces every column; a failed read of comments shows only while the sidebar is open (`shownMessage`). "Could not refresh" stays as round 2 decided.

**Round 4** (mr-review and WEB_STYLE.md reviews of `cebb233..c97b381`):
- WEB_STYLE.md: no findings against a written rule; the two test catches say why they are harmless (4.4, borderline), and a comment is rewrapped.
- mr-review: the edit-refusal test now waits for its read to land (it passed without its fix); a page failure from before a newer read says nothing (a column page after the level was read again, an older comment page after the sidebar was read again); a failed comment read is taken away when the sidebar closes or its ticket changes, at those actions (no effect writes state), instead of being hidden; `readFailure` is one helper again; two wide comments rewrapped. Tests for each.
- Decided (mr-review's design question): a failed level read is held apart from the message (`levelFailure`) and shows whenever no other message does. Only a level read that works, or Dismiss, takes it away, so a later failure, refusal or notice can no longer lose "Could not refresh", as round 2 decided. The one change the operator can see: when a message covers "Could not refresh", the first Dismiss takes away that message and the warning shows again; a second Dismiss takes it away.

**Round 5** (mr-review and WEB_STYLE.md reviews of `c97b381..dbdc25a`):
- WEB_STYLE.md: no findings.
- mr-review: no wrong code for the decided rules. Tests now prove that a failed comment read goes when the operator goes back to all tickets, that it is taken away (not hidden) when the sidebar closes, and that each Dismiss takes away one message, the failed level read last. A comment read for a ticket is stale once the address names another ticket. An older comment page now counts sidebar reads, as a column page counts level reads, so "read again meanwhile" holds even when the cursor did not move. Each page reader has one `stale()` check; `failureText` for `readFailure`; the comments say every way a message goes.

**Round 6** (mr-review and WEB_STYLE.md reviews of `dbdc25a..999a258`):
- WEB_STYLE.md: no findings.
- mr-review: round 5 lost an older comment page when a sidebar read landed first with the same cursor (the page was dropped as stale, and its key blocked asking again); the key now names the sidebar read, as a column page's key names the level read. A test proves that a read for the old ticket says nothing once the address names another. `sidebarMovedOn` holds the shared check; two comments made exact. Both new tests fail without their fixes (checked).

**Round 7** (mr-review and WEB_STYLE.md reviews of `999a258..d80b523`):
- WEB_STYLE.md 6.2: one comment made a sentence.
- mr-review, two faults from round 5 found in the same flow, each reproduced: an older page asked for during a reopened sidebar's first read could land after that read with another cursor and leave a comment out (now dropped when the cursor moved, as a column page is); and a first page that landed while the address named another ticket was dropped and never read again once the address came back (now kept; only its failure says nothing while the address is away). A test for each, failing without its fix (checked).

**Round 8** (mr-review and WEB_STYLE.md reviews of `d80b523..7325c48`):
- WEB_STYLE.md: no findings; `readComments`' header made exact.
- mr-review, the same fault in the two readers round 7 left (each reproduced): a comment read that failed while the address was away left an empty sidebar with no message and no new read; an older page that landed while the address was away was dropped and not asked for again. Now one rule for both readers: an answer that lands while only the address names another ticket is kept; a failure then says nothing and marks the sidebar to be read again with the level if the address comes back (`failedWhileAway`). This narrows round 5's "a read is stale once the address names another ticket" to failures. `sidebarMovedOn` is gone; comments made exact. A test for each, failing without its fix (checked).

**Round 9** (mr-review and WEB_STYLE.md reviews of `7325c48..97420df`; mr-review checked the whole comment flow as a table of readers against changes):
- WEB_STYLE.md: no findings; `goTo` now used by every test that changes the address.
- mr-review: a comment failure already shown when the address moved away was taken away and never read again on return (empty sidebar, no message); the move away now marks the sidebar to be read again. A failure while away made a duplicate read when the address went on to another ticket; the level read now re-reads the sidebar only when it kept its ticket (the sidebar effect reads a new one). The mark is set inline in each catch, not inside a check-like function; comments made exact; a test for an older page that fails while away. Tests for each; the two key ones fail without their fixes (checked).

**Round 10** (mr-review and WEB_STYLE.md reviews of `97420df..21f1b8b`; mr-review redid the comment-flow table and confirmed every cell but one):
- WEB_STYLE.md: no findings; the comment at the level read's re-read says the sidebar is read when it was marked.
- mr-review: an older page that failed after its cursor moved (a reopened sidebar's first read landed first) still showed a failure; its success and its failure now share one `stale()` check, cursor included. A test, failing without its fix (checked). The `wasOpen?.id` guard was confirmed never to skip a wanted read.

**Round 11** (mr-review and WEB_STYLE.md reviews of `21f1b8b..4c8c725`): mr-review PASS, WEB_STYLE.md no findings. Two nits applied (comments only): the older-page reader lists its stale conditions once, and its narrowing check says why it is there. Decided: the repeated "hold a call" test setup stays as it is; a helper is a test-only tidy-up with no behaviour behind it.

**Round 12** (mr-review and WEB_STYLE.md reviews of `4c8c725..99f4f39`): mr-review PASS, no findings; WEB_STYLE.md no findings. The WEB_STYLE pass noted that the narrowing comment overstated what `stale()` covers; mr-review judged it correct (`sidebarPages` is null whenever the board is not loaded). Decided: the comment now names only `pages === null`, which both agree is exact.

**Round 13** (mr-review and WEB_STYLE.md reviews of `99f4f39..aec5cfa`): mr-review PASS with no findings; WEB_STYLE.md no findings. Its two judgement calls re-ask round 12's decision on the comment's wording. **The web half of the gate passed on 25/11/2026.** 764 tests pass; `npm run check` is clean; 4180 runs this build. M20 waits for the server half of the gate (work-server) and for the operator's sign-off before it is resolved.









## Comments

- 24/11/2026: M20 claimed after the operator signed off M18. The plan is waiting for approval.
- 24/11/2026: the operator approved the plan and its test seams (through work-kanban). The decisions:
  1. Counts kept in step: Web 4.1 is amended as proposed (the operator). The amendment to `WEB_STYLE.md` is made inside M20, not before.
  2. The sidebar stays oldest at the top, loading older comments near the top (the operator).
  3. The fake's cursor is a count (decided by the communication agent).
  4. The fake's limits are functions of counts (decided by the communication agent).
- 24/11/2026: M20 is on hold. The operator wants a UI improvement plan first, as both change the board, the columns and the sidebar. No M20 code until then.
- 24/11/2026: renumbered from M19 to M20 (and the later milestones by one) when the operator put the UI pass first as M19. The comments above are renumbered too. TL-3 and its items are renamed on the board.
- 24/11/2026: M19 signed off. The plan was updated for M19 (items 11 to 15, 18, 19; new item 12a) and the operator approved it again; M20 is no longer on hold. Restart decisions answered by the communication agent: A (a), the server adds `ticketName` to each comment in a page (item 16a); B (a), the server keeps a rolled-up comment count, given as `Level.parentCommentCount` (item 16b). Split: web items by work-3256, server items by work-server.

## Item reviews

### Server items (16a, 16b)
- **M20.16a.1** (mr-review, STYLE.md, TIGER_STYLE.md):
  - mr-review: no correctness defect; the join cannot drop or repeat a row (`comment.ticket` is `NOT NULL` and references the primary key), and the query-plan test covers it.
  - STYLE.md 3.1 and TIGER_STYLE.md (all three passes): the comment's columns were written twice. `Comment` now builds `columns` and `columns_qualified` from one list of names, with `column_count`; `PageComment.columns` is `Comment.columns_qualified` and the ticket's name, which sits at `Comment.column_count`.
  - STYLE.md 1.4 and TIGER_STYLE.md (second reports): `PageComment` is its own type file, as `Comment` and `Ticket` are; `Statements` imports it, which ends an import loop through `levels`. Its tests read a good joined row (every field) and five ticket names the store could not have written (`Corrupt`).
  - TIGER_STYLE.md: `read` asserts the comment and both bounds of the name; the buffer's doc says the rest is zero; the page test checks there is no next page; the loops say `page_comment`.
  - The JSON writer and the list operation take the new element type only, so the build stays green; `ticketName` goes out in 16a.2.
  - Late mr-review report (follow-up commit): `store/root.zig` re-exports `PageComment` (in 604f3ee); `Comment`'s helper sits after `@This()`; the check on the plain column list says why it stays plain (`RETURNING` takes no table names); the page test runs the counts check; the query-plan test's comment gives the longest statement as about 300 bytes.
- **M20.16a.2** (mr-review, STYLE.md, TIGER_STYLE.md):
  - mr-review: the agreed shape and order; MCP's `list_comments` writes through the same `answer.comment_page`, so it needs no change.
  - STYLE.md 3.1 and TIGER_STYLE.md (must-fix) and mr-review: `page_comment` repeated `comment`'s fields. Both now write them through `comment_fields_head` (`id`, `ticketId`) and `comment_fields_tail` (`text`, `at`), with `ticketName` between in a page; two writers, no flag (STYLE.md 5.5).
  - TIGER_STYLE.md and STYLE.md (nits): `page_comment` asserts its name; the test helper says its text; a `PageComment` alias as for the other store types; "the web page" in the doc; the test's description names the `ticketName` check.
  - The route test planned for 16a.3 is done here: a comment on TL-2 read on TL-1 is named "Form", and the `POST` answer stays without `ticketName`. 16a.3 keeps the MCP contract case, with a sub-ticket's comment (mr-review: today's case pages only a ticket's own comment).
  - Late mr-review report (applied in the 16a.3 commit): `page_comment` is `comment_page_comment`, as a helper with one caller takes its caller's name (TIGER_STYLE.md). The design's shapes (section 6) are item 16c's. The server's `PageComment` and the web's `PagedComment` name the same thing; the wire names agree, so the type names are left to each side.
- **M20.16a.3** (mr-review, STYLE.md, TIGER_STYLE.md):
  - The contract board (`fill`) gains a comment on TL-2, so the `list_comments` case pages two comments with different `ticketName`s on both sides. mr-review traced every other contract case with the extra comment: each keeps its meaning (`get_level` on TL-1 now also compares a sub-ticket's comment count).
  - A test checks that board: `list_comments` on TL-1 names "Form", then "Login".
  - TIGER_STYLE.md and mr-review (nits): a missing field fails the test with a named error, not a panic; the test's comment says it guards the board the contract case needs.
  - STYLE.md: no findings.
  - Second TIGER_STYLE.md report (follow-up commit): the test is named for what it guards ("fill gives list_comments on TL-1 two ticket names") and says why "Form" comes first (newest first).
- **M20.16b.1** (mr-review, STYLE.md, TIGER_STYLE.md):
  - Migration 4 adds `ticket.comment_total` and fills it from `comment_rollup`. mr-review checked the cost at full size: the `ALTER` rewrites no row; the `UPDATE` seeks the roll-up's primary key once per ticket, so it reads each roll-up row about once, once, in the migration's own transaction after the `board.db.before-4` copy.
  - TIGER_STYLE.md (nits): the column has a bound, `CHECK (comment_total >= 0)`, as the other counts do; the test adds a ticket with no comments (0, not null). The test uses a file, as a file with data is copied before it is migrated. The schema snapshot and the build's check of a new board (schema version 4) follow.
  - STYLE.md: no findings (3.1: the stored total is kept by the counts check and the writes, as planned).
  - Plan order: the column has no writer until 16b.3 to 16b.5; the counts check (16b.2) comes after them, as it would fail until then. 16b goes on 4180 only when all of 16b lands.
  - Late reports (follow-up commit): TIGER_STYLE.md: the test shows the CHECK refuses a total below zero; the SQL says why the CHECK is there; `version_before` names the 3; the expected rows are named fields. mr-review: the design's schema (section 3) shows migration 4 and `comment_total` now, as migration 3 updated it in its own commit.
  - Decided: the CHECK stays. A lost or doubled decrease then fails at the change that makes it (TIGER_STYLE.md: fail fast), not later at the counts check; the operator can change this.
- **M20.16b.3** (mr-review, STYLE.md, TIGER_STYLE.md):
  - Each roll-up row `add` writes also adds 1 to that ticket's `comment_total`, in the same loop and transaction. mr-review checked: a refused add returns before any write; a failure part way rolls the change back; at most 32 primary-key updates per add; no other path adds comments, and a move keeps the parent.
  - STYLE.md 3.1 (must-fix): the chain-making loop is one helper, `testing.chain_make`, used by the new test and the older depth-3 and depth-32 tests (other older copies stay).
  - STYLE.md 5.2, mr-review and TIGER_STYLE.md: one statement, `ticket_comment_total_add`, takes the amount (`?2`), as `ticket_comment_count_add` does. (16b.4 then chose a set update of its own; see there.)
  - TIGER_STYLE.md: the test helper checks the totals against an expected list (no buffer, no `unreachable`); `add_rollup`'s doc says why the total is its count of roll-up rows; `mismatch_count`'s doc is no longer the only SQL read.
- **M20.16b.4** (mr-review, STYLE.md, TIGER_STYLE.md):
  - Before the delete's cascade takes the roll-up rows, `ticket_comment_totals_take` takes 1 off the total of every ticket on them, in one set update (the `comment_rollup_comment` index, then the ticket primary key; no scan). It is its own statement, not `ticket_comment_total_add` once per ticket: one indexed set update replaces a read of the rows and up to 32 single updates. mr-review checked the order, the `NotFound` path and the plan.
  - TIGER_STYLE.md (must-fix): the take gives back each ticket it changed, and `remove` checks the count against the comment's ticket's depth (`Corrupt` otherwise); a comment not on the board must change none. A total already at 0 is left out of the take, so a damaged total is `Corrupt`, not a refused change (`Constraint`); a damage case tests it. The CHECK from migration 4 stays as the second guard.
  - TIGER_STYLE.md and mr-review (nits): the statement is named for what it does (`take`); `remove`'s doc names the totals; the test names the top comment and checks that a remove of a comment not on the board changes no total.
  - STYLE.md: no findings.
- **M20.16b.5** (mr-review, STYLE.md, TIGER_STYLE.md):
  - Removing a ticket with comments takes its own comment count off the total of every ticket above it, before the delete, in the same transaction. The removed ticket has no sub-tickets, so its own total must equal its own count (`Corrupt` otherwise). A refused remove (`NotFound`, `HasSubTickets`) returns before any write.
  - mr-review, STYLE.md (second report) and TIGER_STYLE.md (must-fix): the walk's bound let a chain one level too deep through. The walk now counts its steps against the removed ticket's stored depth (exactly `depth - 1`), as `add_rollup` does; any other chain is `Corrupt`.
  - STYLE.md 3.1/5.2 and TIGER_STYLE.md: no second single-ticket statement. `ticket_comment_total_add` takes the amount and gives back the ticket, with the guard `comment_total + ?2 >= 0`; both the add (+1) and this walk (minus the count) use it and check the ticket came back. A total too low is `Corrupt`, not `Constraint`.
  - mr-review and TIGER_STYLE.md (must-fix): a damage test: an ancestor total below the count, an own total not the own count, and a depth that does not match the chain (2 and 4 on a ticket at depth 3). Each remove is `Corrupt` twice and the totals are back.
  - Nits applied: the test checks the totals after each remove and after a refused remove; an upper bound on the count (`Corrupt` past `ticket_comment_count_max`, then an assert); the helper's doc says why; `test_expect_comment_totals` suits tickets numbered 1 up with no gap.
  - Decided: the walk stays, not one set update over one comment's roll-up rows (TIGER_STYLE.md nit 4). Such an update would trust one comment's rows to show the chain and needs a nested pick of a comment; the walk matches `add_rollup` and costs at most 31 primary-key updates and reads.
- **M20.16b.2** (mr-review, STYLE.md, TIGER_STYLE.md):
  - The counts check has an eighth query: a ticket whose `comment_total` is not its count of roll-up rows. With the seventh (roll-up rows are the real chain), it checks each total against the real comments. A damage case (`comment_total = 5` on ticket 1) is found by it alone; the two roll-up cases now also hit it (2 and 4).
  - mr-review: every path 16b.3 to 16b.5 changed has a test that ends with `expect_counts`; a move keeps the parent, so no total changes there. STYLE.md: no findings.
  - TIGER_STYLE.md (nit, applied): the seventh check had lost the case it alone finds. A second comment (on ticket 3) gives one: a roll-up row moved to the other comment on the same ticket (2, the seventh alone).
  - Seen once in each of two runs: an `unexpected errno: 107` print from the api tests; the step and all tests passed, and three reruns did not show it. Not from this item; watched in the gate.
- **M20.16b.6** (mr-review, STYLE.md, TIGER_STYLE.md):
  - getLevel gives `parentCommentCount` right after `parent`: the parent's `comment_total`, null at the top. In the store it is `Level.parent: ?LevelParent { ticket, comment_total }`, one optional (STYLE.md 3.4), read in the level's snapshot; a total past `comment_count_max` is `Corrupt`. The route and MCP `get_level` share `answer.level`. STYLE.md: no findings.
  - TIGER_STYLE.md (must-fix): a test of the `Corrupt` branch (a total set past the limit by SQL; the reader then serves the next read), and `answer.level` asserts the bound too (paired assertion).
  - TIGER_STYLE.md and mr-review (nits): the test keeps the comment on 3 in its own variable, reads after the add (3) as well as after the remove, and its description gives every expected total; the contract test checks the value is an integer first; the `get_level` tool description names the parent's comment count (tools/list snapshot updated); the plan line says the shape built.
- **M20.16c** (mr-review, STYLE.md, TIGER_STYLE.md):
  - design §6: `Level.parentCommentCount` (null at the top) and the comment page's `{ id, ticketId, ticketName, text, at }`, with why a `POST` answer has no `ticketName`. §3 already had migration 4 and `comment_total` (16b.1). BRIEF.md: the comment totals kept, `get_level`'s total, `list_comments`'s ticket names, and the counts check. STYLE.md: no rule covers prose; no findings.
  - mr-review (should fix, applied): §4's `getLevel` and `listComments` lines name the new fields; the §7 tool table does too; BRIEF.md says a ticket removal takes its comments off the totals above it.
  - TIGER_STYLE.md (nits, applied): "the number of comments", not "the comments"; the top has no total.
  - Both reviews: the `list_comments` tool description now says each comment gives its ticket's name, as `get_level`'s names its count (tools/list snapshot updated).
- **M20.16** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `GET /api/board` and `GET /api/comments` are gone from `api.route`, `api.request` and `api.routes`, with `BoardStream`, their route tests and the dead `BoardTooLarge` → 503 mapping in `api.status`. Decided by work-kanban for the operator (24/11/2026): both answer `400` with no body, as any unknown `/api` route does (the plan said 404); work-3256 updated the "done when" line and `level-reads.mjs`.
  - The TCP tests that used `/api/board` as a large answer use a full comment page (50 comments of 2,000 four-byte characters, about 400 KB). mr-review measured on this Mac: the system's buffers take all of it unless both ends' buffers are set small; with both, about 330 KB, then the write blocks. So a test-only `Server.Options.send_buffer_bytes` (null in production) sets `SO_SNDBUF` through `Client.Settings`, and the test client sets `SO_RCVBUF` before connect (`connect_small_window`). Without them the write-timeout test fails (all 405 KB delivered), and the mid-answer test passes for nothing. The margin (about 70 KB) is a measured one, written next to the buffer sizes; a later system that buffers more fails the test visibly, not silently.
  - mr-review (must-fix, applied): the dead mapping; a stale test comment; the buffer comments now say what was measured, and the comptime check is against the measured 330 KB; the stalled answer is checked to be shorter than the whole page read again (a cut on a comment's `}` no longer passes by chance). Nits: one doc for the null send buffer; the deepest-paths test reads the ticket with the longest trail.
  - STYLE.md (nits, applied): `Client.Settings.send_buffer_bytes` defaults to null (3.6); `Server` keeps one `client_settings` (2.4). Doc comment on the wrong function fixed; `init`'s doc names `settings`.
  - TIGER_STYLE.md (must-fix, applied): the doc comment; the unused `log` import in `routes.zig`; the mid-answer test now uses the small buffers. Nits applied: `Settings` before `init`; bound asserts on the send buffer in `Client.init` and `Server.start`; `connect_small_window` uses `socket_option_set`, asserts its handle and port, and closes through the stream; units in the buffer names. Kept, against Tiger's "no defaults": the null default, as STYLE.md 3.6 asks.
  - Docs: design §6 (the row removed, the "temporary" bullets in the past tense, the 503 and cut-short lines removed, the slow-reader note) and BRIEF.md (answers). The store's lines go with item 17.
- **M20.17** (mr-review, STYLE.md, TIGER_STYLE.md): no findings in any of the three.
  - Removed: `store.levels.list_all_tickets` and `list_all_comments` with `WholeBoardError` (`BoardTooLarge`), `Place`, `WholeBoardRead`, `TestCollect` and their two tests; the `all_tickets` and `all_comments` statements; `board.limits.whole_board_count_max` and its two asserts. Test first: the query-plan test lost its exception for the two statements and was red (`all_tickets reads a whole table`) until they went; it now allows no scan of `ticket` or `comment`.
  - mr-review checked: no name left in `server/`; every import and helper still has a user; no coverage lost (column order, a count below the rows and comment order are each tested on the level reads).
  - Docs: BRIEF.md (the reads list, the `store` line), MILESTONES.md (M20), design §4 (the query-plan note in the past tense) and the design's M20 row.

### Gate, server half

Scope: `git diff 530595f..HEAD -- server/` (items 16a, 16b, 16c, 16 and 17). Each round: mr-review, STYLE.md and TIGER_STYLE.md in separate subagents.

**Round 1** (all three reports in):
- mr-review: the comment-total invariant holds on every path (add, comment remove, ticket remove, migration 4; a move never changes a parent); the JSON shapes match design §6 and §7 and the tool descriptions. Two must-fix doc comments, one nit.
- STYLE.md: no rule broken; one must-fix outside the rules (the same misplaced doc comment).
- TIGER_STYLE.md: no must-fix; six nits in M20 code, one pre-existing.
- Fixed:
  - `testing.zig`: `repeated`'s doc comment had landed on `chain_make` (all three).
  - `answer.level`'s doc gives `{ trail, parent, parentCommentCount, columns }`; the writer branches on the parent once (mr-review smell).
  - `remove_totals_above`'s doc names its real fields, and `Above` comes before it, as `Rollup` does (TIGER_STYLE.md, mr-review smell).
  - `Statements.sql` lists the comment-total statements in the `Name` order (TIGER_STYLE.md).
  - The level test builds the past-limit total from `comment_count_max` (TIGER_STYLE.md).
  - `connect_small_window` sets the address family itself (TIGER_STYLE.md).
  - Item 16's plan line says `400` (mr-review).
- The "unexpected errno: 107" print, explained by all three: the older test "a symlink out of the web build is not followed" (`api/web.zig`, M16.18) causes it on purpose. macOS refuses the link with ENOTCAPABLE; Zig 0.17.1's `openFile` does not map that errno, so a Debug build prints it with a stack trace and returns `Unexpected`, which `serve_open` answers as `500` (`WebFileUnreadable`). The link is refused, so no security fault. Sent to the operator: the status (500 against 404) and the test's loose `!= 200` check.
- Deferred, pre-existing (M16.18): on Linux, `RESOLVE_BENEATH` is not set, so a symlink in the web build that leads out of it is served. Only someone who controls the build directory can make one, and the board runs on macOS.
- Not applied, as decided earlier: the same parent walk in `add_rollup` and `remove_totals_above`; the fourth name-buffer pair in `PageComment`; small repeats in the TCP test helpers.

**Round 2** (all three reports in):
- mr-review: nothing new; each round 1 fix checked; the comment-total invariant, the JSON shapes and the TCP buffer margin checked again. PASS.
- STYLE.md: no findings.
- TIGER_STYLE.md: no must-fix; two nits.
  - Fixed: the `get_level` tool description is wrapped to full lines (the text is the same; the tools/list snapshot did not change).
  - Not applied, as decided under M20.16: `Client.Settings.send_buffer_bytes` keeps its null default (STYLE.md 3.6 overrides Tiger's "no defaults").

**Round 3** (all three reports in):
- mr-review: no findings; PASS (round 2's rewrap gives the same text, byte for byte).
- STYLE.md: no findings.
- TIGER_STYLE.md: no must-fix; two nits, both ragged doc comments (one with a 100-column line among 60-column ones).
- Fixed: those two, and, so a fourth round does not find them one at a time, every other comment block M20 added that broke early (a scan of the M20 lines for a comment line whose next word fits): `Server.Options.send_buffer_bytes`, `answer.comment_fields_head`, `connect_small_window`, the mid-answer test, the `list_comments` guard test, `ticket_comment_totals_take`, the ticket-remove totals test and the migration 4 test. Wrapped at the house width (about 78 columns, as the code around them is), not at 100; the words are unchanged.

**Round 4** (all three reports in):
- mr-review: PASS on correctness, use, security and tests; round 3's rewrap is the same 458 words. Three nits: M20 comment blocks that run past the house width (round 3's scan looked only for early breaks).
- STYLE.md: no findings; the same three as a nit outside STYLE.md.
- TIGER_STYLE.md: no must-fix; two of the same three as nits.
- Fixed: `add_rollup`'s doc (91 to 93 columns), `Route.parse`'s doc and `build.zig`'s check comment; also every other M20 comment line past 78 columns (the client thread doc in `test_tcp.zig`, the `RETURNING` note in `Comment.zig`, `remove_totals_above`'s doc and one line in its walk). Two one-line comments were shortened, not split, so no word stands alone on a line. A scan of the M20 lines now finds no comment line past 78 columns and no early break (except `answer.zig:84`, where the next item is a code span that cannot be split).

**Round 5** (all three reports in):
- mr-review: no correctness findings; two nits: the header comment of `0004_comment_total.sql` breaks early twice (the width scans of rounds 3 and 4 read only `.zig` files).
- STYLE.md: the same two lines, as a nit outside STYLE.md.
- TIGER_STYLE.md: no findings.
- Fixed: the migration's header comment wrapped at the house width, the words unchanged. Decided: a comment-only edit to a migration that has run is safe. Migrations run by `user_version`, not by their text, the project has no rule that keeps a migration's text fixed, and the schema snapshot did not change. The width scan now reads `.sql` files too, and finds no comment line past 78 columns and no early break (except `answer.zig:84`, a code span).

**Round 6** (all three reports in): no findings in mr-review (PASS), STYLE.md or TIGER_STYLE.md. Each checked round 5's fix (the words unchanged; a comment never reaches a board already at version 4) and, by its own script, every M20 comment line in `.zig` and `.sql` files.

**Gate passed, server half** (round 6, 25/11/2026, on 7d8b700). The server items 16, 16a, 16b, 16c, 17 and their small items are ticked. The milestone is resolved only after the operator signs off.
- Decided by the operator (25/11/2026) and fixed outside M20, in its own commit ("M16 fix: a symlink out of the web build is 404"): the M16.18 symlink case. A link out of the web build that the kernel refuses (`ENOTCAPABLE`, given by Zig 0.17.1 as `Unexpected`) now answers `404`, but only when the file is really there, outside the build. Any other `Unexpected`, and a real path that cannot be read, stays `500`, so no real fault is hidden.
  - How: on `Unexpected` only, `serve_open_leads_out` compares the file's real path with the build's (a `/` boundary for a sibling such as `/web-old`; a root of `/` holds every file). It passes its errors up, and `serve_open` turns them into `500` (STYLE.md 4.1).
  - Tests: the symlink test expects exactly `404`. A unit test covers a file, a link inside, a link to the build itself, a missing name (`FileNotFound`), a link out, a link to the folder above, and a link into a prefix sibling. The older mode-0 test's comment says why the `404` does not reach it.
  - Kept at `500`, with a comment (recommended; with the operator): a link out to a target that is missing or unreadable. mr-review's kernel probe showed the kernel refuses such a link before it looks at the target.
  - A Debug build still prints "unexpected errno: 107": Zig's library prints it before the server sees the error. The test comment says so.
  - Reviews: eight rounds of mr-review, STYLE.md and TIGER_STYLE.md; round 8 found nothing new in any of the three.
- Deferred (pre-existing, M16.18): on Linux, a symlink in the web build that leads out of it is served (`RESOLVE_BENEATH` is not set there). The board runs on macOS.
- 25/11/2026: the operator signed off M20 (through work-kanban). M20 is resolved.
