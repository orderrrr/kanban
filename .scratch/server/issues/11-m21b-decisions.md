# M21b: decision pane

Type: task
Labels: wayfinder:task
Mode: HITL
Status: resolved (signed off by the operator, 25/11/2026)
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-112 (under TL-2)
Blocked by: none. It runs after M21a and before M21's full-size run (09), as
the operator ordered on 25/11/2026.

## Goal

Agents ask the operator questions on the board, and the operator answers them
there. The page follows the approved mockup: the artboard "Decisions pane,
desktop" of [the mockup](https://claude.ai/artifact/GqEw5T3kMDta7cMytzVj7q)
(`Decisions.dc.html`, approved on 25/11/2026). This is for tests on this board
only. It replaces nothing in the operator's other Claude setup.

A **decision** (`D-n`) belongs to one ticket. It holds:
- the question;
- 2 to 6 options, each a label and a one-line cost, with exactly one marked
  recommended;
- who asked (an agent's name) and when;
- its state: open, or decided. A decided one has the answer (one of the
  options, or a free text "Other" answer), who decided (the operator, or an
  agent by name), when, and a note (may be empty).

What the operator sees:
- **Header:** a "Decisions" button with an orange count of the open decisions
  on the open level's ticket and every ticket below it (the whole board at the
  top). With no open decision the button is plain.
- **The pane:** over the board on the right (440px, with a shadow, as the
  comments sidebar is), with the tabs Open and Decided and their counts.
  - Open: each decision with "on <ticket name> <ID> · asked by <agent> ·
    <time>", the question, the options (the recommended one green, labelled
    "Recommended", with its cost), and an "Other: write an answer" box. A
    click on an option decides it.
  - Decided: the question, the answer with a tick, "Decided by <who> ·
    <time>", the note when there is one, and Reopen on every decided
    decision (decision 1).
  - Open with none: "Nothing is waiting on you."
- **Cards:** a card with an open decision on its ticket or any ticket below
  it shows "Waiting on a decision". A click on it opens the pane scoped to
  that ticket, with the ticket's name in the pane's title (decision 3).
- Open decisions do not block a move to Done (decision 2).

What agents get (MCP): `ask_decision`, `list_decisions`, `get_decision` and
`record_decision` (an agent's own decision, recorded already decided). Each
decision change sends `changed`, so open pages update with no reload.

Done when:
- `zig build test` passes, with tests for migration 6, each decision change
  and its refusals in order, the limits at the edge and one past it, the
  roll-up at depth 1 and 32, paging, the counts check and the query-plan test.
- `npm run check` and `npm test` pass, with the contract suite run against the
  fake and the real binary, depth 3 included.
- A browser check against the real binary and a real build passes in Zen and
  Chromium (`.scratch/web/checks/decisions.mjs`, item 39).
- The gate is passed: server items get `mr-review`, `STYLE.md` and
  `TIGER_STYLE.md`; web items get `mr-review` and `WEB_STYLE.md`, each in a
  separate subagent. M21b is resolved only after the operator signs it off.

## The shapes

JSON, as the route and the MCP tool give it:

```
Decision: {
  id: "D-3", ticketId: "TL-80", ticketName: "M21.7: file cache and disk check",
  question: "Where should the full-size test board go?",
  options: [{ label, cost, recommended: true }, { label, cost, recommended: false }, …],
  askedBy: "work-server", askedAt: "2026-11-25T09:12:00.000Z",
  state: { open: true }
       | { open: false, answer: { option: 0 } | { other: "text" },
           decidedBy: { operator: true } | { agent: "work-kanban" },
           decidedAt: "…", note: "" }
}
DecisionPage: { decisions: Decision[], next: "D-n" | null,
                counts: { open: number, decided: number } }   (the scope's totals, for the tabs)
Level, added: decisions: { open: number, decided: number }   (never null; the whole board at the top)
TicketCard, added: openDecisions: number                      (open decisions on it and below it)
```

Limits (`types.ts` and `board.limits`): question 500 characters; option label
100; cost 200; "Other" answer and note 2,000; an agent's name 32 (the ticket
name rules); 2 to 6 options; 1,000,000 decisions on the board; number
99,999,999. A page is 20 decisions (changed from 50 in M21b.16: a decision with its
fixed buffers is about 25 KB, and a page lives in a request thread's fixed
memory, about 799 KiB beside its buffers; 50 would be about 1.3 MB).

Routes:

| Method and path | `Api` method | Body or query | Answer |
|---|---|---|---|
| `POST /api/tickets/{id}/decisions` | `askDecision` | `{ question, options, askedBy }` | `201`, `Decision` |
| `POST /api/tickets/{id}/decisions/recorded` | `recordDecision` | `{ question, options, agent, answer, note }` | `201`, `Decision` |
| `GET /api/levels/{top or id}/decisions/{open or decided}?after=D-n` | `listDecisions` | | `DecisionPage` |
| `GET /api/decisions/{id}` | none (MCP's `get_decision`) | | `Decision` |
| `PUT /api/decisions/{id}/answer` | `decide` | `{ answer }` | `Decision`, decided by the operator |
| `DELETE /api/decisions/{id}/answer` | `reopen` | | `Decision`, open again |

Order: Open lists oldest first (the longest wait at the top, as the mockup
shows); Decided lists newest first, by number.

New refusal codes, placed by the existing rule of the error order (the
request's rules, then the state of what is changed, then the limits; decided
in M21b.3, as "at the end" would put a limit before a rule): `bad_options`
and `bad_answer` after `bad_position`, `already_decided` after
`has_sub_tickets`, `decision_limit` last.
- `bad_options`: fewer than 2 or more than 6 options, not exactly one
  recommended, or two labels the same. (422)
- `bad_answer`: an option number with no option. (422)
- `already_decided`: a `PUT` of an answer on a decision decided with another
  answer. The same answer again changes nothing and answers `200`, as every
  `PUT` does. (409)
- `decision_limit`: the board's 1,000,000 decisions, or number 99,999,999.
  (422)
- Blank and too-long texts use `blank` and `too_long`, as names and comments
  do.

## Test seams (approved 25/11/2026)

- **`board`**, pure functions with no SQLite: `decision_id`, the text rules,
  `check_options`, `check_answer`, the refusal order.
- **`store.decisions`** on a `Store` opened on a temporary file: `ask`,
  `record`, `decide`, `reopen`, and `store.tickets.remove` for a ticket with
  decisions. Tests see results only through the reads (`list_decisions`,
  `get_decision`, the level read), as in M15; SQL only sets limits up and
  writes damaged rows. Each change test ends with the counts check.
- **`store.Statements`**, through the query-plan test.
- **HTTP and MCP:** the routes and tools through the existing route tests and
  the MCP contract tests (one success and one refusal per tool, compared with
  the route).
- **Web pure logic:** the answer checks in `types.ts`, the pane's state
  (`lib/board/decisions.ts`).
- **Web components** (jsdom, the fake `Api`): the header button, the pane, the
  card line, by role and text. They miss layout.
- **The contract suite**, run against the fake and the real binary.
- **The browsers:** the browser check on the real binary, in Chromium (CDP
  9333) and headless Zen (BiDi 9334). This is the only seam for the look and
  for live reload across two pages.

## Plan

Every item gets its reviews (server: `mr-review`, `STYLE.md`, `TIGER_STYLE.md`;
web: `mr-review`, `WEB_STYLE.md`), each in a separate subagent, its findings
applied and its own commit (`M21b.1: decision limits`, and so on).

Server (work-server):

- [x] 1. **Decision limits.** `board.limits`: the text limits, the option
  limits (2 to 6), `decision_count_max` (1,000,000) and
  `decision_page_decision_count` (50), with comptime checks against the
  others.
- [x] 2. **`board.decision_id`.** `Id("D-")`, as `ticket_id` and
  `comment_id` are. Tests: the ID cases of `types.test.ts` with `D-`.
- [x] 3. **The refusal codes.** `BadOptions`, `BadAnswer`, `AlreadyDecided`
  and `DecisionLimit` join `board.refusal.order` by its order rule (see "The
  shapes"). Test: the codes
  match `types.ts`'s `ApiErrorCode`.
- [x] 4. **The decision texts.** `board.text` cleans the question, a label, a
  cost, an "Other" answer, a note (may be empty) and an agent's name, each
  with the shared trim and its limit. Tests: each at its limit and one past
  it, blank, line breaks kept where the limit allows them.
- [x] 5. **`board.decision.check_options`.** 2 to 6 options, exactly one
  recommended, no two labels the same (after the trim). Tests: 1, 2, 6 and 7
  options; none and two recommended; a repeated label.
- [x] 6. **`board.decision.Answer` and `Answer.check`.** A sum type: an
  option number, or "Other" text. An option number past the last option is
  `BadAnswer`. Tests: the first and the last option, one past, an "Other"
  answer.
- [x] 7. **Migration 6.** Tables `decision` (ticket, question, asked by, asked
  at, recommended option, and the decided columns, with CHECKs so an open row
  has none of them and a decided row has exactly one of option and "Other"),
  `decision_option (decision, place, label, cost)` WITHOUT ROWID,
  `decision_rollup (ancestor, open, decision)` WITHOUT ROWID with an index on
  `decision` for the cascade, and `decision_total (ticket, open, count)`
  WITHOUT ROWID. Ticket 0 in the last two is the whole board, as parent 0 is
  in `stage_count`. Tests: a new file; a file at version 5 with tickets; the
  schema snapshot.
- [x] 8. **`store.Decision`.** What the changes return and the reads give,
  with its state as one union (open, or decided with answer, who, when and
  note) and its options in fixed buffers. A row read back is checked
  (`Corrupt` for any value the store could not have written). Tests: a row
  read back; damaged rows.
- [x] 9. **Decision statements.** Each insert, update, delete and read in
  `store.Statements`. Test: each prepares on the newest schema.
- [x] 10. **`store.decisions.ask`.** Checks in the error order: the ticket
  (`NotFound`), the texts, the options, then the limits. It inserts the
  decision and its options, one roll-up row for the ticket, each ticket above
  it and the board (at most 33), and adds 1 to the same open totals, in one
  transaction. Tests: at the top level and at depth 3; each refusal in order.
- [x] 11. **`ask` limit tests.** The 1,000,000th decision passes and the next
  is `DecisionLimit` (total set by SQL); number 99,999,999 passes and the
  next is `DecisionLimit`.
- [x] 12. **`store.decisions.record`.** As `ask`, with an answer, the agent's
  name and a note: the decision starts decided by that agent. It shares
  `ask`'s insert. Tests: decided by the agent; `BadAnswer`; the decided
  totals.
- [x] 13. **`store.decisions.decide`.** The operator answers an open
  decision: its roll-up rows and totals move from open to decided. The same
  answer again changes nothing; another answer is `AlreadyDecided`. Tests:
  an option, an "Other" answer, the repeat, `AlreadyDecided`, `NotFound`,
  `BadAnswer`.
- [x] 14. **`store.decisions.reopen`.** A decided decision goes back to open:
  its answer, who and note are cleared and its rows and totals move back. An
  open one changes nothing. Any decided decision may be reopened, the
  operator's own included (decision 1), so there is no new refusal. Tests: one
  decided by an agent, one by the operator, an open one, `NotFound`.
- [x] 15. **Remove a ticket with decisions.** `store.tickets.remove` takes the
  ticket's own totals off each ticket above it and the board, and deletes its
  own `decision_total` rows (that table has no foreign key). Its decisions,
  options and roll-up rows go by the cascades. Tests: at depth 1 and 32, then
  the counts check.
- [x] 16. **`store.decisions.list`.** The open or the decided decisions
  on a ticket and below it (or the whole board), 20 at a time, from one index
  range of `decision_rollup`, after an optional `D-n`. Each joins its ticket's
  name. The page also gives the scope's open and decided totals, so a pane
  scoped to a card has its tab counts (decision 3). Tests: the roll-up at
  depth 1 and 32; paging to the end gives each once in order; paging while
  decisions are decided and reopened skips or repeats none that stayed; the
  totals; `NotFound`.
- [x] 17. **`store.decisions.get`.** One decision by number, with its
  ticket's name. Tests: open, decided, `NotFound`. (Built before item 10, so
  ask's tests read back through it. In `store/decisions.zig`, not
  `levels.zig`: the reads belong with the decision changes, and work-server
  edits `levels.zig` on its branch. Item 16 goes there too, as
  `decisions.list`.)
- [x] 18. **The level gives the counts.** `Level` gets the open level's open
  and decided totals (the board's at the top); each `TicketCard` gets its open
  total. Tests: at the top, at depth 3, after a decide.
- [x] 19. **Counts check for decisions.** `decision_total` against the
  roll-up rows, and each decision's roll-up rows against its ticket's depth
  (depth + 1 rows, all with its state). Every change test ends with it. Test:
  each damage is found by its own check.
- [x] 20. **Query-plan test.** The new statements are in it. Test: a decide, a
  reopen and a ticket removal with decisions read no whole table.
- [x] 21. **The JSON.** `answer.decision` and `answer.decision_page` (with
  the scope's counts), and the level's two new fields. Tests: the exact JSON of each state and each answer
  kind.
- [x] 22. **Ask and record routes.** `POST /api/tickets/{id}/decisions` and
  `…/decisions/recorded`, each body read field by field (`400` for a
  malformed one). Route tests: `201` with the decision; a refusal of each
  kind.
- [x] 23. **List and get routes.** `GET /api/levels/{top or id}/decisions/
  {open or decided}?after=` and `GET /api/decisions/{id}`. Route tests: the
  pages; a bad cursor is `400`.
- [x] 24. **Decide and reopen routes.** `PUT` and `DELETE /api/decisions/
  {id}/answer`. Route tests: each state; `already_decided` is `409`.
- [x] 25. **MCP `ask_decision` and `record_decision`.** Tools, arguments and
  calls, with descriptions that tell an agent when to use each. Hints: not
  read-only, not idempotent. Contract cases: one success and one refusal each,
  compared with the route.
- [x] 26. **MCP `list_decisions` and `get_decision`.** Read-only and
  idempotent. Contract cases as above.
- [x] 27. **Live reload.** A test that a stream gets `changed` after each
  decision change by route and by MCP, and none after a refused one.
- [x] 28. **Docs.** Design sections 3 (the schema), 4 (the limits), 6 (the
  routes and shapes) and 7 (the tools); `server/BRIEF.md`.

Web (work-3256):

- [x] 29. **The types.** `Decision`, `DecisionOption`, `Answer`, `DecidedBy`,
  `DecisionPage`, `Level.decisions` and `TicketCard.openDecisions` in
  `types.ts`, with the limits, the new codes and their checks (`isDecision`,
  `isDecisionPage`, the answer checks). Tests: a whole value passes; each
  field wrong or missing fails.
- [x] 30. **The `Api` and the requests.** `askDecision`, `recordDecision`,
  `listDecisions`, `decide` and `reopen` in `api.ts` and `http-api.ts`, with
  each answer checked. Stub-fetch tests: each request and each wrong answer.
- [x] 31. **The fake.** The fake keeps decisions with the same rules, roll-up,
  counts and order. Tests: through the contract suite (item 32).
- [x] 32. **Contract cases.** On both targets: ask at depth 3 and read it at
  each level above and at the top; the counts on the level and the cards;
  decide by option and by "Other"; the repeat and `already_decided`; reopen;
  record; paging 120 decisions to the end; the refusals in order.
- [x] 33. **The pane's state.** `lib/board/decisions.ts`: the scope (the open
  level's ticket, or the top, or a card's ticket with its name, decision 3),
  the open tab, each tab's loaded pages, cursor and count, and one pure
  function per change (a scope opened, a page added). Opening another scope
  starts from empty pages. Tests for each.
- [x] 34. **The header button.** `PageHeader` gets "Decisions" with the
  orange count from `Level.decisions.open`, plain at 0, `aria-expanded` for
  the pane. Opening it closes the comments sidebar, and the other way round.
  Tests: 0 and 2 open; at the top and on a ticket; the toggle.
- [x] 35. **The pane and its lists.** `DecisionPane.svelte`: the title, the
  close button, the tabs with counts, the open list and the decided list as in
  the mockup, "Nothing is waiting on you.", and the next page when the last
  loaded decision shows (`IntersectionObserver`, as the comments do). Below
  700px it takes the full width. Tests by role and text, with a stubbed
  observer.
- [x] 36. **Deciding.** A click on an option calls `decide`; the "Other" box
  sends its text with Cmd+Enter or a "Use this answer" button that shows when
  the box has text. A refusal shows its message in the pane. Tests: an option,
  an "Other" answer, `already_decided` (decided elsewhere).
- [x] 37. **Reopen.** The Reopen button, on every decided decision (decision
  1), calls `reopen` and the decision moves back to Open. Tests: shown on an
  agent's and on the operator's decision, not on an open one, and the move.
- [x] 38. **The card line and live reload.** A card with `openDecisions > 0`
  (its ticket and every ticket below it) shows "Waiting on a decision"; a
  click on it opens the pane scoped to that card's ticket, titled "Decisions ·
  <name> <ID>" (decision 3). The header button opens the pane for the open
  level again. On `changed`, the page re-reads the pane's loaded pages with
  the level, under the existing one-under-way, one-queued rule. Tests: the
  line shown and not, with the open decision on the card's ticket and two
  levels below it; the click and the title; the header button after a card's
  scope; a decision made elsewhere leaves Open with a stub `watch`.
- [x] 39. **The browser check.** `.scratch/web/checks/decisions.mjs` against
  the real binary and a real build, in Chromium and Zen at 1440×900 and
  390×844: an agent asks through MCP and the count, the card line and the
  pane show it in a second open page with no reload; the operator decides by
  option and by "Other" and the count drops in both pages; `record_decision`
  shows under Decided with Reopen; Reopen moves it back. Screenshots beside
  the mockup on this ticket, each difference named and fixed or agreed.
- [x] 40. **Docs and the gate.** `web/BRIEF.md`, `README.md`,
  `CHANGELOG.md`; then the milestone gate, until a round finds nothing new.
  Stop at "gate passed" for the operator's sign-off.

## Decided

- **One answer per decision, no history.** A decision holds its last answer
  only. The board's comments remain the place for a story; this keeps one
  state per row.
- **Options are fixed at ask time.** No route changes a question or its
  options. An agent that needs a new question asks a new one.
- **`record_decision` makes a new, decided decision.** An agent does not
  answer an open decision: open ones wait on the operator. This keeps the
  operator's questions for the operator.
- **The page decides as the operator; MCP's `record_decision` decides as the
  named agent.** The server is local only and has no login (design section 8),
  so the name is the agent's own word, as `askedBy` is.
- **Agents learn an answer by reading** (`get_decision`, `list_decisions`).
  MCP has no push today (design section 7: it never streams).
- **Kept counts, not counted** (design section 3): `decision_total` per
  ticket and for the board, changed in the same transaction as the roll-up
  rows. Narrow tables, as M21a chose for `stage_total`, so a change does not
  rewrite a ticket's row and its description.
- **Ticket 0 is the board** in `decision_rollup` and `decision_total`, so the
  top level's list and counts read one index range, as `stage_count` uses
  parent 0. These two tables have no foreign key on the ticket; the cascade
  runs from `decision`.
- **No removal of a decision.** Nothing asks for it; a ticket's removal takes
  its decisions.
- **The pane shows a decision's note when it has one, and the page writes no
  note.** The mockup has no note box; agents write notes through
  `record_decision`.
- **One pane at a time.** The decisions pane and the comments sidebar both sit
  over the board on the right, so opening one closes the other.
- **The `Api` gets `askDecision` and `recordDecision`** though the page does
  not ask: the contract suite must make open and agent-made decisions on both
  targets.
- **Option labels are compared byte for byte** after the trim (M21b.5), so
  "Keep it" and "keep it" are two labels, as ticket names are. The fake (item
  31) does the same.
- **Web 4.1 unchanged** (operator, 25/11/2026, through work-3256): after a
  decide or a reopen, the pane changes nothing locally; the read after the
  server's change event (about 50 ms) moves the decision between the tabs
  and updates the counts. Items 33, 36 and 37 have no local-move functions.
- **An `options` array of more than 32 is malformed (400)** (M21b.22): the
  server reads options into a fixed array, so a full body of small escaped
  options cannot outgrow the parse buffer (a review found that crash). From
  7 to 32 the store still checks every text, then refuses `bad_options`.
  work-3256 told.
- **A recorded decision's `note` may be left out or null**, on the route
  and the MCP tool alike, and is then empty (work-kanban, M21b.25: each tool
  matches its route). work-3256 told.
- **Limits as in "The shapes".** The mockup's longest texts fit well inside
  them.
- **The "Other" box grows with its text, as the comment box does** (item 39,
  decided for the operator by the communication agent on 25/11/2026). It
  starts one line high and grows to a limit, then scrolls, with no drag
  handle (`resize: none`, as the mockup has). Both boxes share one function,
  `fitToText` in `lib/board/text-box.ts`.

## Decisions taken with the approval (25/11/2026)

All three as recommended:
1. No edit; Reopen on every decided decision, the operator's own included.
2. Open decisions do not block a move to Done.
3. The card line covers the card's ticket and every ticket below it; its
   click opens the pane scoped to that ticket, with the ticket's name in the
   pane's title.

Following from 3, decided by work-decisions: a decision page carries its
scope's open and decided totals, so the tabs of a pane scoped to a card have
their counts without another request (items 16, 21, 33).

## Real decisions for the operator (asked)

1. **After a decision is decided: reopen only, or also edit, and who may
   reopen.** Recommended: no edit; Reopen on every decided decision, the
   operator's own included. A click on an option decides at once, so a
   misclick needs a way back, and a reopen then a new click does the work of
   an edit with one route fewer. Cost: this goes past the mockup, which shows
   Reopen only on agent-made decisions. Other options: (a) the mockup as it
   is: Reopen on agent-made decisions only, and the operator's answers are
   final (the server refuses the rest with a new code); (b) an edit route as
   well, which adds a second way to change an answer.
2. **Do open decisions block a move to Done?** Recommended: no. The card shows
   "Waiting on a decision" and the header count stays, so nothing is hidden;
   a block adds a refusal to `moveTicket` and couples two features. Other
   option: a ticket (or one with an open decision below it) cannot move to
   Done; the move is refused with a new code.
3. **What a card's "Waiting on a decision" covers, and what its click opens.**
   Recommended: it covers the card's ticket and every ticket below it (as the
   progress bar and the comment count do since M21a and M20), and the click
   opens the pane for that card's ticket, with its name in the pane's title.
   At the top level, a card then says which branch waits, and its click shows
   only that branch's questions. Cost: the pane needs a scope apart from the
   open level (one more piece of state, item 33). Other option: only the
   card's own decisions, and the click opens the pane for the whole open level,
   as the mockup does.

## Comments

- 25/11/2026: plan written by work-decisions from the brief of work-kanban,
  the approved mockup, the design (sections 3 to 9) and M15, M20 and M21a.
  Not yet approved.
- 25/11/2026: on the live board, TL-112's description holds the plan
  summary, and items 1 to 40 are TL-115 to TL-154 (M21b.n is TL-(114+n)), in
  Backlog until the operator approves the plan.
- 25/11/2026: the operator approved the plan, the seams and the three
  decisions as recommended (through work-kanban). Items 14, 16, 33, 37 and
  38 updated for them. All 40 sub-tickets moved to To do. Server items 1 to
  28: work-decisions (items touching existing store, levels and route files
  wait for M21a's server items). Web items 29 to 40: work-3256, after M21a.

## Item reviews

- **M21b.1 decision limits.** mr-review: the byte limits' doc comment named
  only names, descriptions and comments (applied: it now covers any text);
  two nits kept (the `decision_` prefix only where the bare word is unclear,
  as for tickets; the `min >= 2` check guards the rule that a decision is a
  choice). STYLE.md: no findings (the same comment noted, applied).
  TIGER_STYLE.md: the same comment (applied).
- **M21b.2 decision_id.** mr-review: no findings (the page has no decision ID
  rule yet, so the cases follow the comment ID's). STYLE.md: no findings; noted
  the test comment did not match its cases. TIGER_STYLE.md: the same comment
  (applied: it names the added near misses).
- **M21b.4 decision texts.** An agent's name uses `clean_name`, so no new
  function. `clean_name` and `clean_comment` now share `trim_filled`. A blank
  cost is refused: every option says what it costs. mr-review: no findings;
  nits: the test's text sized from one limit (applied: from the largest of
  the four); "one-line" cost keeps an inner line break as names do (kept: the
  plan has no line-break rule). STYLE.md: no findings. TIGER_STYLE.md: a
  102-column line, the same sizing, `trim_filled` without asserts, and no
  trim-before-count case (all applied).
- **M21b.5 check_options.** mr-review: the test helper's name broke the
  `test_` prefix pattern (applied: `test_options`); case in labels (decided:
  byte for byte, recorded under Decided). STYLE.md: no findings.
  TIGER_STYLE.md (optional, applied): nothing asserted the labels were
  trimmed, so `board.text.is_trimmed` is new and `check_options` asserts it
  for each label and cost.
- **M21b.6 Answer.** mr-review: a milestone name in a test string (applied).
  STYLE.md 2.3: `check_answer` was a method in disguise (applied:
  `Answer.check`). TIGER_STYLE.md: the field holds an index, not an option
  (applied: `option_index`; the JSON stays `{ option: n }`), and the edges at
  2 and 6 options were not tested (applied).
- **M21b.3 refusal codes.** Placed by the order rule, not at the end
  (recorded under "The shapes"). `already_decided` is `409`. mr-review: a
  milestone name in a comment (applied); the "names its ID" test missed
  `AlreadyDecided` (applied); item 3's text still said "the end" (applied).
  STYLE.md: no findings (merging the two `409` arms is optional; kept apart for
  plain reading). TIGER_STYLE.md: a 101-column test row (applied). Two
  `test-api`/`test-mcp` runs failed once while other agents built in the same
  tree, then passed (18/18 steps) with no change.
- **M21b.7 migration 6** (branch `m21b`, from `m21a` at M21a.1). The test
  failed, then passed. A further test ties the option CHECKs to
  `board.limits`. mr-review: `decision_total` had no word on who deletes a
  removed ticket's rows (applied: a comment, and item 15 names the delete);
  the cascade plan used a stand-in delete by number (applied: by ticket, the
  form the cascade runs). Kept: the names `recommended` and `chosen` (they
  match the JSON and the plan). A comment now says why `option_count` is
  stored. STYLE.md: no findings. TIGER_STYLE.md: an 80-line test (split in
  two, with a shared board); valid rows at each edge (added: 6 options, place
  5, the last option chosen by the operator); compound CHECKs (split); the
  name `columns` (now `test_insert_decision`). All applied. `zig build test`:
  26/26 steps, 317 tests.
- **M21b.8 store.Decision.** STYLE.md: reading a decided state belonged to
  `Decided` (applied: `Decided.read`); the generic `Text(bytes_max)` moved to
  `store/Text.zig` (Rule 1.2). mr-review: callers had to step option rows
  themselves and a missing last option went unseen (applied: `read_options`
  steps the rows and refuses fewer or more); `Text.read` copied `row.zig`'s
  clean-and-copy rule (applied: `row.clean_text`, which `row.name`,
  `row.description` and `row.comment_text` now use too); no test of the
  longest texts or a reused buffer (added). TIGER_STYLE.md: two aliases in one
  call (gone with `Decided.read`); too few asserts (added); column numbers
  not tied to names (a comptime block, with the plain-columns check for
  `RETURNING`); "place" and "index" for one thing (now "index" in Zig, `place`
  only for the SQL column). Open for item 16: a `Decision` is about 25 KB, so
  a page of 50 does not fit a request thread's memory.
- **M21b.9 decision statements.** Appended at the end of the list, as
  work-server edits the same file. STYLE.md 3.5: ticket 0 as the board needed
  a name (applied: `Statements.ticket_board`). TIGER_STYLE.md: `place` meant
  both a ticket's place and an option's index (applied: the column is now
  `option_index`, in its own commit `cebecf7`, as migration 6 is not
  released). mr-review: the rename broke the build mid-review (fixed); the
  page's ticket-name column sat apart from its reader (applied: a
  `Decision` now carries its ticket's name, every read joins the ticket
  through `Decision.select` and `Decision.columns`, and the changes give
  back only the number, so one read fills every result); the roll-up update
  also counted rows already in the new state (applied: `AND open != ?2`);
  `decision_total_add` took a count every caller sets to 1 (applied: 1 in
  the SQL). Kept: the cascade test here and in the migration test, as the
  comment cascade has both. `zig build test`: 26/26 steps, 336 tests.
- **M21b.17 decisions.get** (built before item 10; in `store/decisions.zig`,
  reasons under item 17). mr-review: the test could not tell TL-2's name from
  another ticket's, as `chain_make` names all "Level" (applied: TL-2 renamed
  "Form"); the two moves from the plan were not on the ticket (recorded);
  a check of the number that cannot fail is now an assert, as in
  `levels.ticket_read`. Kept: the name `read`, as the changes read back with
  it next. STYLE.md: no findings; two unused imports (removed). TIGER_STYLE.md:
  too few asserts (added), lead comments on two tests (added), a SQL string
  named like an option (renamed `option_delete`).
- **M21b.10 decisions.ask.** Every text is checked for `Blank` before any for
  `TooLong`, across the question, the name, every option, the "Other" answer
  and the note, as `Blank` comes first in the order. mr-review: pass; a bare
  `catch` on the note (applied: the error is named). STYLE.md: an optional
  answer beside a note whose "" meant open (applied: one `?Answered`); a
  two-state `i64` (now `bool`); a trivial test constructor (removed).
  TIGER_STYLE.md: three numbers of one type in one call (applied: a
  `Rollup` struct, as `comments.zig` has); a thin read-back check (applied:
  question, recommended, time and state too); asserts in `kept`; a negative
  guard (now positive); a copy of "decided" (gone); an unexplained loop bound
  (now `state_count + 1`, tied to `Decision.State` at comptime).
- **M21b.11 ask limit tests.** mr-review: only the open half of the count
  was tested (applied: the board holds one open and 999,998 decided before
  the 1,000,000th); the counts-check comment held for one test only
  (rewritten: it holds when decided decisions are set); no `TooLong` before
  the limit (added). STYLE.md: no findings. TIGER_STYLE.md: two numbers of
  one type by position (applied: `TestCounts`, as `comments.zig` has); a
  blank line after `errdefer`; ticket 0 written as a literal (now
  `Statements.ticket_board`). Item 19 adds the counts check to the number
  test, whose counts agree.
- **M21b.12 decisions.record.** Through ask's shared insert. mr-review:
  pass; no too-long "Other" text in the refusal test (added, with a single
  option, so it shows the text comes before `BadOptions`). STYLE.md: no
  findings; the shared insert spelled out `RecordError` (applied).
  TIGER_STYLE.md: the same two points (applied).
- **M21b.13 decisions.decide.** Order agreed with work-3256: `NotFound`, the
  "Other" text, `BadAnswer`, `AlreadyDecided`; the same answer (option, or
  "Other" text after the trim) changes nothing, even on an agent's decision.
  mr-review: no test reached `state_move`'s `Corrupt` checks (added: a missing
  roll-up row is `Corrupt`, totals unchanged); the refusal test did not read
  D-2 back (added); the answer split into bind values twice (one
  `answer_bind`). STYLE.md: no findings. TIGER_STYLE.md: the answer passed by
  value (now by pointer); no asserts in `answer_same` (added); compound tag
  and value conditions (nested switches); `depth` read before it was needed
  (moved, with a paired assert); `@intFromBool(open)` twice and an unpaired
  `from` (now `source_open` and `target_open`); a bare `false` at the call
  (now a state tag, `.decided` or `.open`); the operator's binds unexplained
  (a comment). A reviewer saw one `zig build test` failure in
  `api/web.zig` ("a symlink out of the web build is not followed"); it did not
  show in this item's full run (26/26 steps, 356 tests). Recorded in case it
  shows again.
- **M21b.14 decisions.reopen.** mr-review: pass. STYLE.md 4.5: the
  update's row checks could fail only through a programmer error, as the
  decision was read in the same transaction (applied: asserts on the step
  results, in `reopen` and `decide`); a doc line read two ways (now "whoever
  decided it"). TIGER_STYLE.md: `number` not asserted (added, in `decide`
  too); the `Corrupt` test did not show the decision's own row was rolled
  back (added: it reads D-1 back, still decided).
- **M21b.15 remove a ticket with decisions.** Test first (failed, then
  passed). mr-review: no test of a damaged total above (added, with one of a
  damaged own total: each remove is `Corrupt` and removes nothing); the
  ticket's own totals were trusted unchecked, unlike its comment total
  (decided: checked against its decisions by state, through a new
  `decision_ticket_count` statement, so damage shows at the remove, not only
  in the counts check); a plural struct name (now `StateCount`). STYLE.md: no
  findings. TIGER_STYLE.md: two `i64` arguments side by side (now a state
  tag); the 1-or-0 unasserted (gone with the tag); the returned ticket
  unchecked (asserted); the ancestors unasserted (asserted); the name.
- **M21b.16 decisions.list.** In `store/decisions.zig`, as decided at item
  17. Page size 20, not 50 (reason under "The shapes"; work-3256 matched it
  in the page's types and fake). STYLE.md 2.2: filling the page belonged to
  `Page` (applied: `Page.read` and `read_rows`, as `CommentPage` has).
  TIGER_STYLE.md: an alias for "first page" and a split branch (one branch
  on the cursor); no per-row asserts (added: state and order in the loop); no
  check of the totals against the page (added); a mutable scope (now const);
  `usize` in a test helper (now `u32`, with `@divFloor`). mr-review: no test
  that a list and its totals keep to their scope (added: a sibling ticket's
  decision is left out of TL-1's page and counts); the options read written
  twice (one `options_read`); the page size as literals in tests (now from
  the limit); the depth 32 test did not check the decided total (added).
- **M21b.18 level counts.** Test first (failed to compile, then passed).
  `Level.decisions` from the parent's `decision_total` (the board's at the
  top); each card's open decisions from its own row. mr-review: the card read
  was written twice (one `card_read`, so later pages are covered too); stale
  "each with its progress" comments (fixed); the top level not read again
  after the decide (added). STYLE.md: no findings. TIGER_STYLE.md: no check
  that a card counts no more than its level (asserted in `get_level`); the
  cost sketch (now two lookups by key per card, 400 for a level); the field
  name (now `decision_open_count`, as `comment_count`; the JSON name stays
  `openDecisions`).
- **M21b.19 counts check.** Three checks after the stage-totals one: the
  roll-up chain (ticket, each above, board, in the decision's state), the
  totals (a 0 row is no row), and total rows of removed tickets. Every
  decision change test ends with it, but the 1,000,000th limit test, whose
  board total is set alone. mr-review: the depth-32 test did not end with it
  (added); doc comments named only tickets and comments (fixed); the limit
  test did not say why it skips the check (said). STYLE.md: no findings.
  TIGER_STYLE.md: a stale `expect_counts` doc (fixed); no damage the roll-up
  check alone finds (added: two rows swap states, totals still agree).
- **M21b.20 query-plan test.** Every decision statement was already in the
  no-whole-table test (item 9), with the cascade test. New: the roll-up state
  change and the ticket's decision count use their indexes, and no page sorts
  its rows, with a known sort as a control. mr-review and TIGER_STYLE.md: the
  "PRIMARY KEY" check also matched the joins, so it could not fail (applied:
  it matches the roll-up's own line, and names the statement on failure).
  STYLE.md: no findings.
- **M21b.21 the JSON.** `answer.decision`, `answer.decision_page` (with the
  scope's `counts`), `decisions` on a level (never null) and `openDecisions`
  on a card, as in "The shapes"; mr-review checked them against the page's
  `types.ts` on `m21b-web`. mr-review: the test helpers sat outside the file's
  `testing` struct (moved); the full-page test checked only its ends (now the
  exact JSON of all 20). STYLE.md 2.2: a helper wrote a `Text`'s fields from
  outside (applied: `Text.set`). TIGER_STYLE.md: no asserts on a decision's
  options and answer before writing (added); the two totals not asserted
  together against the limit (added); a card's count not checked against its
  level's (added); the card's doc comment (fixed).
- **M21b.22 ask and record routes.** mr-review: a blocker, a full 64 KiB body
  of escaped options ran the parse buffer out of memory and reached
  `unreachable` (fixed: at most 32 options in a fixed array, more is 400,
  with a route test of that body; a focused re-review confirmed the bound for
  any body); the operations sat after the tests (moved above the test
  helpers). STYLE.md: no findings; an unused `body.Decide` (moved to item 24).
  TIGER_STYLE.md: no input asserts in the operations (added); the kept
  answer's kind unchecked (asserted); `Answer.beyond` untied to the limit (a
  comptime assert); no asserts in the parsers (added).
- **M21b.23 list and get routes.** mr-review: the refusal rows used valid
  IDs, so they could not prove a malformed request comes before
  `invalid_id` (now each 400 row has a bad ID beside its bad part, as the
  comment rows do); the route parse table lacked the new routes (added).
  STYLE.md: no rule broken; the open-or-decided state as a bool (see
  TIGER). TIGER_STYLE.md: a compound negated condition and a bool for a
  two-state value (applied: `Route.DecisionState`, parsed by name).
- **M21b.24 decide and reopen routes.** `DELETE .../answer` answers `200`
  with the decision, not `204`, so the page gets it back. mr-review: the new
  operations sat under the stream test's comment (moved up); no `too_long`
  route case (added, with its `not_found` before it). Noted for item 27: the
  stream-count tests cover no decision change yet. STYLE.md: no findings.
  TIGER_STYLE.md: the same placement; no check of the kept answer (added:
  the answer's kind; who decided is not asserted, as the same answer again
  keeps an agent's decision as the agent made it); the no-change reopen's
  status unchecked (added).
- **M21b.25 MCP ask_decision and record_decision.** Descriptions say when to
  use each (ask when the choice is the operator's; record one you were sure
  of, which the operator can reopen). The route's `note` became optional too,
  as work-kanban decided, with a contract case without one. mr-review: a doc
  comment split by the new code (fixed); "Twelve tools" (now Fourteen); no
  tests of the paths only MCP has (added: bad-argument shapes, more than 32
  options, an answer of both kinds, `invalid_id`, and the refusal order);
  the title (now "Ask the operator to decide"). The description names
  `get_decision` and `list_decisions`, which item 26 adds next. STYLE.md and
  TIGER_STYLE.md: the same two comments (fixed); `asked_by` against `agent`
  (kept: each tool mirrors its route's body).
- **M21b.26 MCP list_decisions and get_decision.** Contract cases on boards
  that now hold D-1; argument and refusal tests for the paths only MCP has.
  mr-review: pass; a bool for the state (see below); no comment on why
  `after` is read before the parent (added); no test of the whole board
  (the contract case now leaves `parent` out). STYLE.md 3.1 and
  TIGER_STYLE.md: the state as `open: bool` (applied: the store's state
  type, parsed by name, with asserts); no asserts in the parser and on the
  page (added); a stale test comment (fixed).
- **M21b.27 live reload.** Counted at `api.operations`, which routes and MCP
  tools both call; the MCP contract tests check each route and its tool
  count the same. Each committed decision change counts once (the same
  answer again and a reopen of an open one included, as each commits); a
  refused one counts nothing. mr-review: a stale "eight changes" comment
  (fixed); the test options outside `test_operations` (moved). STYLE.md: no
  findings. TIGER_STYLE.md: the same move; a copied `Ask` with one field
  changed (now its own literal); the refused test's comment now says how.
- **M21b.28 docs.** Design sections 3 (schema, decision notes), 4 (limits,
  page of 20), 6 (routes, error order) and 7 (tools); `server/BRIEF.md`.
  mr-review: older lines made untrue (fixed: the hints of the four new
  tools; "one per operation", as `decide` and `reopen` are the operator's
  only; `D-n` among the IDs; the brief's module lines and counts check; the
  error order said `api.ts` has the new codes, which come with the page's
  work; the design's status line). STYLE.md: no rules for docs.
  TIGER_STYLE.md: why `decision_rollup` and `decision_total` have no foreign
  key (said: ticket 0 is the board); the same "one per operation" point.

## M21b gate (server half)

### Round 1

- mr-review (should fix): reads asserted values that come from the file, so
  a damaged file would stop the server, where the store's rule is
  `Corrupt` (fixed in chunk 1: `totals_read` refuses counts past the limit;
  a page refuses a row whose state differs from its roll-up row, and a total
  that disagrees with its rows; a level refuses a card with more open
  decisions than the level; a test for each damage). Nits, in chunk 2: the
  route's own state type beside the store's; the `Worker` doc comment.
- STYLE.md (chunk 2): a `catch` that does what `try` does; `kept`'s ""
  sentinel; `Cleaned.recommended` a second copy of the options' flags; a doc
  comment split in `levels.zig`.
- TIGER_STYLE.md (chunk 2): `handle_route` and three tests over 70 lines;
  three doc comments split or moved; `row.clean_text` returns `usize`;
  assertion density in `Decision.zig`, `Text.zig` and a few functions;
  `Page.read`'s `scope` unchecked against the cursor; `page_count` naming;
  an `else if`; a three-line assert `if`; ragged comment wraps.
- Chunk 2 applied every other finding:
  - `Cleaned.fill` checks every text for `Blank` first (`blank_check`), then
    cleans with `try`, so no "" placeholder and no `too_long` flag;
    `Cleaned.recommended()` works the index out from the options.
  - One state type, `board.decision.State`, for the path, the MCP argument,
    the store's cursor and `Decision.State`'s tag; the route's own enum, its
    mapping and the store's alias are gone.
  - `handle_route` is split: `handle_route_api` and `handle_route_decision`
    (30, 58 and 34 lines). The three long tests' case tables are file-level
    constants.
  - `ListCursor.scope()` replaces `Page.read`'s second `scope` argument.
  - `row.clean_text` gives `u16`, with asserts; asserts added in
    `answer_bind`, `limits_check`, `Decision.option_index` and `Text`.
  - The split doc comments are back above their functions; the `Worker`
    comment names the decision page; `page_count` names are
    `page_decision_count`; ragged comments rewrapped.

### Round 2 (over d124f36 and f4e95ca)

- mr-review (should fix): two new list checks had no test that reached them
  (the state check in `read_rows`, as the open page never reads a decided
  roll-up row; the "more follow" check, as every damage case had one
  decision). Fixed in chunk 1 (e79b539): the state case also turns TL-1's
  total to decided and lists the decided page; a new case asks 21 decisions
  against a total of 20. Removing either check now fails the suite (checked).
  Nits: the limit as a literal (now `comptimePrint`); two `totals_read` checks
  the sum check covers (removed); `Totals.of` for the switch written twice.
- STYLE.md: 3.4, `handle_route_decision`'s `else => unreachable` (now every
  other route by name, so a new route fails to compile); 1.3, the MCP
  `DecisionState.State` alias (gone); 5.2, `answer_bind` switched twice (once);
  5.4, nested list checks (flat simple guards).
- TIGER_STYLE.md: `blank_check` and `not_blank` without asserts (asserts added;
  `not_blank` is `blank_check_text`); `fill`'s lost postconditions
  (`filled_check`); compound and negated list checks (guards with captures);
  a two-booleans compare (`activeTag`); a comment above the wrong line, a
  comment after `});`, a ragged doc comment (fixed); an always-true assert in
  `Text.read` (now the rest of the buffer is zero); the pair in `Decided.read`
  (put back). `handle_route_decision` renamed `handle_route_api_decision`.
- Decided, not changed:
  - `handle_route` keeps `else =>` into `handle_route_api`: that switch names
    every route, so a new route already fails to compile there.
  - `handle_route_api` keeps its three asserts beside the `unreachable` arm
    (STYLE.md 5.2 against Tiger's assertion density; the asserts state the
    precondition at the top).
  - `blank_check` keeps its own list of texts beside `fill`: round 1 chose it
    to drop the "" placeholder and the `too_long` flag. A text left out of
    `blank_check` is still refused as `Blank` by `fill`; only its order
    against another text that is too long would be wrong.
  - `totals_read` keeps the last of two rows of one state: the primary key
    (ticket, open) makes two impossible (before this milestone's gate).

### Round 3 (over e79b539 and 3ef43bc)

- mr-review: a line of 113 columns in `mcp/arguments.zig` after the alias went
  (broken after `orelse`); an uneven doc comment wrap; `filled_check`'s doc
  promised trimmed texts it did not assert. Tests pass; both new list checks
  re-proven by mutation.
- STYLE.md: no findings. Two stale comments noted for Tiger: the
  `unreachable` arm's comment named the wrong function for `.events`, `.web`
  and `.mcp`; `filled_check`'s doc (both fixed).
- TIGER_STYLE.md: the same long line; `filled_check` now asserts every text
  trimmed, as its doc says; braces on two multi-line `if`s (`filled_check`,
  `read_rows`); `Totals.of` asserts the totals and the result within the
  limit; the test field `asks` is `ask_count`; the wraps.

### Round 4 (over fed5568)

- STYLE.md and TIGER_STYLE.md: no findings.
- mr-review: pass, one nit: the `unreachable` arm's comment said "these
  three", which a reorder of the arm would make wrong (now names `.events`,
  `.web` and `.mcp`).

### Round 5 (over 9a79c5e)

- mr-review and STYLE.md: nothing new.
- TIGER_STYLE.md: the new comment wrapped with "the rest." alone, though it
  fits in 100 columns ("Use it up"): now one line of 91 columns.

### Round 6 (over 53fe58a)

- mr-review, STYLE.md and TIGER_STYLE.md: nothing new. The server half of
  the M21b gate has passed.

## Web item reviews

Each web item had `mr-review` and a `WEB_STYLE.md` pass in separate subagents,
two rounds each unless said. The full text of each is on its board ticket
(TL-143 to TL-154).

- **M21b.29 the types** (5726c86, then 31e5e7b for the level's counts).
  mr-review: answers with a negative or fractional option were let through
  (fixed); a page's `next` was not tied to its last decision (fixed); the
  clean-text and time checks were copied (now shared). WEB_STYLE: a milestone
  name in a fixture (6.3), comments as sentences (6.2), boundary tests (7.1).
  The level's two fields waited for the server's level JSON.
- **M21b.30 and .31 the requests and the fake** (bd84769, one commit: the
  `Api` does not compile without the fake). mr-review: the fake listed by
  array order (now by number); a record read the clock twice (now once). Many
  tests added, each wrong HTTP answer included. WEB_STYLE: no `as`; types
  declared once; no copied limits. Agreed with work-decisions: blank before
  too long across all texts, and the decide order.
- **M21b.33 the pane's state** (ca25c50, with f15cff6, pages of 20).
  mr-review: no function for a read again (added `withTabRead`). WEB_STYLE:
  boundary tests and names. The operator's choice: no local move after a
  decide or a reopen (Web 4.1 unchanged).
- **M21b.34 the header button** (6496da4). mr-review: a click with the
  comments open only closed them (fixed); a level's pane did not follow to a
  new level (fixed); 44px on a phone (fixed). WEB_STYLE: a test found the count
  by class (fixed).
- **M21b.35 the pane and its lists** (a469fde). mr-review: the failure message
  stayed after close; a late page was not checked against its list; focus and
  Escape; arrow keys on the tabs; copied helpers (now `sidebar-keys.ts`). All
  fixed. WEB_STYLE: declarations made once; names; comments.
- **M21b.36 deciding** (f87e0d9). mr-review: options came back enabled before
  the read after a decide landed (fixed: the decide waits for it); overlapping
  reads (fixed: one queue). WEB_STYLE: a test of the Other box's limit (7.1);
  two values that had to agree (2.2).
- **M21b.37 Reopen** (df9a314). mr-review: an alert followed its decision to
  the other tab (fixed, with a test that fails without it). WEB_STYLE: no
  findings, then the same test.
- **M21b.38 the card line and live reload** (ee8d64b). mr-review: a card's pane
  on a removed ticket failed on every change (fixed: it closes and says why);
  a name shared with the level's toggle (now `onCardDecisions`); 44px on a
  phone; focus on close. WEB_STYLE: cards found by structure (7.2), a CSS
  phrase (6.2), a silent `not_found` (4.2).
- **M21b.32 contract cases** (154a438, after merging m21b at 8c49089). mr-review:
  the refusal-order cases did not each break every later rule (fixed); no
  `invalid_id` for reopen and list (added); card counts went down one level
  only; Decided order could not tell number from time (fixed). WEB_STYLE:
  counts copied from the limits (2.1, fixed).
- **M21b.39 the browser check** (e0bef3c, 1c18225, 23ed311). 42 of 42 checks in
  Chromium and Zen at both sizes; the record, with screenshots beside the
  mockup and eleven differences each fixed or agreed, is
  [`../../web/m21b-browsers/README.md`](../../web/m21b-browsers/README.md).
  mr-review: checks that did not prove the answer stored, an ask into an open
  pane, the second window's size, a start-up timeout (all fixed; the first
  timeout stopped each server after 10 s and was fixed before the record run).
  WEB_STYLE: test names (6.1).
- **M21b.40 the docs** (aba0678): CHANGELOG, BRIEF, MILESTONES and README;
  reviewed by the gate.

## Web gate

### Round 1 (25/11/2026)

mr-review (full checklist, with its spec-review subagent) and a WEB_STYLE pass
over 0dabf3a..aba0678. Fixes in four chunks:

- **d5b235b, the style findings.** Eight comments made full sentences (6.2);
  the options comment names the limits (2.1); focus through an `instanceof`
  guard, not a typed `querySelector` (2.3); the pane tests a blank Other
  answer as the API does.
- **ff7ff03, the pane reads with the level.** The pane's read again ran in a
  queue of its own; it now runs inside the level's read, marked as the
  comments are, under the one queue, whose promise settles when the covering
  read lands. A tab whose first read failed or was dropped is read with the
  next change; a page asked for before a change is dropped; a page that names
  a next page but adds nothing, or gives back its cursor, stops the read as a
  fault. Decide and reopen share one function.
- **b0fb93e, too many options sent.** The fake refuses more than
  `optionsSentMax` (32) options as malformed, as the server does; the contract
  suite has malformed decision requests on both targets, and a negative
  option as `bad_answer`. A two-field answer is left out: the HTTP `Api` sends
  one field, so a typed page cannot send two, and the server's own body tests
  refuse it.
- **c987708, the card line with the comments open.** One click on "Waiting on
  a decision" opens the pane and closes the comments; each line's name carries
  its ticket ID; the `invalid_id` message no longer names only tickets; a
  comment says why the pane stays open on a press outside.
- **The ticket record** (this section and the item reviews above).

Kept, with the reason:
- A card's pane keeps the ticket's name from the click if the ticket is
  renamed while the pane is open. Rare, and the next opening shows the new
  name; a fix needs the name carried or looked up.
- The pane's sidebar CSS repeats the comments sidebar's. A shared sidebar
  component is a refactor of both, with no change the operator would see.
- The fake's `checkOptions` and `types.ts`'s `isOptions` both know the option
  rules: one refuses a request, the other checks a server answer.
- `+page.svelte` grew by about 220 lines of decision reading. Moving it to a
  module is a refactor with no behaviour change; no written rule asks for it.
- `decisions.mjs` names its synthetic tickets after the mockup's ("M21.7: file
  cache and disk check"), so the screenshots compare like with like.

Small things the plan did not ask for, for the operator to confirm at
sign-off: the Decided tab's empty text "Nothing is decided yet."; Escape
closes the pane; the arrow keys move between the tabs; a card's pane closes
when its ticket is removed, and says why; a level's pane follows to a newly
opened level.

### Round 2 (25/11/2026)

mr-review (full checklist, fresh) and a WEB_STYLE pass over aba0678..6eb8ab7,
the round 1 fixes. Fixed in one chunk:

- **A failed level read skipped the pane's read again**, so after a decide
  whose level read failed, the decision showed active again under Open. The
  pane is now read in both outcomes (`readDecisionsIfStale`); a test fails the
  level read once after a decide.
- **No test proved the guard on a page asked for before a change**, or the
  cursor branch of the stuck-page guard inside the one queue, where an endless
  read would block every later read. Each now has a test that fails when its
  guard is removed (checked by removing it).
- **Two ways to mark a control that opens the pane** (a ref and a data mark):
  now one mark, `data-opens-pane`, found through `paneOpeners`.
- WEB_STYLE 6.2: three comments that began "Whether" are sentences now.
- Nits: a comment rewrapped, an import in order, a parameter named
  `otherwise` as `failureText`'s is.

Deferred, already so before M21b: if `readPage` ever threw outside its own
`try`, the queue would stay under way for good.

### Round 3 (25/11/2026)

mr-review (full checklist, fresh) and a WEB_STYLE pass over 6eb8ab7..88b8c35.
WEB_STYLE: no new findings. mr-review: the round 2 fixes are correct. The
pane read in the level read's failure path cannot run on a first read that
fails, and cannot race a later read. Two test nits, fixed in 66a1516:
- The decision tests restore their mocks after each test, as the other route
  tests do.
- The test of a page asked for before a change waits until that page has
  landed before it checks, so it cannot pass by looking too soon. It still
  fails with the guard removed.

### Round 4 (25/11/2026): gate passed

mr-review (full checklist, fresh) and a WEB_STYLE pass over 88b8c35..66a1516:
no new findings from either. `npm run check` is clean and `npm test` passes
1040 tests. The browser check (`decisions.mjs`) passes 42 of 42 in Chromium
and in Zen, at both sizes, on a ReleaseSafe server and a build made in a
clean worktree of 66a1516.

The web half of M21b has passed the gate. M21b is resolved only after the
operator signs it off.

## Sign-off (25/11/2026)

The operator signed off M21b and approved its deploy to the board on 4180,
through work-3256. The sign-off covers the items listed for confirmation:
the Other box grows with its text as the comment box does; the five small
behaviours the plan did not ask for (the Decided tab's empty text, Escape
closes the pane, the arrow keys move between the tabs, a card's pane closes
and says why when its ticket is removed, a level's pane follows to a newly
opened level); and a card's pane keeps the ticket's name from the click. M21b
is resolved.

