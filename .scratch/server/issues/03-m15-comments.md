# M15: Comments in the store

Type: task
Labels: wayfinder:task
Mode: HITL
Status: in progress
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: 02 (M14, signed off)

## Goal

The store keeps the board's comments. A comment is added to one ticket and is rolled up to every ticket above it, so a ticket's sidebar reads the comments of its whole subtree, newest first, a page at a time. Removing a comment, or a ticket with its comments, keeps every count right and reads no whole table. The store also gives the two temporary whole-board reads, which the page uses until M19. There is no HTTP yet (M16).

Done when (design section 10):
- Zig tests pass. They cover:
  - every comment case in `web/src/lib/fake-api.test.ts`;
  - each comment limit at its edge and one past it;
  - the roll-up at depth 1 and at depth 32;
  - paging through a ticket's comments while comments are added and removed;
  - the counts after each change, `totals.comments` and each ticket's `comment_count` included.
- The query-plan test passes.
- The gate is passed (`mr-review`, `STYLE.md`, `TIGER_STYLE.md`, each in a separate subagent). M15 is resolved only after the operator signs it off.

The rules, from `api.ts` and `types.ts`, as they change for the server (design section 4):
- **IDs:** `C-` and a number from 1 to 99,999,999, never reused. A malformed ID is `invalid_id`, and one not on the board is `not_found`.
- **Text:** trimmed of ASCII space, tab, carriage return and line feed only, as names are. Blank gives `blank`, and over 2,000 characters (Unicode code points) gives `too_long`. Line breaks inside are kept.
- **Limits:** 10,000,000 comments on the board, 10,000 on one ticket itself, and number 99,999,999 at most. Each gives `comment_limit`.
- **Error order:** `invalid_id`, `not_found`, `blank`, `too_long`, `bad_schedule`, `bad_position`, `has_sub_tickets`, `ticket_limit`, `depth_limit`, `comment_limit`. `comment_limit` joins the end of `board.refusal.order`, as in `api.ts`.
- **Time:** a comment is stamped with the time the store receives it, given by the caller (`now`), as the ticket changes are.

Carried from M14 (recorded on its ticket and in the design):
- Removing a ticket takes its comments from `totals.comments`. Its comments and their roll-up rows go by the schema's cascades.
- Roll-up rows go without a full scan. `comment_rollup.comment` has a cascade from `comment`, and SQLite finds those rows by that column. Today no index starts with it, so each removed comment scans the whole table.
- The counts check covers `totals.comments`, each ticket's `comment_count`, and the roll-up rows.

## Test seams (approved by the operator on 23/11/2026)

- **`board`**, pure functions with no SQLite:
  - `comment_id.parse` and `comment_id.format`;
  - `text.clean_comment`;
  - `refusal`, with `CommentLimit` in its order.
- **`store.comments`**, the comment changes on a `Store` opened on a temporary file: `add` and `remove`. Tests see their results only through the reads below, not through SQL of their own. As in M14, SQL is used only to set limits up and to write damaged rows.
- **`store.levels`**, the reads on the same store: `list_comments` (paged and rolled up), and the temporary `list_all_tickets` and `list_all_comments`.
- **`store.tickets.remove`**, again, for a ticket with comments.
- **`store.Statements`**, through the query-plan test.
- **`store.testing`'s counts check**, which every change test ends with.

## Plan

`board` module:
- [x] 1. **`board.limits` for comments.** `comment_chars_max` (2,000), `comment_count_max` (10,000,000), `ticket_comment_count_max` (10,000), `comment_page_comment_count` (50), and `whole_board_count_max` (10,000, the limit of the two temporary reads). Derived: `comment_bytes_max`. Comptime checks against the others (for example, a comment number fits `generated_number_max`).
- [x] 2. **`board.refusal.CommentLimit`.** Add it to the error set, at the end of `order`, with the code `comment_limit`. Test: the codes match `types.ts`'s `ApiErrorCode`, minus `sub_ticket_limit` only.
- [x] 3. **`board.comment_id`.** `parse("C-12")` gives 12, and `format(12, buffer)` gives "C-12". A malformed ID gives `InvalidId`: no prefix, lower case `c-`, a leading zero, 0, over 99,999,999, extra text. It shares the number rules with `ticket_id`, written once. Tests: the cases in `types.test.ts`.
- [x] 4. **`board.text.clean_comment`.** The same trim; `Blank` for nothing left; `TooLong` past 2,000 code points. Tests: line breaks kept, exactly 2,000 four-byte characters pass and 2,001 fail, only spaces gives `Blank`.

`store` module:
- [x] 5. **Migration 3: `comment_rollup_comment`.** `CREATE INDEX comment_rollup_comment ON comment_rollup (comment)`, so the cascade from a removed comment finds its roll-up rows by index. The schema snapshot shows it. Test: the migration runs on a version-2 file with comments in it.
- [x] 6. **`store.Comment`.** What `add` returns and the reads give: number, ticket, text (a fixed buffer from the limit), and time. A row read back is checked as `Ticket`'s are (`Corrupt` for any value the store could not have written). Test: a row read back, and damaged rows.
- [x] 7. **Comment statements.** The insert (giving the comment back), the roll-up insert, the delete, the reads by number and by page, the comment's last number, and the count changes (`totals.comments`, `comment_count`). Each in `store.Statements`. Test: each prepares on the newest schema.
- [x] 8. **`store.comments.add`.** Checks, in order: the ticket exists (`NotFound`), the text's rules, then the limits (`CommentLimit` from `totals.comments`, from the ticket's `comment_count`, and from the next number). Then it inserts the comment, writes one roll-up row for the ticket and for each ticket above it (at most 32, walking the parents), and adds 1 to the ticket's `comment_count` and to `totals.comments`. Tests: on a top-level ticket and at depth 3; the text kept as trimmed; each refusal and the error order (taking its cases from `board.refusal.order`).
- [x] 9. **`store.comments.add` limit tests.** The 10,000,000th comment passes and the next gives `CommentLimit`, with `totals` set by SQL. The 10,000th comment on one ticket passes and the next gives `CommentLimit`, with `comment_count` set by SQL. Number 99,999,999 passes and the next gives `CommentLimit`.
- [x] 10. **`store.comments.remove`.** `NotFound` for a comment not on the board. It deletes the comment (its roll-up rows go by the cascade, through the new index), and takes 1 from the ticket's `comment_count` and from `totals.comments`. Tests: removed twice gives `NotFound`; the next comment's number is never one given before.
- [x] 11. **`store.tickets.remove` with comments.** It takes the ticket's `comment_count` from `totals.comments`. Its comments and their roll-up rows go by the cascades. Tests: a ticket with comments goes, and the comments are gone from its parent's roll-up; the counts check passes after it.
- [x] 12. **`store.levels.list_comments`.** The comments on a ticket and on every ticket under it, newest first, 50 at a time, from `comment_rollup`, after an optional cursor (the last comment's number: numbers only grow, so a cursor never moves). `NotFound` for a ticket not on the board. Tests: the roll-up at depth 1 and at depth 32 (a comment on the deepest ticket shows on every ticket above it); paging to the end gives every comment once, in order; paging while comments are added and removed skips or repeats none of the comments that stayed; after a ticket with comments is removed, its parent's roll-up no longer lists them (moved from item 11).
- [x] 13. **The temporary whole-board reads.** `list_all_tickets` (every ticket, in board order: by parent, then stage, then key) and `list_all_comments` (every comment, oldest first). Each runs in one read transaction and passes each row to a function the caller gives, so the store holds no list of its own. Each refuses a board over 10,000 tickets or comments (`BoardTooLarge`, which M16 sends as `503`). Tests: both orders; a board at 10,000 passes and one more is refused, with `totals` set by SQL.
- [ ] 14. **Counts check for comments.** `store.testing` also compares each ticket's `comment_count` and `totals.comments` with the real comments, and the roll-up rows with each comment's depth. Every comment change test ends with it. Test: each damaged count is found by its own check.
- [ ] 15. **Query-plan test for comments.** The new statements are in the test. The two whole-board reads are the only statements allowed to read a whole table, named in the test, because a board over 10,000 never reaches them. Test: a remove of a comment and of a ticket with comments reads no whole table (checked with the writer's foreign keys on).
- [ ] 16. **Docs.** `server/BRIEF.md` (comments, the roll-up, the whole-board reads), `server/MILESTONES.md` if anything changed, and the design if the plan differed from it.

Each item gets the three reviews, its findings applied, and its own commit (`M15.1: comment limits`, and so on). Then the milestone gate. Nothing is pushed.

## Comments

- 23/11/2026: plan written from [the design](../design.md), sections 3, 4, 5 and 10, from `api.ts`, `types.ts` and `fake-api.test.ts`, and from the items M14 carried. Decided without asking:
  - The index on `comment_rollup (comment)` (migration 3), not deletes by `ancestor`. Removing one comment fires the same cascade, so `remove` needs the index too. Its cost is a second index entry for each roll-up row; the bench in M20 records the file size.
  - The whole-board reads hand each row to a function the caller gives, inside one read transaction. 10,000 tickets in `Ticket` buffers would need about 160 MB, and the store keeps no allocator.
  - The comment route refuses over 10,000 comments, as the ticket route does over 10,000 tickets (the design names only the tickets).
  - A page of comments is 50 (design section 5). The MCP `get_ticket`'s 20 newest comments come in M17.
- 23/11/2026: the operator approved the plan and its test seams (through comms-3256). Run all 16 items, then the gate until a round finds nothing new; stop at "gate passed" for the sign-off.
- 23/11/2026, item 1: constants with comptime checks (each against its parent limit), so no runtime test. The page size is `comment_page_comment_count`, after `level_page_card_count`, not the plan's `comment_page_count`.
- 23/11/2026, item 1 reviews. `STYLE.md`: no findings. All three: the byte-limit comment names comments too. `mr-review` and `TIGER_STYLE.md`: the whole-board comment says "no bigger than", as the checks are `<=`. All applied.
- 23/11/2026, item 2 built test first: the codes test with `comment_limit` added failed (red: one code more than the order), then passed. Reviews: `mr-review` (pass; nothing else switches on `Refusal`), `STYLE.md` and `TIGER_STYLE.md`: no findings.
- 23/11/2026, item 3 built test first: tests that a comment ID reads back, is refused when malformed (`c-4` among them) and round-trips failed to compile (red), then passed. The number rule is written once, in the generic `board/Id.zig` (`Id(prefix)`).
- 23/11/2026, item 3 reviews. `mr-review`: pass (the rule matches `types.ts`'s `commentIdPattern`; `ticket_id` unchanged). `STYLE.md` 1.1 and 1.2, `TIGER_STYLE.md`: the file returns a type, so it is `Id.zig`. `STYLE.md` 1.4: `ticket_id.zig` and `comment_id.zig` were thin wrappers, so `board.ticket_id` and `board.comment_id` are now re-exports in `root.zig` (`Id("TL-")`, `Id("C-")`) and both sets of tests live in `Id.zig`; callers are unchanged. All three nits: `root.zig`'s doc names comment IDs, and its re-exports stay in order. All applied.
- 23/11/2026, item 4 built test first: tests that a comment is trimmed, keeps its line breaks, may not be blank, holds 2,000 characters and refuses 2,001 failed to compile (red), then passed. Reviews: `mr-review` (pass; the order matches `fake-api.ts`, as a blank text cannot also be too long); `STYLE.md`: no findings; `TIGER_STYLE.md`: the comment tests sit with the other tests, before the `repeated` helper. `mr-review` nit: spaces alone are a blank case too. `clean_comment` keeps its own small body, as `clean_name` and `clean_description` do. All applied.
- 23/11/2026, item 5 built test first: a test that migrates a version-2 board with a comment and checks the comment delete's plan failed (red: the plan read the whole roll-up table), then passed with migration 3.
- 23/11/2026, item 5 reviews. `STYLE.md`: no findings. `mr-review`: the design's schema shows migration 3, and its M15 row names the index as chosen; the plan check is the shared one, so `plan_scan_count` (and `plan_names`) moved to `store/testing.zig`, which both tests use; the version-2 board is built by `migrate`, not by hand. `TIGER_STYLE.md`: the plan must name `comment_rollup_comment`, not only lack a scan; the roll-up rows are shown to last through the migration before the delete; the count read checks `.done`; the plan loop is bounded and the column named (through the shared checker); one `version_before`. All applied.
- 23/11/2026, item 6 built test first: tests that a comment row reads back into a `Comment` and that damaged rows are `Corrupt` failed to compile (red), then passed. Two row readers: `comment_text` and `time`.
- 23/11/2026, item 6 reviews. `mr-review`: the store asserted only part of a time's shape when it wrote one but checked all of it when it read, so a time could be written that read back `Corrupt`; one rule, `tickets.is_time`, now serves both (`assert_time` asserts it, `row.time` checks it). `mr-review` and `TIGER_STYLE.md`: damaged rows also cover a bad digit and a bad last character in the time, invalid UTF-8, and numbers past the largest; the longest comment (2,000 four-byte characters) reads back; the test says why foreign keys are off; the upper bound of `text_bytes` is asserted in `read` and `text`; the rest of the buffer is checked zero. `STYLE.md` 5.4: the shape check is one flat guard. `mr-review`: `row.zig`'s docs name comment rows. All applied.
- 23/11/2026, item 7: the comment statements, written ahead of items 8 to 12; the existing tests (every statement prepares; no statement reads a whole growing table, with foreign keys on) cover them. Decided without asking: the two whole-board reads scan by design, so their statements come with item 13 and the allow-list.
- 23/11/2026, item 7 reviews. `mr-review` (pass; every plan a search, the pages newest first from the primary key): `comment_delete` gives back the comment's ticket, so a remove needs no read first (no row is `NotFound`). `STYLE.md`: no findings. `TIGER_STYLE.md`: the imports in order; "count of comments" where a count is read; why the board's comment count can change by more than one. All applied.
- 23/11/2026, item 8 built test first: a test that a comment is added at the top and at depth 3 failed to compile (red), then passed. The tests see the comment count through `get_level`'s card until the reads of items 12 and 14 exist. `first_in_order` moved to `store/testing.zig`, shared by both change files.
- 23/11/2026, item 8 reviews. `mr-review` (pass; the order matches `fake-api.ts`, and the per-ticket limit is the server's own) and `TIGER_STYLE.md`: the ticket's stored depth now bounds the roll-up walk exactly, and a chain shorter or longer than it is `Corrupt`. `TIGER_STYLE.md`: `comment_number_last` and `ticket_comment_count`, not the ticket-side names; the roll-up takes a named `Rollup` and the test helper a named `TestCard`, so two numbers cannot be swapped; the time read back is asserted; the imports in order. `STYLE.md` 3.5: the top level's `null` is named (`level_top`). `mr-review`: the file doc says "then the commit". All applied.
- 23/11/2026, item 9: tests only, for item 8's checks. They passed at once; changing each limit check from `>=` to `>` made all three fail.
- 23/11/2026, item 9 reviews. `mr-review`: each limit's test also checks the order against the text (too long and blank are refused first), as M14's limit tests do, not the per-ticket test alone. `STYLE.md` 2.3: the SQL helper is the method `TestCounts.sql`. `TIGER_STYLE.md`: the counts' consistency is asserted at compile time; the fields are named as `add` names them; the SQL is `counts_sql`; the setup helper is `test_limit_store_open`, checks the board it makes, and groups its cleanup; the per-ticket test checks the comments it adds and says it checks the order. All applied.
- 23/11/2026, item 10 built test first: a test that a comment is removed once and its number is never given again failed to compile (red), then passed. The delete gives back the comment's ticket, so it is the lookup too; the roll-up rows go by the cascade.
- 23/11/2026, item 10 reviews. `mr-review` (pass) and `TIGER_STYLE.md`: the damaged-count test is a table (the ticket counting none, the board counting none, and the ticket counting more than the board, which pairs `add`'s check), and a second try shows the refused remove deleted nothing. `TIGER_STYLE.md`: the argument and the ticket given back are asserted. `mr-review`: a comment says the delete is the lookup and a refusal after it rolls it back. `STYLE.md`: no findings. All applied.
- 23/11/2026, item 11 built test first: a test that a ticket removed with its comments takes them from the board's count failed (red: the board stayed full), then passed. It sees the board's count through the comment limit, as no read gives the totals. Its roll-up check moves to item 12 (no read lists the roll-up yet) and its counts check to item 14.
- 23/11/2026, item 11 reviews. `STYLE.md`: no findings. `mr-review` and `TIGER_STYLE.md`: the new `Corrupt` guard (a board counting fewer comments than the ticket holds) has a test, which also shows nothing was deleted; the test comment states its setup rightly. `TIGER_STYLE.md`: the setup uses `TestCounts.sql`, with its checks; a comment says the count is read before the delete, which takes the row with it. `mr-review`: item 12's tests now include the removed ticket's comments leaving its parent's roll-up. All applied.
- 23/11/2026, item 12 built test first: a test that a comment rolls up to every ticket above it, at depth 1 and 32, failed to compile (red), then passed; then paging to the end, paging while comments are added and removed, and a removed ticket's comments leaving its parent's roll-up. The cursor is the last comment's number: numbers only grow, so it never moves, even when its own comment is removed.
- 23/11/2026, item 12 reviews. `STYLE.md` 2.2: filling the page is the method `CommentPage.read`. `TIGER_STYLE.md`: the read takes a named `CommentCursor` (ticket and `before`), so the two numbers cannot be swapped and the `null` is named; the newest-first order comes from the roll-up's own key, so it is asserted (in the loop and again over the page) and not a `Corrupt` no test could reach; the page edges are tested (no comments, exactly one page, one past it, a cursor below the oldest); the test helpers bound their loops with `@divFloor` and name their counts. `mr-review` (pass): the paging test also removes the cursor's own comment; every comment is asserted older than the cursor. `TIGER_STYLE.md` nit: the file doc names comment pages. Carried to M16: a 50-comment page is about 400 KB, so a handler keeps it off a small thread stack; the route refuses `before=C-0` before the store. All applied.
- 23/11/2026, item 13 built test first: a test that the whole-board reads give every ticket in board order and every comment oldest first failed to compile (red), then passed. Each passes rows to a caller's `Visitor` type (with its own `Error` set) inside one read transaction. Brought forward from item 15: the query-plan test names the two whole-board statements as the only ones allowed to read a whole table, as they would otherwise fail it.
- 23/11/2026, item 13 reviews. `STYLE.md`: no findings. `mr-review` and `TIGER_STYLE.md`: rows are checked against the count read, not the limit (more rows than the count is `Corrupt`, with a test); the order test proves the stage term (a later stage with a smaller key); the refusal test proves `BoardTooLarge` comes before any row. `TIGER_STYLE.md`: the order is asserted in both loops; one top-level `WholeBoardRead(Visitor)` holds both snapshots, named for their callers; the statements sit after the totals; the allow-list checks its two reads still scan; the test visitor bounds its buffer. Carried to M16: start the `200` on the first row or after a read that passes none; give these routes a write timeout, as a slow client holds a reader and an old snapshot; close the connection on a failure after rows were sent. All applied.
