# TL-240: decisions on the board (a Claude Code mod and a kanban skill)

Type: task
Labels: wayfinder:task
Mode: HITL
Status: plan approved by the operator on 01/12/2026 (all 17 items; real decisions 1, 2 and 3 as recommended); gate passed 01/12/2026, waiting for the operator's sign-off and install.
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-240 (under TL-2), In progress. Sub-tickets: TL-241 "Mirror
questions to decisions", TL-242 "Record terminal answers", TL-243 "Answer
from the board" (deferred), TL-275 "Kanban skill for agents".
Blocked by: none for the plan. Builds on M21b ([decisions](11-m21b-decisions.md)).

## Goal

Every question an agent asks the operator in the terminal (the
AskUserQuestion dialog) is also a decision on the board, and the board
keeps the operator's answer. Any agent that uses the board follows the
same rules, taught by one kanban skill that ships with the mod.

1. TL-241: before the dialog shows, each question becomes an open decision
   on the ticket the session works on, or on an Inbox ticket.
2. TL-242: when the operator answers in the terminal, the answer is recorded
   on that decision, decided by the operator.
3. TL-275: a `kanban` skill tells an agent how to use the board: find or
   create its ticket, the stage rules, comments with commits and reviews,
   decisions, search, and the limits.
4. TL-243 (deferred by the operator on 01/12/2026, not in this plan): answer
   from the board as well as the terminal. A hook cannot close an open
   terminal dialog, so it needs a spike first. Nothing in this design blocks
   it: the hook holds each question's decision ID while the dialog is open.

## Done when

- `claude plugin validate`, `tsc -p` and `claude plugin test` pass on the
  plugin folder; the tests feed recorded AskUserQuestion payloads.
- With the board stopped or hung, the dialog opens with no delay, and the
  answer reaches the model at most 2 s later than without the mod.
- The contract check (item 12) passes against a scratch server on its own
  port: every request the mod builds from the recorded payloads is accepted.
- The skill's eval cases pass with the skill and show a difference without
  it, and the operator has reviewed the outputs in the eval viewer.
- The gate (see Decided) has passed until a round finds nothing new.
  TL-240 is resolved only after the operator signs it off.
- The operator installs the plugin (the agent does not: it changes the
  operator's settings). After that, one real question in a session shows
  on the board and its answer is recorded.

## Findings

All from the plugin-authoring skill of this build (2.1.332): its
`reference.md` and `types/claude-code.d.ts` (cited by line), and from the
operator's own transcripts in `~/.claude/projects/*/*.jsonl`.

### One `tool.call` hook is both "PreToolUse" and "PostToolUse"

- A mod hooks a tool with `on('tool.call', { tool: 'AskUserQuestion' },
  ($, e, next) => …)`. Code before `next(e)` runs before the tool (the
  dialog); `await next(e)` runs the tool and resolves to its result
  (`ToolCallResult`, types line 18660). So one hook, with one closure, sees
  the questions, then the answers. No state is needed to join the two
  halves.
- `e` is the tool's input spread beside `tool`, `tool_use_id` and
  `agentId` (`ToolCallInput`, line 18620): `e.questions`.
- The settings hooks (`PreToolUse`, `PostToolUse`) are also reachable as
  `classic.*` events, but the brief forbids editing settings, and a mod
  needs none of them.

### The payloads (input types line 23739, result line 28195; recorded)

Input: `questions` (1 to 4), each `{ question, header (12 chars),
options: [{ label, description, preview? }] (2 to 4), multiSelect }`.

Result, when answered: `result` is the tool's record, `{ questions,
answers, annotations, response?, afkTimeoutMs?, followUp? }`. `answers`
maps the question text to the answer string; a multi-select answer is the
labels joined with ", "; an "Other" answer is the typed text. Rejected:
`isError: true` and `result` "User rejected tool use". The output type also
allows `kind: "text" | "number"` questions with no options.

The tool's own description says: "If you recommend a specific option, make
that the first option in the list and add "(Recommended)" at the end of the
label."

Recorded: 3,379 answered or rejected calls in the operator's transcripts
(script in the planning session's scratchpad, not committed):

| What | Count |
|---|---|
| Calls with 2 or more questions | 13 |
| Rejected in the terminal (`is_error`) | 121 (3.6 %) |
| "Other" answers (text not a label) | 656 (19 %) |
| Multi-select questions | 25 |
| Questions with notes (`annotations`) | 22 |
| Questions with no "(Recommended)" label | 85 |
| "(Recommended)" not on the first option | 6 |
| Questions over 500 characters (the board's limit) | 83 of 3,420 (p50 211, p99 578, max 891) |
| Option descriptions over 200 characters (the board's cost limit) | 2,916 of 9,124 (32 %) |
| Descriptions with a "Cost:" part | 1,368; the part fits 200 in 1,361 |
| Labels over 100 characters | 0 |
| Options with no description | 0 |

An example (a teams-api session), answered with a label:

```
input:  { questions: [{ question: "Should the M6 MCP server include a `send` tool? …",
          header: "Send tool", multiSelect: false,
          options: [{ label: "Read-only for M6 (Recommended)", description: "… Cost: agents must ask …" },
                    { label: "Include send", description: "…" }, …] }] }
result: { questions: […], answers: { "Should the M6 MCP server …": "Include send" }, annotations: {} }
```

### The board's side (M21b, design sections 6 to 8)

- Ask: `POST /api/tickets/{id}/decisions` `{ question, options: [{ label,
  cost, recommended }], askedBy }`, `201` and the `Decision`.
- The operator's answer: `PUT /api/decisions/{id}/answer` `{ answer: {
  option: n } | { other: "text" } }`, `200`, decided by the operator. There
  is no note on this route.
- Limits: question 500, label 100, cost 200 (not blank), "Other" 2,000,
  `askedBy` 32 (name rules), 2 to 6 options, exactly one recommended, no
  two labels the same.
- Access: Host must be `127.0.0.1:<port>` or `localhost:<port>`; an Origin,
  if sent, must be the server's own; `POST` and `PUT` need
  `Content-Type: application/json`. The mod sends no Origin.
- No ticket named Inbox exists yet (searched 01/12/2026).

### Network, time and failure

- `$.http.fetch(url, { method, headers, body })` goes through the host and
  resolves `{ status, ok, headers, text }` (line 4570). It has no timeout
  and cannot be aborted.
- A `$` call does not count against the hook's budget; `$.clock.sleep`
  does (line 7146). On `tool.call` the budget is 20 minutes of the hook's
  own time, so a short race against `$.clock.sleep` is safe.
- A hook that throws is skipped and the chain goes on without it
  (reference.md, "Developing one"), so a failing mod cannot block the
  dialog; it may only lose the mirror.
- A hook may add `context` to the result: text the model reads after the
  tool's result and the operator never sees (line 18700).

### Which ticket the session works on

- `$.state` keeps a session's values across a hot reload; `$.store` keeps
  values across sessions (line 4451).
- The kanban MCP tool `move_ticket` takes `{ id, column, index? }` and
  gives the ticket after the change, with its `parent`. A mod hook on
  `tool.call` for `mcp__kanban__move_ticket` sees both.
- The operator's rule (memory: board-is-source-of-truth) is that an agent
  moves its ticket to In progress before any work, its milestone parent
  too. So the last ticket the session moved to In progress is the ticket
  it works on.
- The branch name does not help here: the kanban repo works on `main`.
- There is no session name in the API; `$.session.id()` gives the
  transcript's ID.

### Tests

- `claude plugin test <folder>` runs the plugin's `*.test.ts` against the
  engine. A test calls `$.tool.call({ tool: 'AskUserQuestion', … })`, and
  its own `tool.call` hook stands for the engine beneath the plugin, so it
  answers with a recorded result. Nothing sits beneath `http.fetch`, so a
  test hook on `http.fetch` is the fake board: it records each request and
  answers, refuses or never answers. The clock is mocked, so a timeout is
  tested by moving the clock.
- A plugin carries skills in its own `skills/` folder, and they load with
  it.

## The design

One plugin, `kanban`, holds the mod and the skill (where it lives is real
decision 1):

```
<plugin>/
  .claude-plugin/plugin.json   name, version, userConfig: boardUrl, inboxTicket
  hooks/hooks.json             { "modules": ["./register.ts"] }
  hooks/register.ts            the two tool.call hooks
  hooks/decision.ts            pure functions: no $
  hooks/board.ts               boardFetch (one request) and withinTime (a time limit)
  hooks/session-ticket.ts      the session's ticket after a move
  hooks/fixtures.ts            the recorded payloads
  hooks/*.test.ts              tests
  types/index.d.ts             PluginState: kanban.sessionTicket
  skills/kanban/SKILL.md       the skill
  skills/kanban/evals/         its eval cases
  checks/contract.ts           item 12, against a scratch server
  README.md                    install and options
```

**Options** (`userConfig`): `boardUrl`, default `http://127.0.0.1:4180`;
`inboxTicket`, a ticket ID, empty by default. The kanban MCP server's name
is `kanban`, as design section 7 connects it.

**The session's ticket** (real decision 3): a hook on `tool.call` for
`mcp__kanban__move_ticket`, in the main thread only (no `agentId`), after
`next(e)`, when the move was not refused:

- a move to `in_progress` makes that ticket the session's ticket, unless it
  is the parent of the current one (a milestone moved after its item);
- a move of the session's ticket to any other column hands over to its
  parent (the milestone's gate asks there, not on the Inbox); a top-level
  ticket clears it (decided 01/12/2026 from item 7's review).

It is kept in `$.state` (`kanban.sessionTicket`, `{ id, parent } | null`).

**The AskUserQuestion hook:**

1. Read the ticket: the session's, else `inboxTicket`, else none (then
   nothing is mirrored, and one debug line says why).
2. For each question that has options, build the ask (`toAsk`) and start
   `POST /decisions` for it. Do not wait: call `next(e)` at once, so the
   dialog never waits for the board. A `not_found` ticket (removed since)
   is tried once more on the Inbox.
3. When `next(e)` resolves: if the result is an error (rejected), or the
   dialog closed itself (`afkTimeoutMs`) or asked for a follow-up
   (`followUp`), record nothing; the decisions stay open.
4. Else, for each question with an answer, build it (`toAnswer`) and send
   `PUT /answer` once its ask has given the decision's ID.
5. Steps 4's waits share one limit of 2 s from the answer. What has not
   finished by then is dropped (a dropped ask may still land as an open
   decision; the operator can answer it on the board).
6. Return the result with one `context` line for the model, such as
   "Board: D-41 on TL-242 answered; D-42 on TL-242 left open." When the
   operator answered and an answer is not on the board, the line ends
   "Record the answers that are not on the board with record_decision."
   The skill tells the agent what the line means, so it does not record
   the same decision twice. An ask that lands after the 2 s sends no
   answer, so the board matches the line.
7. On any failure, one `$.ui.log` line to the debug log, never to the
   operator's transcript.

**`toAsk(question, askedBy)`** gives the ask body, or null to skip:

- skip a question with no options (`kind` "text" or "number");
- `question`: the text, cut to 500 characters with "…" at the end;
- `options`: each label without its "(Recommended)" ending (cut to 100),
  `cost` by real decision 2, and `recommended` on the first label that
  ends in "(Recommended)", else on the first option;
- `askedBy`: `claude-` and the first 8 characters of the session's ID.

**`toAnswer(question, answers)`** gives `{ option: n }` when the answer is
one label exactly, `{ other: text }` (cut to 2,000) for any other text,
multi-select answers included, and "none" when the question has no answer.
Notes from `annotations` are not sent (the route has no note).

**The skill** (`skills/kanban/SKILL.md`, under 200 lines, the board's own
words, no ZSS content). Its rules come from the operator's memory files
(board-is-source-of-truth, keep-workers-moving, grab-next-ticket,
decide-when-confident, resolve-after-sign-off, kill-own-pids-only) and
`kanban/CLAUDE.md`, made general:

- Every piece of work is a ticket. Search first (`search_tickets`); else
  `create_ticket` under the parent it belongs to. Names: 32 characters.
- Columns: Backlog holds ideas not approved, or deferred; To do holds
  approved work waiting its turn; In progress holds only what is worked on
  now (one item per agent, plus its milestone parent); Done holds what is
  committed. A parent is In progress only while one of its items is: move
  both back to To do when work pauses, with a comment saying why.
- Move the ticket to In progress before the work starts (this also tells
  the mod which ticket the session works on).
- At each commit: a comment with the commit, its review results and what
  was deferred; then Done.
- Plans: big work gets a plan on its ticket and the operator's approval
  before code; approval does not carry over to the next milestone.
- Decisions: decide and record (`record_decision`, with a note) when the
  answer is clear; ask only real decisions (scope, behaviour the operator
  would notice, a real trade-off). Ask in the terminal with AskUserQuestion,
  recommended option first with "(Recommended)" and a "Cost:" part in each
  description; the mod mirrors it. A "Board: …" line after the answer means
  it is recorded; without it, record it yourself. Use `ask_decision` only
  when the operator is not at the terminal.
- Reads: `get_level`, `list_column` (100 a page), `list_comments`,
  `list_decisions` (20 a page), `get_decision`.
- Limits: name 32; question 500; label 100; cost 200; "Other" and note
  2,000; 2 to 6 options, exactly one recommended; search 3 to 100
  characters, at most 50 results.
- Never write to the board from test or check scripts; use a scratch
  server on its own port, and stop only its PID.
- Resolve a milestone only after the operator signs it off.

## Plan

Tests come first (the `tdd` skill). Each item gets its reviews in separate
subagents (see Decided), its findings applied, its own commit (`TL-240.1:
…`) on branch `tl240` in the worktree `kanban-worktrees/tl240` (the
operator's word on 01/12/2026: not merged to `main`), and its results under
"Record" below and on its sub-ticket. Never push. The agent writes the
plugin in the kanban repo, not in the session's mods folder, so nothing
loads in a session until the operator installs it.

Items 1 and 2 were swapped at the start (01/12/2026): the fixtures' test
runs under `claude plugin test`, which needs the skeleton first. The
fixtures are one module, `hooks/fixtures.ts`, not a folder of JSON files:
a plugin's tests run with no file system and import only code files.

Mod, TL-241 (mirror):

- [x] 1. **Skeleton.** `plugin.json` with the two options,
  `hooks/hooks.json`, an empty `register`, `types/index.d.ts` with
  `kanban.sessionTicket`, a `tsconfig.json`. Check: `claude plugin
  validate` and `tsc -p` pass.
- [x] 2. **Recorded payloads.** `hooks/fixtures.ts`: eight input and result
  pairs taken from the operator's transcripts, with every text replaced by
  neutral text (no ZSS content) and the shapes kept: a label answer; the
  "(Recommended)" answer; an "Other" answer; a multi-select answer; a
  rejected call; two questions in one call; a question over 500
  characters with descriptions over 200, one with a "Cost:" part; one with
  no "(Recommended)" label. A ninth, marked as made from the types, has a
  `kind: "text"` question. Test: each file parses into the input and
  result types (tsc, through the `Recorded` type), and the answers and the
  long texts are what the tests after it need.
- [x] 3. **`toAsk`, question and options.** Tests from the fixtures: the
  texts kept; a question cut at 500 with "…"; a label cut at 100; skip for
  no options.
- [x] 4. **`toAsk`, the recommended option.** Tests: the "(Recommended)"
  label; none marked gives the first; marked on a later option.
- [x] 5. **`toAsk`, the cost** (as real decision 2 settles). Tests: a
  short description whole; a long one with a "Cost:" part; a long one
  without.
- [x] 6. **`boardFetch` and `withinTime`.** One request with the JSON
  headers: gives `done` with the parsed body, `refused` with the code, or
  `failed` with a reason. The time limit is its own function,
  `withinTime`, as the hook waits once for several requests (item 11), not
  once for each. Tests (fake fetch and sleep): `201`; `404`, `409` and
  `422` with a code; `404` and `422` without one; `400`; a `2xx` answer
  that is not JSON; a thrown fetch (board down); the work or the time,
  whichever ends first. The hung board at 2 s is tested with the hook
  (item 11).
- [x] 7. **`ticketAfterMove` and `movedTicket`.** Tests: a move to
  `in_progress` sets it; the current ticket's parent does not replace it;
  the current ticket moved out of In progress hands over to its parent, or
  clears it at the top level; `movedTicket` reads the ticket from the MCP
  result text and gives null for anything else. The refused and subagent
  moves are item 8's tests.
- [x] 8. **The move hook.** `tool.call` on `mcp__kanban__move_ticket`
  writes `$.state`. Test through `$.tool.call` with a recorded MCP
  result.
- [x] 9. **The ask half of the AskUserQuestion hook.** Tests: one `POST`
  for each question with options, on the session's ticket; on
  `inboxTicket` when there is none; none and one debug line when neither
  is set; `not_found` tried once on the Inbox; the dialog (the test's hook
  beneath) runs before any fake answer arrives, and still runs when the
  fake board never answers.

Mod, TL-242 (record):

- [x] 10. **`toAnswer`.** Tests from the fixtures: a label gives its
  index (a "(Recommended)" label too); "Other" text; a multi-select answer
  as `other`; a question with no answer gives none.
- [x] 11. **The record half.** Tests: one `PUT` for each answered question
  with its decision's ID; a rejected call, `afkTimeoutMs` and `followUp`
  send none; the board down or hung: the result is the tool's result,
  given back at most 2 s (mocked clock) after the answer, with the "not
  reached" context line; the "Board: …" context line names each decision.
- [x] 12. **Contract check.** `checks/contract.mjs` (plain JavaScript run
  by Node, which strips the types of the `.ts` modules it imports; tsc here
  has no Node types): it refuses port 4180 and a port that already
  answers, starts a scratch kanban server on its own port and a temporary
  file (and stops only that process), creates a ticket and an Inbox,
  sends every ask and answer the fixtures give through the plugin's own
  `askOnBoard` and `recordAnswer`, texts cut to each limit, and an ask on a
  missing ticket, and reads each decision back. Never the live board.
- [x] 13. **README.** What the mod does, the two options, how the
  operator installs it (real decision 1) and how to check it, and that
  answering from the board is TL-243.

Skill, TL-275 (the `skill-creator` steps):

- [x] 14. **Eval cases first.** Three case folders in
  `skills/kanban/evals/` in the skill-creator's format, with graders:
  start work on a request (finds or creates the ticket under the right
  parent, name under 32 characters, moves it and its parent to In
  progress); finish an item (comment with commit and reviews, Done, the
  parent back to To do when nothing else is in progress); a choice to
  make (records a clear one with `record_decision` and a note; asks a real
  one with AskUserQuestion, recommended first, "Cost:" in each
  description).
- [x] 15. **SKILL.md.** The draft from "The skill" above, with a "pushy"
  description that names the board, tickets, columns and decisions.
- [x] 16. **Runs.** Each case with and without the skill, through
  `claude -p --strict-mcp-config` with the kanban MCP pointed at a scratch
  server (never 4180), outputs and the scratch board's state saved in a
  workspace outside both repos; graded, benchmarked, and shown to the
  operator in the eval viewer. Iterate on the operator's feedback.

Close:

- [x] 17. **The gate.** `mr-review` and a `WEB_STYLE.md` pass (its
  TypeScript rules) over items 1 to 13, and `mr-review` over the skill,
  each in its own subagent, until a round finds nothing new;
  `claude plugin validate`, `tsc -p` and `claude plugin test` pass, and
  item 12 again. Then report "gate passed" and wait for the operator's
  sign-off and install.

## Record

- **1. Skeleton.** mr-review: pass, with two should-fix findings (applied:
  the item's files staged by name, as later items' files sat in the same
  folder; the `.gitignore` comment now says where the engine's types come
  from in a clean checkout) and three nits (applied: `exactOptionalPropertyTypes`,
  `noImplicitOverride` and `noFallthroughCasesInSwitch`, as `web/` has; what
  `null` means in the state contract; no example ID that looks like a real
  ticket in the option's text). Deferred by it: the module line in
  `kanban/CLAUDE.md` (standing approval; at item 13) and a changelog (no
  plan item; the operator's call, not raised). WEB_STYLE.md and code-style:
  one finding (applied: `skipLibCheck` removed, as it hid errors in the
  plugin's own `types/index.d.ts`; tsc passes without it) and two nits
  (the empty Inbox option becomes "none" once, where `register` reads it, at
  item 9; `parent: null` explained).


- **2. Recorded payloads.** mr-review: two should-fix findings, applied:
  the "Other" answer now carries core's own text for typed answers ("The
  user answered: …", 664 of 675 recorded typed answers), and the long
  question's comment gives its true length (555). Nits applied: the
  rejected text in full, as recorded; a tenth fixture, a rejection with no
  stored result (120 of 239 recorded rejections); tsc named as the parse
  check, and a test that only read back its own literal dropped.
  WEB_STYLE.md and code-style: one finding, applied: the plugin had no
  formatter settings, so `claude-plugin/.prettierrc` now holds the layout in
  use (no semicolons, single quotes, 100 columns) and Prettier runs on
  every item. Nits applied: fixture names (`textAnswer`,
  `multiSelectAnswer`); one copy of the typed answer; `!` in tests where the
  fixture guarantees the value; the second long description has no "Cost:"
  part, now tested. Also added `noUnusedLocals` and `noUnusedParameters`
  to the tsconfig, after an unused import passed tsc.

- **3. `toAsk`, question and options.** mr-review: two should-fix
  findings: the label test now checks the "…" and a label of exactly 100;
  the first-option and cost rules stay untested here, as items 4 and 5
  replace them with their own tests. Two design points, decided: two labels
  over 100 characters that share their first 99 would both cut to the same
  text and the board would refuse the ask (accepted: no recorded label is
  over 100, and the failure is logged and named in the context line); a
  blank description gives a blank cost, which the board refuses (item 5
  gives it a fallback). Nit applied: the limits take the board's names
  (`optionLabelCharsMax`, `optionCostCharsMax`, as in `web/src/lib/types.ts`).
  The long label is built in the test, as no fixture has one. WEB_STYLE.md
  and code-style: one finding (applied: a test that the text is trimmed
  before it is counted) and three nits (applied: `Question` declared once,
  in `decision.ts`; a label of exactly 100 kept; `!` in place of fallbacks
  in tests).

- **4. `toAsk`, the recommended option.** mr-review: pass, with one design
  point, decided: the label is sent without its "(Recommended)" ending, as
  the board shows its own "Recommended" mark and the ending took 14 of the
  label's 100 characters (the operator may change this; `toAnswer` compares
  the answer with the tool's own labels, so it is not affected). Nit noted:
  the match is exact and at the end, as the tool's description sets it; a
  variant falls back to the first option. WEB_STYLE.md and code-style: one
  nit, applied (the index is `recommendedAt`, not the field's name).

- **5. `toAsk`, the cost.** The text after the last "Cost:" when it is not
  blank, else the description, else "Not given." (the board refuses a blank
  cost; from item 3's review), cut to 200. mr-review: pass, three nits
  applied (the comment no longer says the "Cost:" part always fits: 7 of
  1,368 recorded parts are over 200; the comment says the agent asks by
  the operator's rules; the cut test checks the text's start). WEB_STYLE.md
  and code-style: two nits applied ("Not given." is a named constant; both
  returns trimmed).

- **6. `boardFetch` and `withinTime`.** mr-review: two should-fix findings,
  applied: tests for a refusal status without a code and for a `409`; the
  plan now says the limit is `withinTime` and the hung-board test is item
  11's. Nits applied: `JSON.stringify` outside the `try`, so a body that
  cannot be encoded is not reported as "not reached"; one wording for
  failed answers ("answered 200 with a body that is not JSON").
  WEB_STYLE.md and code-style: one finding, the same deviation (kept, as
  above: one limit for several requests cannot live inside one request);
  one test gap, applied (a `404` without a code); nits applied (`body` is a
  `JsonValue`; no design section number in a comment; `withinTime` after
  `boardFetch`; a comment that a `400` is the plugin's fault and is
  `failed` on purpose). Also exports `parsedJson`, which item 7 reuses.

- **7. `ticketAfterMove` and `movedTicket`.** mr-review: pass, with one
  design point, decided: when the session's ticket leaves In progress, its
  parent becomes the session's ticket instead of none, so a milestone
  gate's questions go to the milestone, not the Inbox (the operator may
  change this; it refines real decision 3). Nits: a grandparent moved
  after an item replaces it (noted, not changed: agents move one parent);
  the JSON parse reuses `parsedJson` from `board.ts`; the comment calls
  the rule the operator's. WEB_STYLE.md and code-style: four nits applied
  (`Moved` built on `SessionTicket`; `movedFrom` renamed `movedTicket`; the
  test's ticket named `sessionTicket`; tests for JSON that is not an object
  and for a ticket with no `parent`).

- **8. The move hook.** mr-review: one should-fix finding, applied: a test
  of two moves through the hook (the item done hands over to its parent),
  so the hook is shown to read the value it holds. Nits applied: the
  refused-move test gives a ticket's JSON as its text, so only the guard
  stops the write; a denied call is tested; moves sent in one message may
  run at once, so the write now uses `ifVersion` and reads again when
  another move wrote first (up to 3 tries; tested); the subagent check
  comes before `next(e)`. Validate lists the hook as "gating hook without
  .catch": a fact, as it refuses nothing; a failed state write leaves the
  tool's result as it was (checked by the reviewer). WEB_STYLE.md and
  code-style: five nits, applied (one guard for each refusal; no `''` for a
  missing text; the test's helper named `host`; the whole result compared).

- **10. `toAnswer`** (committed before item 9, as it touches only
  `decision.ts`). mr-review: pass, one nit applied: a multi-select answer of
  one label is that option, now tested (the Decided line means answers of
  several labels). WEB_STYLE.md and code-style: two findings applied (a
  test at exactly 2,000 characters; the test helper's error says "not
  answered"), three nits applied (the cut asserted with `toEqual`; why the
  answer is read with `getOwnPropertyDescriptor`; a clearer doc comment).

- **9. The ask half.** `askOnBoard` in `hooks/mirror.ts`; the hook in
  `register.ts`. mr-review: one design point, decided (see Decided: a call
  refused before the dialog leaves its decisions open); findings applied:
  braces round a two-line `if`; the null for a question without options
  is explained (it keeps each ask in line with its question, which item 11
  needs, so the list is not flattened); the two-question test compares the
  URLs and bodies. Nits applied: one guard for the time-out; the log loop
  inline; tests that the session's ticket wins over the Inbox and that a
  slash at the end of the board URL is dropped (it gave `//api`). Left to
  item 11: failures that settled before a time-out are logged too.
  WEB_STYLE.md and code-style: one test gap, applied (no second ask when
  the gone ticket is the Inbox, or when there is no Inbox); nits applied as
  above, and the test counts every request; two nits kept for consistency
  with `boardFetch` (three string parameters; a local `fetch`).

- **11. The record half.** `outcomeOfAsk`, `recordAnswer` and `boardLine`
  in `hooks/mirror.ts`. mr-review: two should-fix findings, applied: an ask
  that lands after the 2 s no longer sends its answer (the line already
  said it was not on the board; tested on the mocked clock); the "record
  it yourself" advice is given only when the operator answered (a rejected
  dialog, or no ticket with a rejected or option-less call, asks for
  nothing). One design point, decided: an answer the board refused leaves
  its decision open, and the agent records the answer as a new decision
  (no MCP tool answers an existing one; the skill says to name the open
  one in the note). Nits applied: the skill's wording matches the line
  (item 15); tests for one question answered beside one left blank, a
  rejected dialog with the board down, and a late ask. WEB_STYLE.md and
  code-style: four nits applied (the asked variant reused with `Extract`;
  every "Board:" text in `mirror.ts`; each question kept with its ask, so
  no index lookup; the wait's value is not bent to a type). One point from
  it, applied: an answer sent but not confirmed in time is named
  "answered but not confirmed (check it with get_decision)", so the agent
  does not record a second decision the board may already hold.
  `claude plugin validate` warns (TS5097) on the `.ts` import extensions:
  kept, as the Node contract check needs them and tsc allows them.

- **12. Contract check.** Passes against the server built from this
  branch; a mutation (the cost limit raised to 201) makes it fail with
  `too_long`. mr-review: two should-fix findings, applied: the answer goes
  through the plugin's own `recordAnswer` and the decision is read back
  with `GET /api/decisions/{id}`; a server that exits at start (port
  taken) is an error, and a port that already answers is refused before
  the start, so the check never writes to another board (tested with a
  dummy listener). Nit: status codes are not checked exactly; `done` (any
  2xx with the decision) is what the plugin relies on. WEB_STYLE.md and
  code-style: three findings, the same two plus the cleanup (the exit and
  error listeners set at the spawn); nits applied (no unused returns; full
  sentences in comments; the server's errors shown; the port compared as a
  number).

- **14. Eval cases.** Three cases (`start-work-on-a-request`,
  `finish-an-item`, `decide-or-ask`), each with the board it starts from
  in `files/board.json`. mr-review: four should-fix findings, applied or
  recorded: the AskUserQuestion half of the choice case cannot run, as a
  `claude -p` run has no one to answer the dialog, so the case tests
  `ask_decision` with the operator away, and the hook's line is tested in
  the plugin's own tests; the prompts no longer give the answer away
  (no "standard", no "the operator has not said", no ticket ID for the
  parent, no "you start on it now"); grader files have short names that
  say what they prove. Nits: the README says how a runner seeds the board
  from `board.json` (in order, so the first is TL-1); the "searched
  first" grader reads the run's tool calls, which the grading script does.

- **13. README.** mr-review: one blocker, applied: the folder marketplace
  route needed a `marketplace.json` the folder does not have, so the
  README gives one route, `CLAUDE_CODE_PLUGIN_DIRS` with an absolute path
  (and `claude --plugin-dir` to try it in one session); `pluginConfigs`
  then applies as written. Should-fix findings applied: the tsc path from
  the plugin folder; the failure text (the result gains one line; the
  "answered but not confirmed" case). Nits applied: the Inbox move needs an
  Inbox; the eval runner is not in the repo; the install check answers the
  question and looks for the "Board:" line. Deferred: the module line in
  `kanban/CLAUDE.md` (standing approval in the operator's memory, but the
  operator's word for this work was not to change CLAUDE.md).

- **15. SKILL.md.** mr-review: three should-fix findings, applied: how to
  act on each "Board:" line (a decision "left open, its answer not
  recorded" is recorded by the agent; "left open" alone is not); the move
  to In progress also tells the plugin where questions go, so move first,
  then ask; an approved plan runs without ending the turn between items,
  and a ticket given to another agent stays In progress only while that
  agent is busy. Nits applied: the sign-off rule sits with plans; Done also
  holds finished work with nothing to commit. Every limit and page size
  was checked against `limits.zig` and the MCP tool table. A writing
  review (the operator's writing rules) found thirteen points, applied:
  one word for one thing (ticket and sub-ticket, not item or card), no
  phrasal verbs, shorter sentences, lists for the `record_decision` fields
  and the "Board:" line cases, "trail" explained, and why a name pattern
  must not stop processes.

- **16. Runs.** Each case with and without the skill, by `claude -p
  --strict-mcp-config` with the kanban MCP on a fresh scratch server on
  port 4211 for each run, the skill copied alone into the run's folder (no
  hooks), never the live board. Graded by a script against the board after
  each run and the run's tool calls; benchmark and viewer by the
  skill-creator's scripts. The runner, grader and results are in the
  session's scratchpad (`kanban-workspace/`), not in the repo.

  | Iteration | With the skill | Without | What changed after it |
  |---|---|---|---|
  | 1 | 13/15 | 14/15 | "Do not write code yet" made the skilled run put its ticket in To do: the skill now says preparing counts as starting |
  | 2 | 12/12 | 11/12 | Review of the cases: prompts no longer give the answer away; short grader names |
  | 3 | 12/12 | 11/12 | A grader for the paused ticket in `decide-or-ask` (the skill's pause rule), so all cases can tell the two apart |
  | 4 | 13/15 | 12/15 | "Next up" read as waiting work: the prompt says the work starts now, and the skill names preparing the board as starting |
  | 5 | 13/13 | 11/13 | (final) |

  In iteration 5 the skill decides `finish-an-item` (the parent goes back
  to To do) and `decide-or-ask` (the paused ticket goes to To do with a
  comment); `start-work-on-a-request` passes with and without it. One run
  per configuration, so the numbers show direction, not a rate. The
  viewer for the operator: `kanban-workspace/review-iteration-5.html` in
  the session's scratchpad; the operator has not reviewed it yet.

## Gate

Item 17. Each round: `mr-review` and a pass against `WEB_STYLE.md`'s
TypeScript rules and the `code-style` skill over all the plugin's code, and
`mr-review` and a writing pass over the skill, each in its own subagent,
until a round finds nothing new.

- **Round 1, code.** Checks: tsc, 92 tests, validate (TS5097 warnings
  only, decided), the contract check on a scratch port: all pass.
  mr-review: one should-fix, applied (the README says the board's MCP
  server must be connected as `kanban`, or the mod never sees the moves);
  nits applied (a debug line when the session ticket is not saved after 3
  tries; the contract check encodes the decision ID; a README line
  rewrapped). Style pass: three findings, applied: the session ticket's
  comments now say a parent can take over, with its own parent not known;
  one predicate (`isNotOnBoard`) for the log and the line; one
  `answersOf`, in `decision.ts`, used by the hook, the contract check and
  the tests. Nits applied: `isDecision` in one place; `chars` once, in
  `fixtures.ts`; the state key named `sessionTicketKey` and the test's
  move result `MoveResult`; `register.test.ts` renamed `move-hook.test.ts`;
  "sub-ticket", not "item"; the `board.ts` header names the JSON parse.
  Kept: one guard helper for "an object with a string field" (three small
  guards read more plainly than a shared helper; the reviewer agreed).

- **Round 1, skill.** mr-review: two should-fix findings, applied: a
  grader that the parent goes back to To do in `decide-or-ask`, and the
  case's expected outcome names the pause; `Skill` in each case's
  `allowed_tools`, so `claude plugin eval` can load the skill. Nits
  applied: the parent rules cover each ticket in the trail, not one level;
  the "is not on the board" form with nothing to record; `agent` in the
  `record_decision` fields. Writing pass: three points, applied ("the
  gate" explained; the third "Board:" case split; why the MCP tools and
  not the HTTP API).
- **Round 2, code** (on f851465). mr-review: one should-fix, applied (a
  test that a write lost three times stops at 3 and logs it); one nit
  applied (the `board.ts` header names who uses the parse). Style pass:
  the same test gap and comment; nits applied (two guards, not one `||`;
  the fixtures header names the character count).

- **Round 3, all** (on 813ed33). mr-review: pass; one nit applied (the
  note about a decision left open is part of the "record it" case, not a
  case of its own). Style and writing pass: no real findings; three nits
  applied (the test's race is one optional parameter, `{ value, reads }`;
  the fixtures header says why the tests count characters themselves; a
  skill bullet rewrapped). Checks: tsc, 93 tests, validate, the contract
  check: all pass. The skill's last eval run (iteration 6, after round 2's
  skill changes): 14/14 with the skill, 11/14 without.

- **Round 4** (on cce0e64). mr-review: pass, no findings. Style and
  writing pass: two nits. Applied: the skill's note sentence shortened
  ("If the line also names…"). Kept: the test's `race !== undefined &&`
  guard, whose first half is there only so TypeScript narrows `race`.

- **Round 5** (on df24ea6). mr-review and the writing rules: no findings.
  **Gate passed** (01/12/2026). Waiting for the operator's sign-off and
  install; TL-240 stays In progress until then.

## Decided (the operator may change any of them)

- **One `tool.call` hook, not two events.** Code before and after
  `next(e)` sees the questions and the answers in one closure, so there is
  no map from questions to decisions to keep or lose.
- **The dialog never waits.** The asks start and `next(e)` is called at
  once. The cost: in the first milliseconds the board may not yet show the
  decision. TL-243 will need the ID before the dialog; that is its spike.
- **One limit of 2 s after the answer**, only for the board's work; a
  board that is down refuses at once, so only a hung board costs the 2 s.
- **Failures go to the debug log**, not to the operator's transcript; the
  model gets one context line, so the agent can record the decision itself.
- **A rejected or self-closed dialog leaves its decisions open.** The
  operator did not choose, so the board shows that a choice is still
  needed (121 of 3,379 calls were rejected). The operator answers or
  removes them on the board.
- **One decision for each question**, also when a call holds several.
- **A call refused before the dialog (a deny rule, a hook, a mode with no
  one to ask) still leaves its decisions open** (from item 9's review). The
  hook runs before the permission check, and the board has no route that
  removes a decision; such refusals of AskUserQuestion are rare, and the
  operator can answer or ignore the decision. So the skill's eval runs
  under `claude -p` do not load the plugin (they copy the skill alone).
- **Multi-select answers of several labels, and "Other" answers, are
  `other` text**; the board has no
  multi-choice answer, and its text keeps the labels.
- **Notes (`annotations`) are not sent**: the answer route has no note, and
  22 of 3,379 calls had one.
- **`askedBy` is `claude-` and 8 characters of the session's ID**: there is
  no session name in the API, and the ID finds the transcript.
- **The Inbox is an option, not made by the mod.** After install the
  operator (or the agent, on the operator's word) creates a top-level
  ticket "Inbox" and sets `inboxTicket`. The mod never creates tickets.
- **Text cut with "…"** where a limit is passed; the whole text stays in
  the transcript.
- **The HTTP API, not MCP.** The mod is code, and the routes give the
  same operations with simpler requests.
- **No ZSS content.** The fixtures are rewritten; the skill speaks only of
  the board. Project rules (TL-2 as the parent, deploys to 4180, the Zig
  gates) stay in the projects' own CLAUDE.md and memory.
- **The gate for TypeScript outside `web/`** is `mr-review` and
  `WEB_STYLE.md`'s TypeScript rules: it is the repo's only TypeScript
  guide.
- **Commits** go on branch `tl240` in the worktree `kanban-worktrees/tl240`
  (not merged to `main`), named by item (`TL-240.n`); each sub-ticket moves
  to In progress and Done as its items run.

## Real decisions for the operator

1. **Where the mod and the skill live.**
   Recommended: one plugin in the kanban repo, `kanban/claude-plugin/`,
   with the skill in its `skills/kanban/`.
   - Why: the mod calls the board's HTTP API and the skill teaches its MCP
     tools and limits, so both change with the board in one repo, and a
     contract change shows in the same commit. One install gives every
     session the mod and the skill, also sessions in other repos that use
     the board. The mod and the skill cannot drift, which TL-275 asks for.
     Both are board-only, so the kanban repo stays free of ZSS content.
   - Cost: the operator installs it once, user-wide: either
     `CLAUDE_CODE_PLUGIN_DIRS` in the `env` of `~/.claude/settings.json`
     (through nix), or `claude plugin marketplace add` of the folder and
     `/plugin install` (a folder marketplace reads the folder itself, so
     `/reload-plugins` takes edits). The skill's name is then
     `kanban:kanban`.
   - `kanban/.claude/skills/kanban/` (a project skill): loads only in
     sessions started in `kanban/`; the coordinating sessions start in
     `ticket-lifetime/`, so they would not see it.
   - `ticket-lifetime/.claude/skills/kanban/` and a mod there: loads only
     under `ticket-lifetime/`, which holds ZSS content; agents in other
     repos that use the board would not get it.
   - `~/.claude/` only: not in version control, which TL-275 rules out.
2. **How an option's long description fits the board's 200-character
   cost.** 32 % of the recorded descriptions are longer.
   Recommended: the text after "Cost:" when the description has one (it
   fits in 1,361 of 1,368), else the description cut to 200 with "…".
   - Why: the board's field is the option's cost, and the operator's
     questions already write it as "Cost: …". No server change.
   - Cut every description to 200: simpler, but for the descriptions with
     a "Cost:" part it cuts off the cost, the part the field is for.
   - Raise the board's limits (cost and question): a server, web and
     contract change outside this ticket; the decision cards grow.
3. **How the mod knows the session's ticket.**
   Recommended: the last ticket the session's main thread moved to In
   progress with `move_ticket`, a move of its parent ignored, cleared when
   it leaves In progress; else the Inbox.
   - Why: agents already move their ticket to In progress before work (the
     operator's rule), so it needs no new step and cannot be forgotten
     apart from that rule.
   - Cost: a session that works without moving a ticket (or before moving
     it) asks on the Inbox; a session that moves several items at once
     asks on the last one.
   - A mod command or tool the agent calls to name its ticket: exact, but
     one more step that agents forget, and the skill must teach it.
   - The branch name (`feature/TL-n-…`): the kanban repo works on `main`,
     so it would rarely give a ticket.
