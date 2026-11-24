# M20: the page reads one level at a time

Type: task
Labels: wayfinder:task
Mode: HITL
Status: on hold (plan approved; waiting for a UI plan first)
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: 06 (M18, signed off)

## Goal

The page reads only the level it shows, a page at a time, so a board of 1,000,000 tickets opens as fast as a small one. `Api` gains `getLevel`, `listColumn` and a paged `listComments`, in the fake and over HTTP. The page shows each column's first 50 cards and its total count, and loads 100 more when the operator scrolls within 10 cards of a column's end. The comments sidebar loads 50 comments at a time. `types.ts` and the fake take the limits from design section 4. The temporary whole-board routes, `GET /api/board` and `GET /api/comments`, go from the server.

Done when (design section 10):
- `npm run check`, `npm test` and `zig build test` pass, with the contract suite green against both `Api`s for the new reads.
- In Chromium and Zen, against the built server: a level with 5,000 tickets in one column opens with 50 cards and the count 5,000, and scrolling loads further pages to the end; a drop among loaded cards lands where it was dropped, and stays there after a reload; the sidebar of a ticket with more than 50 comments loads the rest when scrolled. The run is recorded on this ticket.
- `GET /api/board` and `GET /api/comments` answer `404`.
- The gate is passed: server items get `mr-review`, `STYLE.md` and `TIGER_STYLE.md`; web items get `mr-review` and `WEB_STYLE.md`; each in a separate subagent. M20 is resolved only after the operator signs it off.

## The shapes (from design sections 4 and 6, built on the server in M16)

- `TicketCard`: the `Ticket` without its description, plus `progress: { backlog, todo, in_progress, done }` (its sub-tickets by stage), `commentCount` and `rank` (the position key; clients only compare it).
- `Level`: `{ trail: [{ id, name }], parent: Ticket | null, columns: { <column>: { count, cards, next } } }`. The trail runs from the top down to the parent and is empty at the top. A column gives its first 50 cards.
- `ColumnPage`: `{ cards, next }`, the next 100 cards. `next` is an opaque cursor, or null at the end.
- `CommentPage`: `{ comments, next }`: the ticket's comments and those of every ticket under it, newest first, 50 at a time. `next` is the last comment's ID for `before=`, or null.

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
- [ ] 1. **The new limits.** `types.ts`: `ticketsMax` 1,000,000; `subTicketsMax` and the code `sub_ticket_limit` removed; `commentsMax` 10,000,000; `ticketCommentsMax` 10,000 (comments on one ticket itself). The fake checks them through small functions of counts (`ticketLimitReached(count)` and the like), tested at each limit and one past it; its own limit tests that built full boards go. The page's limit messages (`edits.ts`) follow.
- [ ] 2. **The seed and its test.** `seed.ts` drops its 64-sub-ticket case (that limit is gone). `seed.test.ts` checks seed names with the shared `isTicket` instead of its own `isCleanText`, which used `String.trim()` and so was stricter than the API (deferred at M18.3a).
- [ ] 3. **The level shapes.** `TicketCard`, `Level`, `ColumnPage` and `CommentPage` in `types.ts`, each with its answer check (`isTicketCard`, `isLevel`, `isColumnPage`, `isCommentPage`). Tests: a whole value passes; each field wrong or missing fails.

The fake:
- [ ] 4. **`getLevel` in the `Api` and the fake.** `api.ts` gains `getLevel(parent)`. The fake builds it from its board: the trail, the parent, and for each column its count, first 50 cards (progress and comment count counted from the board, `rank` from the place in the column) and a cursor. Tests: the top level, a ticket's level, an empty column, a column of 51, `invalid_id` and `not_found`.
- [ ] 5. **`listColumn` in the `Api` and the fake.** The next 100 cards after a cursor. The fake's cursor is how many cards came before (decision 3). Tests: paging 260 cards to the end; a cursor that is not one the fake gave is malformed.
- [ ] 6. **Paged `listComments` in the `Api` and the fake.** `listComments(ticketId, before)`: the ticket's and its sub-tickets' comments, newest first, 50 at a time. Tests: 120 comments paged to the end; the roll-up from a sub-ticket; `invalid_id`, `not_found`, a `before` that is not a comment ID.

The HTTP `Api`:
- [ ] 7. **The new requests.** `getLevel` (`GET /api/levels/top` or `/api/levels/{id}`), `listColumn` (`…/columns/{column}?after=`) and `listComments` (`GET /api/tickets/{id}/comments?before=`), with the cursor and the comment ID encoded in the query, and each answer checked. Stub-fetch tests: each request and each wrong answer.

The contract suite:
- [ ] 8. **Contract: level reads.** On both targets: the counts and first cards of each column, a card's progress and comment count, the trail and parent at depth 3, ranks rising down a column, paging 260 cards to the end with nothing skipped or repeated, an empty column, and the refusals in order. The helpers that read the board through `listTickets` move to `getLevel` and `listColumn`.
- [ ] 9. **Contract: comment pages.** On both targets: 120 comments over a ticket and its sub-tickets, paged newest first to the end; the refusals in order.

The page:
- [ ] 10. **The level state.** `lib/board/level.ts`: what the page holds of one level (trail, parent, and per column its count, loaded cards and cursor), and one pure function per change: a created ticket (added only when Backlog is loaded to its end; the count always), a changed ticket (its card keeps progress and comment count), a move (placed at the index the page asked for, the two counts moved by one), a removal, and a further page (added at the end, a card already shown is skipped). Tests for each.
- [ ] 11. **Cards and columns on level data.** `Board`, `Column` and `TicketCard` take the level's cards: progress and the comment count come from the card, and each column's header shows its total count. A move to another column's bottom (Alt and an arrow) sends that column's total count as the index, so it lands at the true bottom. The component tests follow.
- [ ] 12. **The page reads a level.** `+page.svelte` calls `getLevel` for the open level (the top, or the ticket in the address) each time it opens, and applies each change through `level.ts`. `TicketView` takes its ticket and trail from the level. A failed read shows "Something went wrong loading the board." Tests: the top, a ticket's level, a reopened level reads again, a failed read.
- [ ] 13. **Columns load on scroll.** A column watches its tenth card from the end (`IntersectionObserver`, an `$effect` that reaches outside Svelte, Web 3.3); when it shows and there is a cursor, the page calls `listColumn` once and adds the page. Tests with a stubbed observer: near the end loads once; no cursor, no request; a failed page shows the page's message and can be tried again.
- [ ] 14. **The sidebar pages its comments.** The sidebar reads the first 50 comments when it opens, and loads the next 50 when its oldest loaded comment comes into view (decision 2). Adding a comment puts it in place, removing one takes it out. Tests with a stubbed observer.
- [ ] 15. **The whole-board reads go from the web.** `listTickets` and the whole-board `listComments` are removed from `Api`, the fake and `http-api.ts`, with anything only they used.

The server (server reviews):
- [ ] 16. **The whole-board routes go.** `GET /api/board` and `GET /api/comments` are removed from `api.route` and `api.routes` (with `BoardStream`); both answer `404`. Route tests follow.
- [ ] 17. **The whole-board reads go from the store.** `store.levels.list_all_tickets` and `list_all_comments`, their statements, `BoardTooLarge`, `whole_board_count_max`, and the query-plan test's two allowed full scans. Tests follow; the query-plan test then allows no full scan of `tickets` or `comments`.

Docs, live check and gate:
- [ ] 18. **Docs.** Design section 6 (the routes table, the temporary routes, the swap notes) and section 4's note on M20; `web/BRIEF.md`, `README.md`, `MILESTONES.md` and `CHANGELOG.md`; `server/BRIEF.md` and `MILESTONES.md`. No style guide changes without the operator.
- [ ] 19. **The board in two browsers.** The built server on a new file, filled through the API: a top level with 5,000 tickets in Backlog, a ticket with 120 comments over it and its sub-tickets. In Chromium (CDP 9333) and a separate headless Zen (own profile, `-no-remote`, BiDi 9334): the level opens with 50 cards and the count 5,000; scrolling loads pages to the end; a card dragged between two loaded cards lands there and stays after a reload; the sidebar loads all 120 comments when scrolled; one change in each of create, edit, move, comment and remove still works. `GET /api/board` gets `404`. Recorded on this ticket.
- [ ] 20. **The gate.** As in `CLAUDE.md`, until a round finds nothing new. Stop at "gate passed" for the operator's sign-off.

## Out of M20

- Live updates and `rank` on the page: M22. Until then the page does not keep `rank` (a card it makes itself after a change has none to keep).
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

Risks:
- Items 16 and 17 change `server/`, where work-server also works. The agent asks work-kanban before starting them, so the two agents do not change the same files at once.
- `npm test` builds `server/` (M18). While items 16 and 17 are in progress, the web tests need the server to compile.

## On the live board

The plan is also on the operator's board (server on 127.0.0.1:4180, `~/.local/share/kanban/board.db`), asked by the operator on 24/11/2026: open it at http://localhost:4173/#TL-2.
- TL-2 "Kanban" (Backlog): the project, with the repo and the design.
- TL-3 "M20: level reads" (Backlog since 24/11/2026; it was To do): the goal, done when, seams and decisions. It moves to In progress when coding starts, and to Done only after the operator's sign-off.
- One sub-ticket per plan item, in Backlog, each with the item's detail, seam and reviews: items 1 to 20 are TL-4 to TL-23 (item n is TL-(n+3)).
- While M20 runs: an item's ticket moves to In progress when it starts and to Done when it is committed, with a comment giving the commit and the review results.

## Changes for the UI pass (M19)

On 24/11/2026 the operator put a UI pass first. It became M19, and this milestone became M20 (the later milestones moved up by one: proof of scale is M21, live updates M22). This plan was approved before the UI pass, so these items must change once M19 lands. The changes go to the operator with this plan's restart:
- **Item 11 (cards and columns on level data):** M19's cards already show progress as text and a comment count, computed from the whole board; here they take `progress` and `commentCount` from the `TicketCard` instead. M19's columns scroll on their own inside a window-high board, and on a phone only the chosen stage's column shows.
- **Item 12 (the page reads a level):** M19's header trail and the details panel's sub-ticket count come from the whole board; here they come from the level (`trail`, and the columns' counts).
- **Item 13 (columns load on scroll):** the observer's root is the column's own scroll box (M19), not the window; on a phone, only the shown column pages.
- **Item 14 (the sidebar pages its comments):** M19's sidebar marks a sub-ticket's comment with that ticket's name. A comment page gives only `ticketId`, and with level reads the page no longer has every ticket's name. A decision for the restart: the server adds the ticket's name to each comment in a page, or the page shows the ID alone for tickets it has not loaded.
- **Item 19 (live check):** at both sizes, as M19 checks them.

## Comments

- 24/11/2026: M20 claimed after the operator signed off M18. The plan is waiting for approval.
- 24/11/2026: the operator approved the plan and its test seams (through work-kanban). The decisions:
  1. Counts kept in step: Web 4.1 is amended as proposed (the operator). The amendment to `WEB_STYLE.md` is made inside M20, not before.
  2. The sidebar stays oldest at the top, loading older comments near the top (the operator).
  3. The fake's cursor is a count (decided by the communication agent).
  4. The fake's limits are functions of counts (decided by the communication agent).
- 24/11/2026: M20 is on hold. The operator wants a UI improvement plan first, as both change the board, the columns and the sidebar. No M20 code until then.
- 24/11/2026: renumbered from M19 to M20 (and the later milestones by one) when the operator put the UI pass first as M19. The comments above are renumbered too. TL-3 and its items are renamed on the board.
