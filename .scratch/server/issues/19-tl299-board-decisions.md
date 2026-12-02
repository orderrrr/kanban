# TL-299: board-level decisions

Type: task
Labels: wayfinder:task
Mode: HITL
Status: resolved 02/12/2026: all 21 items built, gates passed, merged (24fbf7d), deployed with migration 12 and pushed. plan approved by the operator on 02/12/2026 (all 21 items; real decision 1 as recommended: a removed ticket's decisions are still removed with it). Built on branch `tl299` (worktree `~/wrk/devex/kanban-worktrees/tl299`). Item 20 (merge, deploy, TL-295, nix settings) is the main agent's, after the gate.
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-299 "Board-level decisions" (under TL-2), In progress.
Blocked by: none.
Replaces: [the TL-0 Inbox plan](19-tl299-inbox-tl0.md), set aside by the operator before any code.

## Goal

A decision may belong to the board itself, with no ticket (decided by the
operator, 02/12/2026). It shows in the top-level Decisions panel, marked
"on the board" where a decision on a ticket shows its ticket. The kanban
plugin asks there when its session has no ticket, and its `inboxTicket`
option goes. Then the old Inbox, TL-295 with its test decision D-4, is
removed from the live board and the nix setting is dropped.

## Done when

- `zig build test` passes, with tests that a board at version 11 migrates
  with every decision, option, roll-up row and total the same and the next
  decision number unchanged, and that a decision with no ticket is asked,
  recorded, listed, read, decided and reopened, counting only on the board.
- `npm run check` and `npm test` pass, with the contract suite run against
  the fake and the real binary: a decision asked on the board is listed at
  the top level only, counts in the top level's open count, and reads back
  with `ticketId` and `ticketName` null. The Decisions panel shows "on the
  board" for it.
- The plugin's tests pass, and its contract check asks on the board when
  the session has no ticket and when its ticket is gone.
- The migration ran on a `.backup` copy of the live board first (item 19),
  with the numbers on TL-299.
- On 4180 after the deploy: a question from a session with no ticket lands
  in the top-level Decisions panel marked "on the board"; TL-295 and D-4 are
  gone; `pluginConfigs.kanban` is gone from the nix settings.
- The gate is passed (the Zig gate for the server items, the web gate for
  the web and plugin items) until a round finds nothing new. TL-299 is
  resolved only after the operator signs it off.

## Findings (02/12/2026, main da549a0)

### The roll-ups already have a board row

- `decision_rollup` (migration 6) holds one row per decision for its ticket,
  each ticket above it, and the board (ancestor 0, `Statements.ticket_board`).
  `decision_total` keeps the counts the same way, with ticket 0 as the board.
  Neither table has a foreign key to `ticket`, so the board row needs no
  ticket.
- A decision with no ticket then needs exactly one roll-up row, the board's,
  and adds 1 to the board's total. Nothing new is needed in those tables, and
  no migration of their rows.
- **The top level's open count is the board's total.** `levels.zig` reads
  `totals_read(reader, parent orelse ticket_board)`, so the header's count
  and the panel's tabs at the top count a board-level decision with no change.
  The level read's check that the cards' open decisions add up to at most the
  parent's still holds: the board's total is the cards' sum plus the
  board-level decisions.
- `list_decisions` with no parent reads the board's roll-up rows, so it
  would list a board-level decision, but for the join below.
- `state_move` (decide and reopen) expects `depth_of(ticket) + 1` roll-up
  rows; a board-level decision has 1.
- The live event streams count changes and name no ticket, so they need no
  change.

### The decision table needs its ticket

- `decision.ticket` is `INTEGER NOT NULL REFERENCES ticket(number) ON DELETE
  CASCADE` (migration 6). SQLite cannot drop a `NOT NULL` with `ALTER
  TABLE`; the table must be rebuilt.
- `decision_option` and `decision_rollup` reference `decision` with `ON
  DELETE CASCADE`. With foreign keys on, `DROP TABLE decision` deletes every
  row first and the cascades empty both tables. Migration 8's comment says
  this is why it added triggers in place of a rebuild.
- SQLite's documented rebuild (`ALTER TABLE` page, "Making Other Kinds Of
  Table Schema Changes") turns foreign keys off, rebuilds, runs
  `PRAGMA foreign_key_check` and commits. `PRAGMA foreign_keys` cannot change
  inside a transaction, and the migrator (`migrate_apply`) runs each
  migration inside its own `BEGIN IMMEDIATE`. So the migrator needs a way to
  run one migration with foreign keys off.
- The rebuild must keep the `sqlite_sequence` row: `AUTOINCREMENT` never
  gives a number twice, and a copy of the rows records only the highest
  number still on the board, not the highest ever given.
- Migration 8's two triggers on `decision.option_count` and the index
  `decision_ticket` go with the old table and must be made again.

### Reads leave a board-level decision out

- `Decision.select` and the decision pages (`Statements.zig`) use `JOIN
  ticket ON ticket.number = decision.ticket`: an inner join, so a decision
  with no ticket is never read. `Decision.zig` has a test that says so ("A
  decision on no ticket is not here").
- `Decision` holds `ticket: u32` and `ticket_name`. `answer.decision` writes
  `ticketId` and `ticketName` as strings. `decisions.Ask.ticket` is a `u32`,
  and about 12 assertions say a decision's ticket is `>= 1`.

### The ways in

- **HTTP:** `POST /api/tickets/{id}/decisions` asks and
  `POST /api/tickets/{id}/decisions/recorded` records (`route.zig`).
  `/api/decisions` has only `GET /api/decisions/{id}` and the answer's
  `PUT` and `DELETE`; a `POST` there is free.
- **MCP:** `ask_decision` and `record_decision` require `ticket_id`.
  `get_decision` and `list_decisions` share `answer.decision`.
- **Web:** `types.ts`'s `Decision` and `StoredDecision` take `ticketId` as
  a ticket ID and `ticketName` as a clean name; `api.ts`, `http-api.ts` and
  the fake ask on a ticket. `DecisionPane.svelte` shows
  `<TicketLink id={decision.ticketId} name={decision.ticketName} />` in each
  decision's meta line.
- **Plugin:** `register.ts` asks on the session's ticket, else on
  `inboxTicket`; with neither it asks nothing and adds `noTicketLine`
  ("…the plugin's inboxTicket option is empty…"). `mirror.ts`'s
  `askOnBoard` asks on the ticket, then once on the Inbox when the ticket is
  gone (`not_found`). `plugin.json` declares `inboxTicket`; the README's
  set-up step 3 makes an Inbox ticket; `checks/contract.mjs` makes one with
  `create_ticket`; `skills/kanban/SKILL.md` says to `ask_decision` "on the
  ticket".
- **The plugin loads from the main checkout:** the nix settings set
  `CLAUDE_CODE_PLUGIN_DIRS` to `~/wrk/devex/ticket-lifetime/kanban/claude-plugin`.
  The plugin change goes live for each new session as soon as it is on main,
  whether or not 4180 runs the new server.
- **Live:** `~/.local/share/kanban/board.db`, in WAL mode. TL-295 "Inbox" is
  at the top level with no comments and one decision, D-4, a test of the
  question box ("Nothing, test only", 02/12/2026). The nix settings
  (`~/opt/nix-config/dotfiles/claude/settings.json`) hold
  `pluginConfigs.kanban.options.inboxTicket = "TL-295"` and nothing else
  under `pluginConfigs`.

## The design

- **The migrator runs a migration with foreign keys off when it says so.**
  `Migration` gets a field `foreign_keys: enum { on, off }`, `on` for 1 to
  11. For `off`, `migrate_apply` runs `PRAGMA foreign_keys = OFF` before its
  transaction, runs `PRAGMA foreign_key_check` after the migration's SQL and
  before the commit (any row refuses the migration as `ForeignKeyBroken` and
  rolls it back), and runs `PRAGMA foreign_keys = ON` after, on success and
  on failure.
- **Migration 12** (`0012_decision_board.sql`, foreign keys off): makes
  `decision_rebuilt` as migration 6's `decision` with `ticket INTEGER
  REFERENCES ticket(number) ON DELETE CASCADE` (null for the board), copies
  every row, carries the `sqlite_sequence` value over, drops `decision`,
  renames the new table to `decision`, and makes the index `decision_ticket`
  and migration 8's two triggers again. `decision_option` and
  `decision_rollup` keep their text `REFERENCES decision(number)`, which then
  names the new table.
- **The store:** a decision's place is a sum type, `Place = union(enum) {
  board, ticket: u32 }`, in `decisions.Ask`; `Decision` holds `place:
  union(enum) { board, ticket: struct { number, name } }`. A board-level ask
  checks no ticket, writes `ticket` null, adds one roll-up row (the board)
  and 1 to the board's total. `state_move` expects 1 roll-up row for the
  board, `depth + 1` for a ticket. The reads use `LEFT JOIN ticket`; a row
  with a ticket number and no ticket name is `Corrupt`.
- **HTTP:** `POST /api/decisions` asks on the board and
  `POST /api/decisions/recorded` records on the board, with the same bodies
  and refusals as the ticket routes (no `not_found`). A decision's shape
  gives `ticketId: null, ticketName: null` on the board.
- **MCP:** `ticket_id` becomes optional in `ask_decision` and
  `record_decision`: left out, the decision is on the board. The four
  decision tools' descriptions say so, and that `ticketId` null means on the
  board.
- **Web:** `Decision.ticketId` and `ticketName` are both strings or both
  null. `askDecision` and `recordDecision` take a ticket ID or null. The
  fake keeps board-level decisions under the top level only. The panel shows
  "on the board" in place of the ticket link.
- **Plugin:** a session with no ticket asks on the board; a session whose
  ticket is gone asks once more on the board. The answer lines name "the
  board" where they name a ticket, for example `Board: D-41 on the board
  answered.` `inboxTicket` goes from `plugin.json`, `register.ts`, the
  README and the tests; `noTicketLine` goes.
- **Live steps (the main agent's, after the gate):** deploy main to 4180
  (the migrator copies the file to `board.db.before-12` first); remove
  TL-295, which removes D-4 by the cascade; remove `pluginConfigs` from the
  nix settings; the operator runs `hms`.

## Seams

- Server: the migrator and its tests on a file at each earlier version; the
  store's decisions, seen through `decisions.zig`'s tests and the counts
  check; the level read's totals; the answer writer; the routes; the MCP
  tool table snapshot.
- HTTP and MCP: the contract suite (fake and real binary).
- Web: `decision-shapes.test.ts`, `http-api.test.ts`,
  `fake-decisions.test.ts`, `board/decisions.test.ts` and the panel's tests.
- Plugin: `question-hook.test.ts`, `board.test.ts`, the tests of `mirror.ts`,
  and `checks/contract.mjs` against a real binary.
- Work goes on in the worktree `~/wrk/devex/kanban-worktrees/tl299`, branch
  `tl299`.

## Plan

Each item gets its reviews (Zig items: `mr-review`, `STYLE.md` and
`TIGER_STYLE.md`; web and plugin items: `mr-review`, `code-style` and
`WEB_STYLE.md`; each in its own subagent), its findings applied and its own
commit (`TL-299.1: …`). Tests come first (the `tdd` skill).

Server:

- [ ] 1. **Migrations with foreign keys off.** The `foreign_keys` field and
  `migrate_apply`'s steps. Tests with a test list of migrations: a rebuild
  of a referenced table keeps its child rows; a migration that leaves a
  broken reference is refused as `ForeignKeyBroken`, changes nothing, and
  leaves foreign keys on; foreign keys are on after a good one.
- [ ] 2. **Migration 12.** Tests: a version-11 file with open and decided
  decisions at depth 3, with options and notes, migrates with every row of
  `decision`, `decision_option`, `decision_rollup` and `decision_total` the
  same; after the highest decision was removed, the next one still gets a
  new number; a ticket remove still removes its decisions; a row with a null
  ticket is taken; the triggers refuse an `option_count` of 2.5; the schema
  snapshot is updated.
- [ ] 3. **A decision's place in the read.** `Decision.place`, `LEFT JOIN`
  in `select` and the pages, the `Corrupt` case. Tests in `Decision.zig`: a
  null ticket reads as the board (the old "not here" test turns round); a
  ticket number whose ticket is missing is `Corrupt`.
- [ ] 4. **Ask and record on the board.** `decisions.Ask.place`, the one
  roll-up row and the board's total. Tests in `decisions.zig`: a board-level
  ask and a board-level record are listed at the top in their state, in no
  ticket's list, and count in the board's totals and in the top level's
  level read, not on any card; the counts check passes.
- [ ] 5. **Decide and reopen on the board.** `state_move` with one roll-up
  row. Tests: deciding and reopening a board-level decision moves 1 between
  the board's totals; a second roll-up row for it is `Corrupt`.
- [ ] 6. **The answer.** `answer.decision` writes `ticketId` and
  `ticketName` null on the board; JSON test.
- [ ] 7. **The routes.** `POST /api/decisions` and
  `POST /api/decisions/recorded`. Tests in `route.zig` and the HTTP tests:
  201 with the decision; refusals as the ticket routes give them;
  `GET /api/decisions/{id}` and the top level's page give it back.
- [ ] 8. **MCP.** `ticket_id` optional in `ask_decision` and
  `record_decision`; the four tools' descriptions; the snapshot. MCP tests:
  an ask with no `ticket_id` is on the board; `get_decision` gives
  `ticketId` null.
- [ ] 9. **Design.** Section 3 (the nullable `ticket`, the board-level
  roll-up, the migrator's foreign-keys-off rule, migration 8's note), section
  6 (the two routes, the decision shape), section 7 (the tools).

Web:

- [x] 10. **Types.** `Decision` and `StoredDecision` with `ticketId` and
  `ticketName` both null on the board. Tests in `decision-shapes.test.ts`:
  both null passes; one null and one set fails.
  - Done in 035abe7 (branch `tl299-web`). `Decision` is `StoredDecision` with a
    ticket's ID and name or both null; the fake and the level count share one
    scope rule, `isDecisionIn`. Reviews (mr-review, code-style, WEB_STYLE), round 1:
    the fake's saved-board check refused a null ticket (moved to item 12); the
    comment on the fake's `given` (fixed in 495a9dc); a stray separator in the
    pane's meta line (item 14). Round 2 (with item 11): nothing new.
- [x] 11. **The HTTP client.** `askDecision` and `recordDecision` with a
  ticket ID or null; null posts to `/api/decisions`. Tests in
  `http-api.test.ts`.
  - Done in 495a9dc, fixes c7e88c9. Round 1: a missing fault case (a record on
    a ticket answered on the board); two comments wrapped again. Round 2 (with
    item 12): nothing new.
- [x] 12. **The fake.** Board-level decisions roll up to the top level only.
  Tests in `fake-decisions.test.ts`.
  - Done in dde2714, fixes 3b1388d and f58db19. Round 1: the saved-board
    predicate was named `onBoard`, which means no ticket elsewhere (renamed
    `onKnownTicketOrBoard`); the decision limit tested on the board. Round 2
    (with item 13): nothing new.
- [x] 13. **Contract cases**, against the fake and the real binary: a
  board-level ask is listed at the top only, counts in the top level's open
  count, reads back with null ticket, is decided and reopened; a board-level
  record is listed as decided.
  - Done in ad76194, fixes f58db19, 51a7fe6, 9853e20. Against the fake only so
    far: the block `decisions on the board` is skipped for the server target
    until the server items land; the skip then goes and the cases run against
    the real binary. Round 1: a refusal case on the board (blank, bad_options,
    bad_answer); the reload in the case's name. Round 2: a ticket's decision
    beside the board's, so the top count must add both. Round 3: the reload
    check split into its own case so each name says one thing.
  - Rebased onto `tl299` (06beacd) on 02/12/2026; the skip went in 17e8ee7. All
    five board cases pass against the real binary; full `npm test` 1485 passed,
    none skipped. Browser check (own server on 4232, private copy of
    `browser.mjs` on 9423 and 9424), Chromium and Zen: a decision asked through
    `POST /api/decisions` and one through MCP `ask_decision` with no `ticket_id`
    read "on the board · asked by …" with no link in the top-level pane; a
    ticket's decision keeps its link; the header counts all three. Reviews of
    17e8ee7 (all three): nothing.
- [x] 14. **The panel.** `DecisionPane.svelte` shows "on the board" in place
  of the ticket link. Test with the fake: a board-level decision's meta
  line reads "on the board" and has no link.
  - Done in 2e7db9e, fixes 51a7fe6, 9853e20, 6e37b93. "on the board" as plain
    text; tests for an open and a decided board-level decision. Rounds 1 to 3:
    a test for the Decided tab; its comment made exact. Round 4 (6e37b93, all
    three reviews): nothing new.
- [x] 15. **Docs.** The web changelog and `web/BRIEF.md` if it says a
  decision is always on a ticket.
  - Done in 49f9208: a CHANGELOG sub-entry under Decisions and two sentences in
    `web/BRIEF.md`. Reviews: nothing.

Plugin:

- [x] 16. **Ask on the board.** `askOnBoard` takes a ticket or none: none
  posts to `/api/decisions`; a gone ticket asks once more on the board.
  `Asked` and `Outcome` name the place; the answer lines say "on the board".
  Tests in the mirror's and the hook's tests.
- [x] 17. **`inboxTicket` goes.** `plugin.json`, `register.ts`,
  `noTicketLine` and their tests: a session with no ticket asks on the
  board.
- [x] 18. **README, skill and contract check.** The README's options and
  set-up lose the Inbox; `SKILL.md` says `ask_decision` goes on your ticket,
  or on the board with no `ticket_id` when you have none;
  `checks/contract.mjs` asks on the board in place of a made Inbox, and
  after a ticket is removed.

Last:

- [ ] 19. **Try it on a copy of the live board.** Copy the live file with
  `sqlite3 ~/.local/share/kanban/board.db ".backup '<scratchpad>/live/board.db'"`
  (SQLite's online backup: it only reads the source, and 4180 keeps
  running). Record the decision, option and roll-up counts, the board's
  totals, and the highest decision number and its `sqlite_sequence` value.
  Start the branch's binary on the copy on port 4231, with the PID kept.
  Check: the log says migration 12 ran; `board.db.before-12` is there;
  `PRAGMA integrity_check` and `foreign_key_check` give nothing wrong; the
  counts and totals are the same; D-4 is on TL-295 as before; a board-level
  ask through `POST /api/decisions` gets the next number, shows in the
  top-level panel marked "on the board", and counts in the top level's open
  count; the plugin's contract check passes against it. The numbers and the
  migration's time go on TL-299. Kill that PID; delete the copy.
- [ ] 20. **Live steps** (the main agent's, after the gate and the
  operator's sign-off of the trial): deploy main to 4180 at once after the
  merge, as the plugin loads from main; check a board-level ask; remove
  TL-295 (D-4 goes with it); remove `pluginConfigs` from
  `~/opt/nix-config/dotfiles/claude/settings.json`; the operator runs `hms`;
  a question from a session with no ticket lands on the board. To go back:
  stop 4180, move `board.db` and its `-wal` and `-shm` files aside, put
  `board.db.before-12` in its place, deploy the earlier main (server and
  plugin together, as the plugin loads from main), and start it; changes
  made since the deploy are lost.
- [ ] 21. **The gate.** The Zig gate over items 1 to 9 and the web gate over
  items 10 to 18, until a round finds nothing new.

## Decided (the operator may change any of them)

- **A table rebuild with foreign keys off, as SQLite documents it.** The
  other way, editing the schema text in `sqlite_schema` with
  `writable_schema`, needs no copy but changes the file's schema by hand,
  and the store's checks could not see a mistake in it. The rebuild copies a
  few rows live and is checked by `foreign_key_check` before the commit.
- **The migrator's switch is per migration.** Turning foreign keys off for
  every migration would change what migrations 1 to 11 did on a new file.
- **No change to the roll-up tables.** The board row (ancestor 0) is already
  there for every decision; a board-level decision has only that row.
- **The place is a sum type, not a nullable ticket and a nullable name.**
  One field cannot hold a ticket number without its name, or a name without
  a number (`code-style`: sum types over parallel optionals).
- **`record_decision` takes the board too.** The plugin tells an agent with
  no ticket to record the operator's answers with `record_decision`; with a
  required ticket, it has nowhere to record them.
- **New routes `POST /api/decisions` and `POST /api/decisions/recorded`.**
  The decision routes already live under `/api/decisions`, and a `POST`
  there is free. The ticket routes stay as they are.
- **The panel shows "on the board" as plain text.** The top-level panel is
  the only place a board-level decision shows, so a link would lead to the
  page already open.
- **A gone ticket falls back to the board.** It replaces the Inbox fallback,
  so a question is never lost because a ticket was removed.
- **The plugin's option goes, with no replacement setting.** A decision on
  the board needs no ticket, so there is nothing left to set.
- **Plugin and server land together.** The plugin loads from the main
  checkout, so a plugin on main that posts to `/api/decisions` fails against
  an old 4180 until the deploy. The deploy follows the merge at once; a
  session that asks in between gets "is not on the board" and records the
  answer itself, as today on any board failure.

## Real decisions for the operator

1. **The decisions of a removed ticket.** Recommended: removing a ticket
   still removes its decisions, as today.
   - Why: it keeps this ticket to what the operator asked for. A ticket is
     removed only after its sub-tickets, on purpose, and its decisions were
     about it. The migration keeps `ON DELETE CASCADE` as it is.
   - Cost: a removed ticket's decisions, answered or not, are gone, as they
     are today.
   - The other way: a removed ticket's decisions move to the board, so the
     record stays. It needs an update in the ticket remove (the roll-up rows
     of the ticket and its ancestors go, the board's stay), a change to
     `ticket_remove_totals`, the page's words for the remove, and tests:
     about 3 more items, and behaviour the operator would see.

## Item reviews (server, items 1 to 9)

Built on branch `tl299` from 7ea7322. Each item was proved red first, then reviewed in separate subagents (`mr-review`, `STYLE.md`, `TIGER_STYLE.md`) until a round found nothing new. On 02/12/2026 the operator split the work: web items 10 to 15 (branch `tl299-web`) and plugin items 16 to 18 (branch `tl299-plugin`) went to other workers; this branch holds the server items, the trial and the server half of the gate.

Changed from the plan, so each commit builds: item 3 also gave `state_move` its board arm (one roll-up row) and the answer its null ticket fields; items 5 and 6 then added only their tests.

- **TL-299.1** (98cc0a6, the migrator with foreign keys off). Three rounds. Applied: no restore while a failed rollback leaves the transaction open; no fallible query inside an assert (STYLE.md 4.5); helpers named after their caller; the advice names `PRAGMA foreign_key_check` and the copy to move away; the refusal test checks the full words; a line wrapped to 100 columns. Kept: the field default `.on` (STYLE.md 3.6). Deferred: any migration failure leaves the `.before-N` copy, so the next start meets `CopyExists` (true before this ticket too).
- **TL-299.2** (644993d, migration 12). Two rounds. Applied: a wrapped line, comptime asserts in `embedded_foreign_keys_off`, a test helper that returns void, a check that the rebuilt index serves a ticket's removal. The mr-review ran the SQL in a scratch file: sequence kept, references kept, CHECKs as migration 6.
- **TL-299.3** (ae4e9d9, `Decision.place`). Two rounds. Applied: an assert where a null ticket cannot have a name, a doc comment, the number's assert in the ticket arm, the capture `ticket_place`.
- **TL-299.4** (acf7877, ask and record on the board). Two rounds. Applied: doc comments, the assert inside `Place.ticket_number`, `ticket_value` for the bind value, more test checks. Kept: the call sites' asserts that repeat the one in `ticket_number`, as Tiger Style's pair.
- **TL-299.5** (8573d5c, decide and reopen on the board). Two rounds. Applied: comments, the decision read back after the refused decide, TL-1's total checked, a noun for the variable.
- **TL-299.6** (febbeca, the null-ticket JSON). One round, no findings.
- **TL-299.7** (34dfd85, the two routes). Three rounds. Applied: `Place.of(?u32)` on the store's `Place` (STYLE.md 2.3), shared by HTTP and MCP; asserts on both bounds; one way to turn an ID into a place; the test checks TL-1 lists neither board decision in either state. Kept: `NewDecision` repeats `DecisionAt`'s field, as `Change` does.
- **TL-299.8** (2b4426b, MCP). Two rounds. Applied: an MCP test that a decision asked with no `ticket_id` reads back with a null ticket and is listed at the top only.
- **TL-299.9** (06beacd, design). Two rounds. Applied: the CHECKs "made again in 0012", migration 8's triggers made again, wording, the web method column.

## Trial on a copy of the live board (item 19, 02/12/2026)

A `.backup` copy taken at 18:35; the live file was only read. Before: version 11, 288 tickets, 464 comments, decisions D-1 to D-3 (TL-295 and D-4 were already gone), 7 options, 10 roll-up rows, 10 total rows, sequence 4. The branch binary on port 4231 migrated it to version 12 (ready in 0.77 s, `board.db.before-12` made). After: integrity and foreign keys sound, every decision row the same, sequence 4. A board ask gave D-5 with null ticket fields, a board record D-6; both listed at the top only, the top level's totals open 1 and decided 4; D-5 decided and reopened; MCP `ask_decision` with no `ticket_id` gave D-7 on the board. A second fresh copy migrated in 0.08 s. Server stopped, copies deleted. The page and the plugin's contract check are for the web and plugin branches.

## Gate (server half)

**Round 1** (over 7ea7322..06beacd; mr-review with its full checklist, STYLE.md, TIGER_STYLE.md, each in its own subagent). `zig build test`: 632 of 637 passed, 5 skipped. Applied in one chunk:
- STYLE.md 4.1: the migrator restores the foreign-keys setting through one `errdefer` (`migrate_apply_foreign_keys_restore`), not a catch block and a second copy. STYLE.md 5.4: the route's `decision_place` is one guard.
- TIGER_STYLE.md: `migrate_apply_foreign_keys_read` named after its caller; read and write take the `ForeignKeys` enum, not a bool (`.off` at the call site); `Decision.Place.ticket_number` asserts as its twin does; the request's place is `decisions.AskPlace`, so the two `Place` types no longer share a name.
- mr-review: `server/BRIEF.md` describes decisions on the board and `ForeignKeyBroken`; how to go back after migration 12 is in the design and in item 20; `state_move`'s, `get_decision`'s and `decision_get`'s comments say "or the board's alone" and "or none on the board"; the design's `list_decisions` and `get_decision` rows say the ticket fields are null on the board; the migration 12 test adds D-4 on TL-3 at depth 3, with its four roll-up rows, and a sequence ahead of the rows (next number 10); the HTTP test checks the top's open page and `bad_answer` on `/api/decisions/recorded`.
- Deferred (before this ticket): the `remove_ticket` tool's description does not say a ticket's decisions go with it.

**Round 2** (over b9bc65e, the three reviews again). STYLE.md: no findings. Applied: both `ticket_number` methods assert the upper bound too, as `AskPlace.of` does (TIGER_STYLE.md); the restore's doc comment covers a failed write after a migration that succeeded, when the `errdefer` tries once more (TIGER_STYLE.md and mr-review); the module comment of `decisions.zig` rewrapped.

**Round 3** (over 7f30cd1, the three reviews again): no new findings; `zig build test` exits 0. The server half of the gate has passed (02/12/2026). TL-299 waits for the web and plugin branches' gates, the main agent's merge and deploy (item 20), and the operator's sign-off.

## Plugin record (items 16 to 18)

Built on branch `tl299-plugin` (worktree
`~/wrk/devex/kanban-worktrees/tl299-plugin`), from 7ea7322. Each item had
`mr-review`, `code-style` and a `WEB_STYLE.md` TypeScript pass in
separate subagents, until a round found nothing new. After each commit:
tsc, `claude plugin test` and `claude plugin validate` pass (97 tests
at the end; validate warns only about the marketplace install line).

- **16. Ask on the board** (5fcdb9a, then ac9fcdd and 179ebda).
  `askOnBoard(fetch, boardUrl, ticket, ask)` takes a `TicketOrBoard`
  (`string | null`, null as the board's `ticketId`): null posts to
  `/api/decisions`, and a `not_found` ticket asks once more on the board.
  The lines say "D-41 on the board answered". New `hooks/mirror.test.ts`.
  Round 1: no must-fix or should-fix. Applied: the type named
  `TicketOrBoard` to match the `ticket` field; a test that the board's own
  `not_found` is not asked again; a gone ticket's failed fallback says
  "TL-x is gone; …"; the test fake names an unknown path. Round 2:
  applied: each failure reason names the board as its subject ("the board
  was not reached: …", "the board answered 500"), so the joined debug line
  reads as a sentence; a test for a fallback that is not reached. Round 3:
  applied: that test throws on purpose, not through the fake's missing
  route. Round 4: nothing new.
- **17. `inboxTicket` goes** (f88d17a, 941eb52). The option, its read in
  `register.ts`, `noTicketLine` and its tests go; a session with no ticket
  asks on the board through the general path. Round 1: one nit, applied
  (`isDecision` no longer exported). Round 2: nothing new.
- **18. README, skill and contract check** (29d3238, 61b5cc5, f748ad8,
  b5bae94, 2e9a94a, b5b2753, 02c528c, 2f4bf7e). README: no Inbox option or set-up step; a set-up step
  that a question from a new session lands on the board. `SKILL.md`:
  `record_decision` and `ask_decision` leave `ticket_id` out only for a
  question that belongs to no ticket (section 1 still says every piece of
  work has a ticket); the plugin line says a question goes on the board
  when this session has not moved a ticket to In progress, or its ticket
  is gone. `checks/contract.mjs`: every fixture and the limits question
  asked on a ticket and on the board, each decision's `ticketId` and
  question read back before the answer, and an ask on a really removed
  ticket (`DELETE /api/tickets/{id}`) read back on the board. Review
  fixes applied over four rounds: the skill tied to section 1 and to what
  the mod tracks; read-backs for unanswered asks and the removed ticket;
  the limits question on the board too; a read that fails stops with the
  decision's ID; failures recorded before a stop are printed. Rounds 4
  to 7 each found the skill's plugin line out of step with the mod's
  session-ticket rules in one more edge case; round 8 found nothing new. Decided: the skill no longer
  restates those rules; it says a question goes on your ticket or a
  ticket above it, or on the board when the plugin follows no ticket or
  that ticket is gone, and that the result line names where it went. The
  README keeps the exact rules.
  **Deferred** (found in round 6, older than TL-299): `ticketAfterMove`
  (`hooks/session-ticket.ts`) ignores only a move of the direct parent.
  An agent that moves a sub-ticket, its parent and then its grandparent
  to In progress (as the skill's section 2 says) has its questions go on
  the grandparent. Fixed under TL-301 on this branch: the session ticket
  keeps its whole trail, read from `GET /api/tickets/{id}` when it takes
  over, so a move of any ticket above it, in any order, keeps it.
  **Contract check on the real binary** (02/12/2026): `tl299-plugin`
  rebased onto `tl299` (06beacd); the server built with `zig build` (cache
  in the scratchpad); `node checks/contract.mjs <binary> 4233` passed in
  1.3 s on a new board at schema 12, and the scratch server stopped
  cleanly.

## TL-301 record (plugin, on this branch)

TL-301 "Plugin: ancestor move steals Qs", found in item 18's round 6.
Commits a918092 (the fix) and review fixes 0456331, 20309c9, f3ea1aa,
2e64202 and the round 4 fix, on `tl299-plugin` after the rebase.

- **The fix.** The session ticket is `{ id, trail }`, the trail nearest
  first, read from `GET /api/tickets/{id}` when a ticket takes over
  (`takesOver`). A move of the session ticket or any ticket above it, in
  any order, keeps it; a hand-over goes to the next ticket up with the
  rest of the trail. When the board does not give the trail (down,
  refused, no trail, or no answer in 2 s) the parent alone is kept and the
  debug log says why. The state key is `sessionTicketWithTrail`, so a
  session open across the change starts from its next move. `boardFetch`
  takes a GET. Tests: a three-level fixture in all six orders, hand-overs,
  the board down, hung and slow, races. The contract check reads a trail
  from the real server.
- **Reviews** (mr-review, code-style, WEB_STYLE TS), 5 rounds, no
  must-fix. Round 1: comments brought up to date; one fallback, chosen and
  logged by the move hook alone; the board read only when the ticket takes
  over; tests for a refused read, a board just inside 2 s, all six orders,
  no read out of In progress. Round 2: each write try decides take-over on
  the state it read, so a concurrent move cannot leave the parent alone
  unlogged (a race test). Rounds 3 and 4: a test that the trail is read
  once; README wording; names (`boardReads`). Round 5: one comment word,
  applied; nothing else.
- **Decided.** A repeat move of the session ticket keeps its stored trail
  (no board read). No test with three concurrent moves through the hook.
- Checks: tsc, 116 tests, validate; contract check on the real `tl299`
  binary passed again after the last fix.
