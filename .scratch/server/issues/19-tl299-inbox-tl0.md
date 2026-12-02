# TL-299: the Inbox is TL-0

Type: task
Labels: wayfinder:task
Mode: HITL
Status: plan approved by the operator on 02/12/2026 (all 19 items; real decisions 1 to 4 as recommended: a real TL-0; every board by migration 14; TL-0 cannot be removed; TL-295 with D-4 removed after the deploy). Built on branch `tl299` (worktree `~/wrk/devex/kanban-worktrees/tl299`). Item 18 (the deploy, the TL-295 remove and the `inboxTicket` change) is the main agent's, after the gate.
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-299 (under TL-2), In progress.
Blocked by: none.

## Goal

The Inbox ticket is TL-0 (asked for by the operator, 02/12/2026). Today it is
TL-295 on the live board (4180), set as the kanban plugin's `inboxTicket`
(TL-240). Questions from sessions that work on no ticket then land on TL-0,
and the plugin setting reads `TL-0`.

## Done when

- `zig build test` passes, with tests that a board at version 11 migrates to
  the new schema with its counts, decision totals and search results the
  same, and with a ticket TL-0 that takes comments, decisions, sub-tickets,
  searches, column pages and moves like any other ticket.
- `npm run check` and `npm test` pass, with the contract suite run against
  the fake and the real binary: a new board has TL-0 "Inbox" at the top of
  the top level's Backlog (and, per real decision 3, TL-0 cannot be removed).
- The migration ran on a copy of the live board first (item 17), with the
  numbers on TL-299, before it runs on 4180.
- On 4180 after the deploy: `get_ticket TL-0` gives "Inbox" at the top level;
  a question from a session with no ticket lands on TL-0; TL-295 is handled
  as real decision 4 says.
- The gate is passed (the Zig gate for the server items, the web gate for the
  web items) until a round finds nothing new. TL-299 is resolved only after
  the operator signs it off.

## Findings (02/12/2026, main b7ee958)

### Number 0 cannot exist today

- **The ID parse refuses it.** `board/Id.zig` reads 1 to 99,999,999 with no
  leading zero, and `TL-0` is in its "malformed" test list: the API and MCP
  refuse `TL-0` as `invalid_id`. `format` asserts `number >= 1`. One generic
  `Id(prefix)` serves `TL-`, `C-` and `D-`.
- **The page refuses it.** `web/src/lib/types.ts` checks every ticket ID in
  an answer with `/^TL-[1-9][0-9]{0,7}$/`, so a level, ticket or search
  result that holds TL-0 fails its shape check.
- **The schema allows it.** `ticket.number` is `INTEGER PRIMARY KEY
  AUTOINCREMENT` with no CHECK. An explicit insert of number 0 is accepted
  and does not move `sqlite_sequence`, so the next create still gets the
  next number. But no API call picks a number, so only a migration (or code
  run once) can make TL-0. Once removed, 0 never comes back.
- **The column cursor refuses it.** `api/column_cursor.zig` writes the last
  card's number and refuses 0 as `Malformed`. A page that ends on TL-0's card
  would give a cursor the next read refuses.
- **About 79 assertions** in 20 files say a number is `>= 1` (tickets,
  comments and decisions mixed): store, api, mcp and bench. Each one on a
  ticket number changes; the ones on comment and decision numbers stay.

### 0 already means something in the store

This is the main cost. The store uses 0 as a stand-in in three places
(`Statements.zig`), and a ticket numbered 0 collides with each:

| Stand-in | Where | What breaks with a real TL-0 |
|---|---|---|
| `parent_top = 0` | `stage_count.parent`; the `ticket_place` index on `coalesce(parent, 0)`; every `place` query | TL-0's sub-tickets and the top-level tickets share one place: TL-0's level shows the top level, and its column counts are the top level's |
| `ticket_board = 0` | `decision_rollup.ancestor`, `decision_total.ticket` | A decision on TL-0 writes the roll-up row (0, open, d) twice: a primary-key failure on the first ask. TL-0's totals are the board's |
| `ticket_none = 0` | the "left out" ticket in two re-key queries (`tickets.zig`) | A re-key that leaves out TL-0 leaves out nothing |

`stage_count` and `decision_rollup`'s keys are `NOT NULL`, so the stand-in
cannot become NULL; it must become a number no ticket has: -1.

### The search index collides too

`ticket_search` (migration 9) gives a ticket's row the rowid of its number,
and a comment's row its ticket's number × 2^27 plus its own number. A
comment on ticket 0 gets the rowid of its own number, which is some other
ticket's rowid: the trigger's insert fails, so the comment is refused.
`search.zig` also refuses a ticket rowid below 1 and a comment's ticket
below 1 as `Corrupt`.

### Other places

- **Design, section 3, "First data":** "A new file starts as an empty
  board." An Inbox on every board changes it.
- **The fake** (`fake-api.ts`) numbers tickets from `generatedNumberNext`
  and starts from `seed.ts`; neither has a TL-0.
- **MCP** tool descriptions say "such as TL-4"; nothing in them excludes 0.
- **The plugin** (`claude-plugin/hooks/register.ts`) takes `inboxTicket` as
  text and checks no form, so `TL-0` works as it is. The README's set-up
  says to make a ticket named "Inbox" and set its ID; `checks/contract.mjs`
  makes its own Inbox with `create_ticket`.
- **The bench seed** (`bench/seed.zig`) writes rows itself with
  `Statements.parent_top`, and counts the board's tickets.
- **Live data:** TL-295 "Inbox" is at the top level in Backlog, with no
  comments and one decision, D-4. D-4 asked "What should the agent work on
  next in ticket-lifetime?" and the operator chose "Nothing, test only"
  (02/12/2026, 15:03). It holds nothing the board needs.
- **The live file** is `~/.local/share/kanban/board.db` (from the 4180
  server's arguments), in WAL mode. The migrator already copies a file to
  `board.db.before-<n>` before it migrates it.

## The design

Three migrations, each in its own transaction, then the code that reads the
new values. Number 0 becomes a ticket number like any other; nothing else
means 0.

- **Migration 12, stand-ins to -1** (`0012_board_stand_in.sql`): `UPDATE
  stage_count SET parent = -1 WHERE parent = 0`; the same for
  `decision_rollup.ancestor` and `decision_total.ticket`; `DROP INDEX
  ticket_place` and make it again on `coalesce(parent, -1)`.
  `Statements.parent_top`, `ticket_board` and `ticket_none` become -1, and
  the `place` text reads `coalesce(parent, -1)`.
- **Migration 13, ticket rowids below the comments'**
  (`0013_ticket_search_rowid.sql`): a ticket's row moves to the rowid
  `number - 2^27` (so TL-0 is -2^27 and every ticket is below 0); comment
  rowids stay. Every comment rowid is then at least 1, above every ticket's,
  and the order "newest ticket first, then within a ticket its newest
  comment first" stays. It deletes and re-inserts the ticket rows (one per
  ticket, 999,680 on the bench file, a few hundred live) and makes the three
  ticket triggers of migration 10 again with the new rowid. `search.zig`
  reads a ticket from its rowid by the new rule.
- **Migration 14, the Inbox** (`0014_inbox.sql`): inserts ticket 0, named
  "Inbox", at the top level in Backlog, first in its column: its key is "0"
  before the column's first key (a key that sorts first and does not end in
  "0"), or "V" in an empty column. Its description: "Questions from agents
  that work on no ticket land here." It adds 1 to `stage_count` (-1,
  Backlog) and to `totals.tickets`; the search trigger adds its row. Every
  board gets it, new and old (real decision 2).
- **IDs from TL-0:** `Id` takes the smallest number as a parameter: 0 for
  `TL-`, 1 for `C-` and `D-`. `TL-0` parses; `TL-00` and `C-0` stay
  malformed. The page's pattern becomes `/^TL-(0|[1-9][0-9]{0,7})$/`. The
  column cursor allows 0.
- **TL-0 cannot be removed** (real decision 3): the store refuses it with a
  new refusal, `inbox` (409, as `has_sub_tickets`), through the API, MCP,
  the fake and the page's words. It stays at the top level for free: a
  ticket never changes parent. Its name, description, column, dates, colour
  and sub-tickets are ordinary.
- **The live board:** the deploy runs migrations 12 to 14 on 4180 (the
  migrator copies the file to `board.db.before-12` first). TL-295 and D-4
  are then handled as real decision 4 says. The plugin's `inboxTicket`
  becomes `TL-0` in `~/opt/nix-config`, applied by the operator with `hms`.

## Seams

- Server: the migrator and its tests on a file at each earlier version; the
  store's ticket, comment, decision, level and search code, seen through
  the store's tests; the counts check; the MCP tool table snapshot.
- HTTP and MCP: the contract suite (fake and real binary).
- Web: `types.test.ts`, `fake-api.test.ts`, the remove flow's tests.
- The main checkout has someone's uncommitted `.scratch/web/checks/browser.mjs`.
  Work goes on in a worktree of main (`~/wrk/devex/kanban-worktrees/tl299`,
  branch `tl299`); nothing here touches that file.

## Plan

Each item gets its reviews (Zig items: `mr-review`, `STYLE.md` and
`TIGER_STYLE.md`; web items: `mr-review` and `WEB_STYLE.md`; each in its own
subagent), its findings applied and its own commit (`TL-299.1: …`). Tests
come first (the `tdd` skill). Items 8 and 13 depend on real decision 3;
items 5 and 6 on real decision 2; item 18 on real decision 4.

Server:

- [ ] 1. **Stand-ins to -1.** Migration 12 and the three `Statements`
  constants and `place` text, together (one without the other fails every
  read). Tests: a version-11 file with top-level tickets in each column, a
  sub-ticket and decisions migrates with the same column counts, level reads
  and board decision totals; the schema snapshot is updated.
- [ ] 2. **Search rowids.** Migration 13 and `search.zig`'s rowid rule.
  Tests: on a migrated version-12 file, a search finds a ticket by name and
  by ID and a comment, in the same order as before; a ticket row and a
  comment row of the same numbers live side by side.
- [ ] 3. **IDs from TL-0.** `Id`'s smallest number; tests in `Id.zig`
  (`TL-0` reads back as 0 and is written as `TL-0`; `TL-00`, `C-0` and `D-0`
  are malformed).
- [ ] 4. **The column cursor allows 0.** Test: a cursor on card 0 is written
  and read back; `01` is still malformed.
- [ ] 5. **Migration 14, the Inbox.** Tests: a new board has TL-0 "Inbox"
  first in the top level's Backlog, and its first created ticket is TL-1; a
  version-13 file with tickets up to TL-7 gets TL-0 first in its Backlog
  (before a key such as "0001"), its next ticket is TL-8, and the counts
  check passes.
- [ ] 6. **Tests that assume an empty board.** The store, API and MCP tests
  that read the top level of a new board or count its tickets take TL-0 in.
  One commit; no code change.
- [ ] 7. **TL-0 works as a ticket.** The ticket-number assertions go from
  `>= 1` to `>= 0` (tickets only), with one store test on TL-0: a comment,
  a decision asked and decided (TL-0's totals apart from the board's), a
  sub-ticket (TL-0's level holds only it; the top level is unchanged), a
  search hit on its name and on its comment, a move to another column and a
  column page that ends on its card.
- [ ] 8. **TL-0 cannot be removed.** The store's `InboxFixed` error, the
  refusal `inbox` (409) in `refusal.zig`, and its words. Tests: the store,
  the API and MCP refuse a remove of TL-0 and change nothing.
- [ ] 9. **MCP descriptions.** `remove_ticket` says TL-0 cannot be removed;
  the tool table snapshot is updated.
- [ ] 10. **Bench seed.** `seed.zig` counts TL-0 among the board's tickets;
  the seeded file's counts check passes.
- [ ] 11. **Design.** Section 3 (the stand-in -1, the search rowids, "First
  data": every board starts with TL-0), section 6 (IDs from TL-0, the refusal
  `inbox`), section 7 (the MCP words).

Web:

- [ ] 12. **The page reads TL-0.** The ticket ID pattern in `types.ts`;
  tests in `types.test.ts` (`TL-0` passes, `TL-00` fails).
- [ ] 13. **The fake.** It starts every board with TL-0 "Inbox" first in the
  top level's Backlog and refuses its remove as `inbox`; the page shows the
  refusal's words. Tests in `fake-api.test.ts` and the remove flow's test.
- [ ] 14. **Contract cases.** A new board has TL-0 "Inbox" at the top of
  Backlog; a remove of TL-0 is refused; run against the fake and the real
  binary. Cases that assume an empty top level take TL-0 in.
- [ ] 15. **Docs.** The web changelog and `web/BRIEF.md` if it says a board
  starts empty.

Plugin:

- [ ] 16. **README and check.** The set-up says the board's Inbox is TL-0 and
  to set `inboxTicket` to `TL-0`; the example reads `TL-0`;
  `checks/contract.mjs` asks on TL-0 in place of making its own Inbox.

Last:

- [ ] 17. **Try it on a copy of the live board.** Copy the live file with
  `sqlite3 ~/.local/share/kanban/board.db ".backup '<scratchpad>/live/board.db'"`
  (SQLite's online backup: it only reads the source, and 4180 keeps
  running). Record its ticket, comment and decision counts, the top level's
  column counts and the board's decision totals. Start the branch's binary
  on the copy on a free port (not 4180), with the PID kept. Check: the log
  says migrations 12 to 14 ran, `board.db.before-12` is there,
  `user_version` is 14, `PRAGMA integrity_check` and `foreign_key_check`
  give nothing wrong, TL-0 "Inbox" is first in the top level's Backlog,
  TL-295 and D-4 are as before, the counts are the same plus TL-0, a search
  finds a known ticket and comment, a comment and a decision on TL-0 work,
  and the page shows TL-0. The numbers and the migration's time go on TL-299.
  Kill that PID; delete the copy.
- [ ] 18. **Deploy and the live steps.** Deploy main to 4180 from a clean
  worktree of the commit (standing approval, only after item 17 passes); check
  `get_ticket TL-0`. Then TL-295 as real decision 4 says, and the operator
  sets `inboxTicket` to `TL-0` in `~/opt/nix-config` and runs `hms`; a
  question from a session with no ticket lands on TL-0.
- [ ] 19. **The gate.** The Zig gate over items 1 to 11 and the web gate over
  items 12 to 16, until a round finds nothing new.

## Decided (the operator may change any of them)

- **The stand-in becomes -1, not NULL.** `stage_count` and
  `decision_rollup` have `NOT NULL` keys, and SQLite's unique index treats
  NULLs as different, which `ticket_place` relies on `coalesce` to avoid.
  -1 is outside every ticket number.
- **Ticket rowids move, not comment rowids.** Either change makes room for
  TL-0's comments. Moving the ticket rows rewrites one row per ticket
  (999,680 on the bench file); moving the comments' would rewrite one per
  comment (9,996,800). The search order stays the same both ways.
- **Three migrations, not one.** Each is one change that its own test can
  check on a file at the version before it, as the migrator's tests do for
  each migration.
- **The Inbox's key is "0" before the first key.** "0" followed by any key
  sorts before that key and does not end in "0", so it is a valid key at the
  top of the column, and the store's next prepend counts down from it as
  from any key. A first key 64 bytes long would make it too long; keys at a
  column's ends are 4 characters, so this cannot happen without millions of
  prepends, and the migration test checks a 4-character first key.
- **TL-0 stays an ordinary ticket in all but removal.** A fixed name or a
  fixed column would each need a refusal and page words, and the plugin
  needs only the ID.
- **The plugin's default stays empty.** The ticket asks for the setting to
  become `TL-0` in nix; a default of `TL-0` would mirror questions for every
  user of the plugin, which nobody asked for.
- **No new browser check.** TL-0 is a card like any other on the page; the
  contract suite runs on the real binary, and item 17 opens the page on the
  copy.

## Real decisions for the operator

1. **A real TL-0, at this cost.** Recommended: yes, as planned.
   - Why: the ask is that the Inbox *is* TL-0, so every answer, card, trail
     and search result must say `TL-0`. Only a real number 0 gives that.
   - Cost: 19 items, larger than the ask looks: three stand-ins move from 0
     to -1, the search index's ticket rows are rewritten, about 79
     assertions are checked, and a new board is no longer empty.
   - The other ways: (a) keep TL-295 as the Inbox: no work, and the ID stays
     TL-295; (b) let the API accept `TL-0` as another name for the Inbox's
     real number: smaller, but every answer still says TL-295, so the board
     would show two IDs for one ticket. Not worth it.

2. **Which boards get TL-0.** Recommended: every board, by migration 14.
   - Why: the server cannot make number 0 any other way (no API picks a
     number), so "only the live board" needs a one-off command or a
     migration that looks for a ticket named "Inbox" in a general-purpose
     repo. Either runs once and stays in the code. One migration on every
     board has one path, tested like every migration, and the plugin can
     rely on TL-0 on any board.
   - Cost: a new board starts with one ticket, not empty (design section 3
     changes), and item 6 updates the tests that assume an empty board. A
     user without the plugin sees an Inbox they can rename but (with 3)
     not remove.
   - The other way: a server option, such as `--make-inbox`, that inserts
     TL-0 once on the file it opens. New boards stay empty; about 2 more
     items, and an option used once.

3. **Can TL-0 be removed.** Recommended: no, refused as `inbox`.
   - Why: once removed, number 0 never comes back (`AUTOINCREMENT` and no
     API that picks a number), so the plugin's `inboxTicket` would point at
     nothing for good and questions from sessions with no ticket would not
     reach the board. Staying at the top level needs nothing: a ticket never
     changes parent.
   - Cost: one new refusal through the store, API, MCP, fake and page
     (items 8 and 13, and a line in 9 and 14).
   - The other way: an ordinary ticket. Two fewer items; a removed TL-0 is
     gone for good.

4. **TL-295 and its decision D-4.** Recommended: remove TL-295 after the
   deploy, which removes D-4 with it.
   - Why: D-4 was a test of the question box ("Nothing, test only", chosen
     02/12/2026) and TL-295 has no comments, so nothing is lost. Moving
     them to TL-0 needs a renumber written for the live board only, in a
     repo with no live-board content: the ticket, its search row and the
     decision's roll-up rows across five tables.
   - Cost: D-4 is gone. The remove is a write to the live board: the agent
     does it only on the operator's go after the deploy, or the operator
     removes it on the page.
   - The other ways: (a) keep TL-295 as it is, renamed "Old inbox", with
     D-4 on it: no loss and no work, one more card at the top level;
     (b) move D-4 to TL-0 by a one-off SQL step on the live file: about 2
     more items, and the step must run through the server, as the search
     triggers need its SQL function.
