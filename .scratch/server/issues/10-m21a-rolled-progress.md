# M21a: rolled-up progress

Type: task
Labels: wayfinder:task
Mode: HITL
Status: resolved (signed off by the operator, 25/11/2026)
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-93 (under TL-2)
Blocked by: none. It runs before M21's full-size run (09).

## Goal

A progress bar counts every ticket below its ticket, at any depth, each in
its own stage (decided by the operator, 25/11/2026). A parent In progress with
3 Done sub-tickets counts 1 in progress and 3 done. Today a bar counts only the
direct sub-tickets.

The bar shows on each card and in a ticket's header. Its "d/t done" text comes
from the same rolled-up counts.

Done when:
- `zig build test` passes, with tests for migration 5, each change that moves
  a total, the counts check and the level read.
- `npm run check` and `npm test` pass, with the contract suite run against the
  fake and the real binary. It includes a case at depth 3: a change three
  levels down shows in the top card's progress and in each header above it.
- On a copy of the operator's board, migration 5 fills the totals, and the
  counts check passes on the result.
- A browser check against the real binary and a real build passes in Zen and
  Chromium. A ticket moved to Done three levels down changes the top card's
  bar and "d/t done" with no reload.
- The gate is passed: server items get `mr-review`, `STYLE.md` and
  `TIGER_STYLE.md`; web items get `mr-review` and `WEB_STYLE.md`, each in a
  separate subagent. M21a is resolved only after the operator signs it off.

## Plan

Server (work-server builds them; work-3256 may take them if work-server is
still busy with M21):

1. **M21a.1 migration 5.** A table `stage_total(ticket, stage, count)`
   WITHOUT ROWID, the shape of `stage_count`. Migration 5 fills it from the
   current tree with a recursive query, as migration 4 did for comment totals.
2. **M21a.2 create.** A create adds 1 to its stage on every ticket of its
   trail (at most 31), in the same transaction.
3. **M21a.3 move.** A move that changes the stage takes 1 off the old stage
   and adds 1 to the new one on every ticket of the trail. A move in the same
   stage changes nothing. (Moves never change the parent.)
4. **M21a.4 remove.** A remove (of a ticket with no sub-tickets) takes 1 off
   its stage on every ticket of the trail.
5. **M21a.5 counts check.** A ninth query compares `stage_total` with a
   recursive count of the tree.
6. **M21a.6 level read.** Each `TicketCard.progress` comes from
   `stage_total`. A ticket's level gives `parentProgress`, the parent's
   rolled-up counts (null at the top level), next to `parentCommentCount`.
7. **M21a.7 MCP.** The MCP level tool gives the same numbers, with a test.
8. **M21a.8 design.** Design sections on the schema, the counts and the level
   answer say what the totals are and how they are kept.

Web (work-3256):

9. **M21a.9 types.** `LevelHead` gets `parentProgress` (null at the top),
   checked by `isLevel`.
10. **M21a.10 fake.** The fake API rolls progress up at any depth and gives
    `parentProgress`.
11. **M21a.11 contract case.** A case at depth 3 in the shared contract suite,
    run against the fake and the real binary.
12. **M21a.12 header.** The ticket header's bar and "d/t done" use
    `parentProgress`, not the column counts.
13. **M21a.13 browser check.** `.scratch/web/checks/rolled-progress.mjs`, as
    under "Done when".
14. **M21a.14 live check and gate.** Migration 5 on a copy of the operator's
    board, the browser check, then the milestone gate.

## Seams

- Server: the store's create, move and remove, seen through the level read;
  the counts check; migration 5 on a file at schema 4.
- HTTP and MCP: `GET /api/levels/{id}` and the MCP level tool, by the
  contract suite (fake and real binary).
- Web: the page, by the existing page tests with the fake, and the browser
  check on the real binary.

## Decided

- No bar at the top level, as today: the top has no parent ticket, so
  `parentProgress` is null there. This keeps M21a to what the operator asked.
- A ticket does not count itself, only the tickets below it ("every ticket
  below").
- The column counts on a level stay direct: a column holds only its own cards.
- The cards need no web change: they already show `TicketCard.progress`, which
  becomes rolled-up on the server.
- Totals are kept, not counted, in the same transaction (design: "counts are
  kept, not counted"). A change walks at most 31 ancestors, by the walk the
  comment totals use.

## Decisions taken with the approval (25/11/2026)

Both as recommended: the narrow `stage_total` table, and the header's "N
sub-tickets" line stays the direct count.

## Real decisions for the operator (asked)

1. **Storage.** Recommended: the narrow `stage_total` table. A level read
   costs what it does now, and a change writes small rows. The other option,
   4 count columns on `ticket` (as `comment_total` was done), rewrites each
   ancestor's whole row, which holds a description of up to 16 KB, on every
   change.
2. **The header's "N sub-tickets" line.** Recommended: keep it as the direct
   count, because it names the tickets on the level below. The other option is
   the rolled-up count, which then matches the bar's total "t".

## Item reviews (server, work-server)

The server items are built on branch `m21a` (worktree `~/wrk/devex/kanban-worktrees/m21a`), rebased onto main after TL-113; main is fast-forwarded to it when the items are done, and 4180 gets migration 5 only after M21a.4, so the live totals never drift.

- **M21a.1** (95a0faf; mr-review, STYLE.md, TIGER_STYLE.md): migration 5, `stage_total(ticket, stage, count)` WITHOUT ROWID; a missing row is 0. The migration fills it from the tree with a walk capped at 31 ancestors, so a damaged parent chain cannot make it loop. CHECKs refuse a count below 0 and a stage past Done; a ticket's rows go with it by the cascade. mr-review ran the fill on a 1,000,000-ticket tree (the sums agree; 1.9 s). Applied: the bounded walk and the test placed after migration 4's (must-fix); the stage CHECK test, the foreign-key pragma on its own with its reason, why TL-3 goes first (nits). After the rebase its list entry is `embedded(5, "0005_stage_total.sql")`, and TL-113's migrator writes its history row.
- **M21a.2** (b97d6e8; mr-review, STYLE.md, TIGER_STYLE.md): a create adds 1 to the Backlog total of each ticket above it, in its transaction. `lookup.ancestors_of` reads the numbers above a ticket once, with every check (at most 31, the count against the stored depth, each on the board; `Corrupt` otherwise); each change then writes its totals for them. The removed ticket's comment-total walk uses it too, so a stage change and a remove walk the chain once. STYLE.md: no findings. Applied: the shared walk (mr-review; TIGER_STYLE.md nit); no `RETURNING` on the upsert, which could never fail; the both-way precondition; no local `Trail` beside `store.Trail`; tests that a refused create (`DepthLimit`) and a create under a damaged chain (`Corrupt`, twice) change no total; the stage-total check shared in `testing.zig`. Decided: a row at 0 is the same as no row (a take leaves it, the upsert reuses it).
- **M21a.3** (mr-review, STYLE.md, TIGER_STYLE.md): a move to another stage takes 1 from the old stage's total and adds 1 to the new one's on each ticket above it, in its transaction; a move within its column changes nothing. `stage_total_take` (`count >= 1`, `RETURNING`) gives no row for a total that is missing or 0, which is `Corrupt`, never `Constraint`. A move never changes the parent, so the chain before and after is one. mr-review: PASS (worked every test by hand; refused moves write nothing; a failed take rolls back the counts too). Applied: `move_locked` was 75 lines, so the walk is `move_totals_above` with its asserts, and a guard clause returns for a move within the column (TIGER_STYLE.md must-fix; STYLE.md 5.4); the damage test covers a total at 0 and a missing row, says why each move is tried twice, then moves with the total sound and checks every count.
- **M21a.4** (mr-review, STYLE.md, TIGER_STYLE.md): a remove (of a ticket with no sub-tickets) takes 1 from its stage's total on each ticket above it, in its transaction. The chain is read once in every remove (one depth read, then at most 31 location reads; a top-level remove reads only its depth), and both walks use it: the comment totals (`remove_comment_totals_above`, renamed so "totals" names one kind) and the stage totals (`stage_totals_take`, now shared with the move). A removed ticket's own stage totals must sum to 0, else `Corrupt` (paired with the comment totals' own check); its rows, kept at 0, go by the cascade, as the comment now says. STYLE.md: no findings. Applied from mr-review and TIGER_STYLE.md: the take as a helper with its asserts; the own-totals check; a refused remove of TL-2 (which has a ticket above it), so the check can fail; damage tests on a chain of 3, so a take that ran first is rolled back (the move test too). From mr-review's deferred note: `lookup.ancestors_of` gives `Corrupt`, not an assert, when a depth read from the file does not match the parent, so damage cannot stop the server.
- **M21a.5** (mr-review, STYLE.md, TIGER_STYLE.md): the counts check has a ninth query, each ticket's stage totals against a recursive count of the tree: a ticket counts once, in its own stage, for each ticket above it, not for itself. Both sides are checked: a total wrong or missing, and a total kept with no ticket below in its stage. A row at 0 is the same as no row. Every change test that ends with `expect_counts` now also proves the stage totals through create, move and remove (331 tests). Applied: the missing-total case, and a total at 0 where tickets are below (must-fix, TIGER_STYLE.md and mr-review); the walk's bound built from `board.limits.depth_max - 1`, with why it is there (a damaged parent chain cannot loop), as in migration 5 (TIGER_STYLE.md must-fix; STYLE.md and mr-review nits); the list's comma layout. Kept: the bound (STYLE.md 5.2 asked to drop it; it stops a loop on damaged data).
- **M21a.6** (mr-review, STYLE.md, TIGER_STYLE.md): each card's progress, on the level's first page and on a column page, and the level's new `parentProgress`, come from `stage_total`; the column counts still come from `stage_count`. Applied: one helper `counts_by_stage` for both reads, with `progress_of` (stage totals) and `stage_counts_of` (column counts) as its callers (all three reviews); the `TicketCard.progress` and `Progress` comments now say every ticket below, and ticket counts by stage (must-fix, STYLE.md and TIGER_STYLE.md); `get_level` asserts each parent progress count is within `ticket_count_max` (TIGER_STYLE.md must-fix); a parent's total under its own column count is `Corrupt` in the read, as file data (TIGER_STYLE.md, STYLE.md rule 4.5); new tests for a card on a column page and for damaged stage totals (a count past the limit, and a missing total), proved by removing the check (mr-review); the `LevelParent` comment, bare ticket numbers and all four stages in the test, test names `top_progress` and `sub_progress`, and a rewrapped comment (nits).
- **M21a.7** (mr-review, STYLE.md, TIGER_STYLE.md): the MCP `get_level` gives the same numbers as the route, as it writes through `api.answer.level`. A contract test on a chain 3 deep, TL-3 moved to Done, checks `parentProgress` (null at the top, rolled up under TL-1) and TL-1's card progress; under the old direct count TL-1 would give Done 0. The tool description names `parentProgress` and card progress at any depth; snapshot updated. Applied: "by column", not "stage", in the tool text, as clients see columns only, and one "at any depth" (mr-review); the JSON compared with `api.answer.options`, the move checked as a success, the card count checked before indexing, and `expected` declared where it is used (TIGER_STYLE.md); ticket IDs in the test comment (mr-review nit). STYLE.md: no findings.
- **M21a.8** (mr-review, STYLE.md, TIGER_STYLE.md): design sections 3, 4 and 6 now describe `stage_total`: what it holds, how a create, a move and a remove keep it, the migration 5 fill, what is `Corrupt`, the counts check's ninth query, and `progress` and `parentProgress` in the level answer. Applied: the counts check runs in the tests only, not in `--check` (must-fix, mr-review and TIGER_STYLE.md); the migration 5 fill of an existing board (mr-review); the cost as reads of at most 31 tickets and at most 62 rows written (mr-review and TIGER_STYLE.md); the two other `Corrupt` cases (mr-review nit). STYLE.md: no findings (it has no rules for design prose).
- **For the M21a gate:** the counts check's seventh query (the comment roll-up `chain`) has no bound on its walk, so a damaged parent cycle would hang the test, not fail it (mr-review and TIGER_STYLE.md, pre-existing).

## Item reviews (web, work-3256)

- **M21a.9-10 types and fake** (`ad4e0f0`, one commit: the type does not
  compile without the fake). WEB_STYLE: Web 4.1 forbids patching
  `parentProgress` locally (applied: the re-read corrects it); a missing
  whitespace boundary test (applied). mr-review: a first sub-ticket drew a
  0/0 bar (applied in M21a.12); the `ProgressBar` comments said direct
  sub-tickets (applied); a wrong ticket named in a test comment (applied);
  `isLevel` now checks each stage against the column count plus the loaded
  cards' progress (applied, with a test); a `Progress` type (applied).
- **M21a.12 header** (`2a75ad3`). The bar shows when the progress counts
  any; `TicketView` takes its ticket from the level, so no second prop can
  disagree with it; a dead `?? 0` gone. Reviews as above (one review round
  covered 9, 10 and 12).
- **M21a.11 contract case** (`f2c6325`): passes on the fake and the real
  binary.
- **M21a.13 browser check** (`f6f9f06`). mr-review: the bar was not read, only
  one header, the check could open the operator's board, a fixed wait for the
  server, no exit code (all applied: it now runs on a board of its own, waits
  for "listening on", reads the bar and the text on the top card and all three
  headers, both ways, and exits 1 on a failure). WEB_STYLE: comments, names,
  a needless branch (applied). Passes in Zen and Chromium, 12 of 12 each.
- **M21a.14 live check.** 4180 runs `862317d` (migration 5, by work-server,
  with a backup) and the web `f2c6325`. On a fresh copy of the live board,
  every `stage_total` row matches a recursive count of the tree (14 rows, none
  missing or extra). The browser check passes on 4180's binary and build.

## Gate (web, work-3256)

**Round 1** (mr-review and WEB_STYLE.md, of `862317d..f6f9f06`):
- WEB_STYLE: no findings.
- mr-review: the contract case's same-stage move was a no-op (round 2 found
  the first fix still moved TL-4 to where it was; now a second ticket goes to
  the top of Done, TL-4 moves back above it, and the order is checked); the edits test overwrote
  `parentProgress` before comparing (now it first checks the page kept it);
  the `withColumn` comment named the wrong re-read (fixed); the fake walked a
  family twice (fixed); `isLevel` names and comment (fixed); these records.

**Round 2** (reviews of `d081cd9`):
- WEB_STYLE: no findings.
- mr-review: the reorder still put TL-4 where it was (fixed, with an order
  check); the `expectMatchesApi` comment said progress was not compared
  (fixed); `progressBelow` takes an ID and its family (nit, kept: both
  callers are in the same file and the comment states it).

**Round 3** (reviews of `076b1ca`):
- WEB_STYLE: no findings.
- mr-review: the order check now uses the `columnIds` helper, and checks the
  order before the reorder too; a repeated comment removed.

**Round 4** (reviews of `2ee8909`): mr-review and WEB_STYLE found nothing
new. Web gate passed. With the server half passed, both halves of the M21a
gate have passed; M21a waits for the operator's sign-off.

## Gate (server half, work-server)

- **Round 1** (mr-review, STYLE.md, TIGER_STYLE.md over `9061c4e..862317d -- server`). All applied:
  - The seventh counts-check query (comment roll-up chain) had no hop cap, so a parent loop made the check run without end. It now stops at `lookup.ancestor_count_max` above the comment's ticket. A new test, "the counts check ends on a parent loop", hung before the fix and passes after it (all three reviews).
  - The ninth query's cap comes from `lookup.ancestor_count_max`, not a second `depth_max - 1` (mr-review).
  - Migration 5 cannot change (it is live, with a checksum). Two tests now tie its literal walk cap and its stage CHECK to `lookup.ancestor_count_max` and `board.Stage` (TIGER_STYLE.md, mr-review).
  - `create_locked` was 75 lines. A new `stage_totals_add` (the pair of `stage_totals_take`) serves create and move (TIGER_STYLE.md must-fix, mr-review). The depth is computed once in create (TIGER_STYLE.md).
  - `ancestors_of`: the parent-and-depth guard is gone, as the count check after the walk refuses the same cases (STYLE.md 5.2; this also settles TIGER_STYLE.md's compound-condition nit). There is a postcondition assert `count == depth - 1` (TIGER_STYLE.md).
  - `comments.add_rollup` now uses `ancestors_of` in place of its own walk, with one helper, `add_rollup_row`, for each row (mr-review reuse); round 2 replaced it, see below.
  - A remove calls `remove_comment_totals_above` with no guard for 0 comments, as the general path handles 0 (STYLE.md 5.2).
  - The level read checks the parent's totals against the column counts once, before the column loop. It no longer copies `LevelParent` for each stage (TIGER_STYLE.md, mr-review).
  - The blank line between two functions in `tickets.zig` is back (mr-review).
  - Not changed: `stage_counts_of` returns `TicketCard.Progress` ("ticket counts, by stage" fits both uses), and the three file-local `expect_json` helpers (different shapes). mr-review noted both as judgement calls, not findings.
- **Round 2** (the three reviews over 45f3c44). mr-review and STYLE.md: no findings. TIGER_STYLE.md: two should and one nit, all applied. `add_rollup_row` took two `u32` arguments by position and looped one level up. It is now `add_rollup_rows(writer, comment_number, ticket_numbers)`, which takes a slice and loops inside, as `stage_totals_add` does. `add_rollup` asserts that `ancestors_of` gave `ticket_depth - 1` tickets, so the postcondition of the old walk is kept.
- **Round 3** (the three reviews over 9e46edc). mr-review and STYLE.md: no findings. TIGER_STYLE.md: two findings, both applied. `add_rollup_rows` asserts that each ticket number is at least 1 (the old helper's check). A comptime assert states that `ancestor_count_max >= 1`, so the comment's own ticket fits the length bound.
- **Round 4** (the three reviews over 3f4f1a8). STYLE.md and TIGER_STYLE.md: no findings. mr-review: one nit, applied. The comment on the comptime assert said "above one", which reads as "greater than 1". It now says that the one-item slice of the comment's own ticket fits the bound of `add_rollup_rows`.
- **Round 5** (the three reviews over 5c12a82, one comment): no findings in any review. The server half of the gate has passed (25/11/2026). The web half (work-3256) and the operator's sign-off are still open, so the milestone is not resolved.

## Sign-off

The operator signed off M21a on 25/11/2026 (through work-kanban). M21a is
resolved.
