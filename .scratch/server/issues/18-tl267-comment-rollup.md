# TL-267: cards roll up comment counts

Type: task
Labels: wayfinder:task
Mode: HITL
Status: plan approved by the operator on 01/12/2026 (all 12 items; real decision 1 as recommended: the card shows the total only, worded "N comments" as now). Built on branch `tl267` (worktree `~/wrk/devex/kanban-worktrees/tl267`).
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-267 (under TL-2), In progress.
Blocked by: none for the plan. Builds on migration 4 (comment totals, M15)
and on M21a ([rolled-up progress](10-m21a-rolled-progress.md)).

## Goal

A card's comment count counts the comments on its ticket and on every
ticket below it, at any depth, as its progress bar counts the tickets below
it (asked for by the operator, 01/12/2026). Today a card counts only its
ticket's own comments: "Kanban - Initial" (TL-2) shows its own few, not the
comments on its hundreds of sub-tickets.

The level read already gives this number for the level's parent
(`parentCommentCount`, shown on the header's Comments button). Cards do not
get it.

## Done when

- `zig build test` passes, with tests for the card's rolled-up count on a
  level's first page and on a column page, after a comment add, a comment
  remove and a ticket remove at depth 3, and for a damaged total.
- `npm run check` and `npm test` pass, with the contract suite run against
  the fake and the real binary. It includes a case at depth 3: a comment on
  TL-3 shows in TL-1's card at the top and in TL-2's card under TL-1, and
  its removal takes it off both.
- The bench's level-read targets are still met: one default bench run on
  the full board (`board-v11-t999680-l32-p50-c10.db`) gives a level read
  and a next page at p99 at most 10 ms each, and the one-level case's level
  read and next page at p99 at most 10 ms each. The numbers go on TL-267.
- On 4180 after the deploy, TL-2's card at the top level gives the same
  comment count as the level under TL-2 gives as `parentCommentCount`.
- The gate is passed (the Zig gate for the server items, the web gate for
  the web items) until a round finds nothing new. TL-267 is resolved only
  after the operator signs it off.

## Findings (01/12/2026, main 9bbdf63)

### How the rolled-up counts are kept

Both rolled-up counts are kept on each write, not counted on read (design
section 3, "Counts are kept, not counted").

- **Progress (M21a):** `stage_total(ticket, stage, count)`. A create, a
  move to another stage and a remove change 1 or 2 totals on each ticket
  above (at most 31 tickets, 62 rows), in the change's transaction.
  A card reads its 4 rows by key (`progress_of` in `store/levels.zig`).
- **Comments (migration 4, M15):** the column `ticket.comment_total`, the
  comments on the ticket and on every ticket below it. A comment add adds 1
  on the commented ticket and each ticket above it (at most 32); a comment
  remove and a ticket remove take them off, in the same transaction
  (`store/comments.zig`). The counts check's seventh query compares it with
  `comment_rollup` in the tests.

### How `parentCommentCount` is computed

`get_level_snapshot` reads it with one lookup by primary key,
`SELECT comment_total FROM ticket WHERE number = ?1`
(`Statements.ticket_comment_total`), and refuses a value past
`comment_count_max` as `Corrupt`. Nothing is counted on read.

### What a card needs

A card is read from `column_first` and `column_after`, a `SELECT` of
`TicketCard.columns` on `ticket`. The row it reads already holds
`comment_total`. So the card needs one more column in its `SELECT`, and no
new lookup, table or write.

Column order in `ticket` (from `PRAGMA table_info` on the bench file):
`comment_total` is column 12 and `colour` is column 13, which the card
already reads. So a long description that spills into overflow pages costs
the card read the same as today.

### Numbers on the full board

Read only, on the bench file opened with `immutable=1` (no copy: `df` showed
13 GB free, and a copy of 9.2 GB would leave about 4 GB). The sqlite3 CLI,
12 MiB cache as a reader has, warm (second and later runs).

The file: 999,680 tickets, 9,996,800 comments, depth 32, page size 1 KiB,
31,240 tickets at the top level (7,810 in each column).

| Read | Time |
|---|---|
| A top-level column's first page (51 rows), today's card columns | 0.11 to 0.17 ms |
| The same with `comment_total` added | 0.11 to 0.12 ms |
| Count on read: `count(*)` of `comment_rollup` under a card with 25,510 comments below it (bench ticket 2) | 1.3 to 1.8 ms |
| Count on read: the same under bench ticket 1 (9,085,110 comments below it) | 0.51 s |

- Adding the column makes no difference that can be measured.
- Counting on read is out: 50 cards of 25,510 comments each would take
  about 68 ms, against the level read's 10 ms target, and one card like
  bench ticket 1 takes 0.51 s.
- The kept totals on the bench file agree with the roll-up rows where
  checked (bench ticket 2: 25,510 both ways).
- M21's measured level read and next page (one-level case, p99) were 0.73
  and 0.61 ms; under the load mix, 1.95 and 2.58 ms. The change adds no
  lookup, so these are expected to stay.

### Migration

None is needed. Migration 4 added and filled `comment_total` on every
board, the live board on 4180 included, and every comment write has kept it
since. A migration that adds counters to `ticket` would cost nothing here,
as they exist.

### Where the count shows on the page

- `TicketCard.svelte` shows `commentCount` when it is above 0: an icon,
  the number, a visually hidden " comment" or " comments", and a `title`
  of "N comments".
- The header's `CommentsButton` shows `parentCommentCount` with the name
  "Comments, N", with no word for "below".
- `Board.svelte.test.ts` has a test that a card counts its own comments
  only ("those on its sub-tickets are not its own"); it changes.
- The fake's `cardOf` (`web/src/lib/tickets.ts`) counts own comments;
  `levelOf` already counts the family's for `parentCommentCount`.
- The page never patches `commentCount` locally: the re-read after
  `changed` corrects it, so a comment added deep shows on the card with no
  new web code.

## The design

- **Server:** `TicketCard.columns` selects `comment_total` in place of
  `comment_count`. The Zig field is renamed `comment_total`, as in the store
  "count" is a ticket's own and "total" is rolled up (`comment_count`,
  `comment_total`, `stage_count`, `stage_total`).
- **Checks:** `TicketCard.read` refuses a total past
  `board.limits.comment_count_max` as `Corrupt`. The level read refuses a
  card whose total is over its parent's `comment_total` as `Corrupt`, as it
  does for a card's open decisions, and `get_level` asserts it.
- **API and MCP:** the field stays `commentCount` and now means the
  rolled-up count, as `progress` changed meaning in M21a. It matches
  `parentCommentCount`, which already means the rolled-up count. The MCP
  `get_level` and `list_column` descriptions say a card's comment count
  counts the same way as its progress.
- **Web:** `types.ts`'s comment on `TicketCard`; `isLevel` refuses a level
  whose cards' comment counts add up to more than `parentCommentCount` (the
  cards' tickets do not overlap and are all below the parent), as it does
  for open decisions. The fake counts the family's comments. The card shows
  the number as today (real decision 1 may change this).

## Seams

- Server: the store's comment add, comment remove and ticket remove, seen
  through the level read and the column read; the answer writer; the MCP
  tool table.
- HTTP and MCP: `GET /api/levels/{id}` and `GET /api/levels/{id}/columns/{column}`,
  by the contract suite (fake and real binary).
- Web: the card, by `Board.svelte.test.ts` and `TicketCard.svelte.test.ts`
  with the fake.
- The main checkout has someone's uncommitted `.scratch/web/checks/browser.mjs`.
  Work goes on in a worktree of main; nothing here touches that file.

## Plan

Each item gets its reviews (Zig items: `mr-review`, `STYLE.md` and
`TIGER_STYLE.md`; web items: `mr-review` and `WEB_STYLE.md`; each in its
own subagent), its findings applied and its own commit (`TL-267.1: …`).
Tests come first (the `tdd` skill). Items 8 and 9 depend on real decision 1.

Server:

- [ ] 1. **The card reads its total.** `TicketCard.columns` takes
  `comment_total`; the field is `comment_total`; `read` refuses a value past
  `comment_count_max`. Tests in `TicketCard.zig`: a row reads back its
  total; a total past the limit and a negative one are `Corrupt`.
- [ ] 2. **Cards roll up, through the store.** Tests in `comments.zig` on a
  chain of 3: a comment on TL-3 counts on TL-1's card at the top and on
  TL-2's card under TL-1, on a level's first page and on a column page; a
  comment remove and the remove of TL-3 take it off. The old "own count"
  expectations change to totals.
- [ ] 3. **A card over its parent is `Corrupt`.** `get_level_snapshot`
  refuses a card whose total is over the parent's, and `get_level` asserts
  it. Test: a damaged card total under a parent gives `Corrupt`, proved by
  removing the check.
- [ ] 4. **The answer.** `answer.card` writes `comment_total` as
  `commentCount`; its doc comment says what it counts. The JSON test keeps
  its shape.
- [ ] 5. **MCP.** The `get_level` and `list_column` descriptions say a
  card's comment count counts the comments below it too; snapshot updated.
  A contract test on a chain of 3 checks TL-1's card count after a comment
  on TL-3.
- [ ] 6. **Design.** Section 3 (what reads `comment_total`), section 4
  (card data: `commentCount` is rolled up, from `ticket.comment_total`) and
  section 6 (the `TicketCard` shape).

Web:

- [ ] 7. **Types and the fake.** `TicketCard`'s comment in `types.ts`;
  `isLevel` refuses cards whose comment counts add up to more than
  `parentCommentCount`, with tests in `level-shapes.test.ts`; `cardOf`
  counts the family's comments, with a test in `fake-api.test.ts` at
  depth 3.
- [ ] 8. **Contract case.** In `api-contract.test.ts`, at depth 3, run
  against the fake and the real binary, as under "Done when". The case at
  line 603 (`commentCount: 1` on TL-1) changes to the total.
- [ ] 9. **The card.** `TicketCard.svelte` as real decision 1 chooses: the
  `Props` comment, the count's text, `title` and visually hidden words.
  `Board.svelte.test.ts`'s "counts a ticket's own comments" becomes a test
  that a card counts the comments of every ticket below it, and that a card
  with none below and none of its own shows no count.
- [ ] 10. **Docs.** The web changelog (Changed: a card's comment count
  rolls up); `web/BRIEF.md` if it names the card's count.

Last:

- [ ] 11. **Bench and live check.** One default bench run on the full board
  and the one-level case, from a clean worktree of the result; the level
  read and next page p99 go on TL-267. Deploy to 4180 (standing approval)
  and compare TL-2's card count with `parentCommentCount` under TL-2.
- [ ] 12. **The gate.** The Zig gate over items 1 to 6 and the web gate over
  items 7 to 10, until a round finds nothing new.

## Decided (the operator may change any of them)

- **No migration and no new table.** `ticket.comment_total` has been kept
  on every comment write since migration 4 and is checked by the counts
  check. The card's row already holds it.
- **Not counted on read.** It would take about 68 ms for a page of 50 cards
  of 25,510 comments each, and 0.51 s for bench ticket 1 alone, against 10 ms.
- **The API field keeps its name.** `commentCount` changes meaning, as
  `progress` did in M21a, and then matches `parentCommentCount`. A second
  field is needed only if the card shows both counts (real decision 1).
- **The Zig field is renamed `comment_total`.** In the store, "count" is a
  ticket's own and "total" is rolled up; one word for one meaning.
- **`Corrupt` checks** for a card total past the board's limit and a card
  total over its parent's, as the level read does for open decisions.
- **No new browser check.** The count is one number from the server; the
  page shows it as it shows it now, and the re-read after `changed` already
  updates cards. The contract case runs on the real binary.
- **The live board needs no fill.** 4180 ran migration 4 with M15.

## Real decisions for the operator

1. **What the card shows.** Recommended: the total only, as "N" with the
   name and `title` "N comments", as now.
   - Why: the header's Comments button shows the same rolled-up number with
     the name "Comments, N", so the number on a card is the number the
     operator sees after opening it. The progress bar on the card counts at
     any depth without saying so; the comment count then reads the same
     way. The card's meta row stays one number wide. Items 1 to 12 as
     written; no new API field.
   - Cost: a card no longer shows how many comments are on its ticket
     itself. The sidebar still lists each comment with its ticket's name.
   - The other way: own and total, for example "2 / 15", with the name
     "2 comments here, 15 with sub-tickets". It needs a new field
     `commentTotal` on `TicketCard` in the server, `types.ts`, `isTicketCard`,
     the fake and the MCP description (about 3 more small items), and a
     layout for two numbers on a narrow card. Only worth it if the operator
     uses the own count to find which ticket the talk is on.
