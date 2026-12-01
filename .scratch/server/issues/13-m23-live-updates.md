# M23: live updates

Type: task
Labels: wayfinder:task
Mode: HITL
Status: resolved. Plan approved by the operator on 26/11/2026, with the lean scope (items 1 to 5, web only) and the points under "Decided". Items 1 to 5 done. The operator signed it off on 01/12/2026, with the deep case of the 200 ms check under load carried by TL-272.
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: TL-210 (under TL-2), with items M23.1 to M23.5 as TL-211 to TL-215.
Blocked by: none for the plan. The code items wait for the M22 and M22a items named under "Seams".

Called M22 in `server/MILESTONES.md` and design section 10 until M22.9
renamed it (numbering approved 26/11/2026).

## Goal

A change made anywhere (another browser, an agent through MCP) shows on every
open page soon enough that the operator never has to reload, and keeps
showing when the page cannot hold an event stream.

The design (section 5) planned five parts. The operator decided on 24/11/2026
that M21's bench sets the scope: M19's `changed` and a re-read may be enough.
This plan takes the parts that the numbers show the operator needs, and
leaves out the ones that buy nothing the operator would see.

## What M21 measured, and what each part buys

Measured on the full-size board under the load mix (10 clients, 60 s; design
section 4, "Measured (M21, 26/11/2026)"):

- SSE delivery p99: 0.06 ms.
- Re-read of a page after a change, p99: 5.81 ms. The bench's `Rereader`
  reads the top level, three next pages of one column one after another, and
  TL-1's comment page: an upper bound on a normal page's re-read.
- So a change reaches another page in about 6 ms plus the page's render,
  against a target of 200 ms: about 33 times under it. The rare stalls of 10
  to 58 ms (TL-166, M22) still leave it more than 100 ms under.

Each part of the design's section 5, against those numbers:

| Part | What it buys the operator | What it costs | In M23 |
|---|---|---|---|
| Event kinds (`ticket`, `moved`, `ticketRemoved`, `comment`, `commentRemoved`) applied in the page | Nothing seen: a change already shows in about 6 ms. It would save server reads (one request per loaded page per change), but the bench meets every read target with that load included. | A JSON writer for each kind; kinds the design does not list yet (decisions, M21b; colour, M22a); events for up to 32 ancestors, as progress (M21a) and comment totals roll up; texts over the pool's 512-byte one-send rule (a comment is up to 2,000 characters); the page's own copy of the roll-up rules, which can drift from the server's. | No |
| `rank` placement in the page | Only with event kinds. | As above. | No |
| Event buffer (last 1,024) and `Last-Event-ID` | Only with event kinds: with `changed`, every reconnect re-reads the level, so no event can be missed. | Up to about 8 MiB for 1,024 comment events, out of the 24 MiB the memory budget has spare. | No |
| `reload` after a gap, after a restart or a re-key | Only with event kinds: a re-read after each reconnect already does what `reload` would. A re-key is already handled: the re-read takes new cursors. | A start-up number in each ID, a gap check. | No |
| Polling fallback | A page that cannot hold a stream still shows changes, within 10 s. Today the page tries a new stream every 3 s, but reads nothing until one opens: with 64 streams open (many board tabs), or after a proxy's 502 during a restart, it shows no change until a stream opens. | One timer in `watch`, a few tests. | Yes |
| Proof of 200 ms in real browsers | The target is checked where the operator sees it, with a column scrolled deep (the re-read grows with each loaded page). | One timed check in `live-real.mjs`. | Yes |

The deep-scroll case is the one place the re-read grows: a column scrolled
to 20 pages re-reads 20 pages one after another. On the one-level board a next
page took 0.61 ms at p99, so about 12 ms for 20 pages (inferred, not
measured). Item 3 measures it.

## Done when

- Tests cover each event and each gap case in the table below (`npm test`,
  `zig build test`). Each case names its test; new tests are marked "M23".
- In Chromium and Zen, a change from the HTTP API and from MCP shows on an
  open page within 200 ms, at the top level, on a ticket's own level and with
  a column scrolled 20 pages (`.scratch/web/checks/live-real.mjs`, item 3).
- `npm run check` and `npm test` pass; `zig build test` passes (no server code
  changes in this plan).
- Design section 5 says what was built and what was left out, and why.
- The gate is passed: the web gate (`mr-review` and `WEB_STYLE.md`, each in a
  separate subagent) until a round finds nothing new. M23 is resolved only
  after the operator signs it off.

### The events and gaps, and their tests

| Case | Test |
|---|---|
| A committed change from a route sends `changed` | `test_tcp.zig`: "an event stream gets an event after a change from another connection" |
| A change from MCP sends `changed` (same `api.operations` path) | `events.test.ts`: "hears a change an agent made through MCP within a second" (M23.2) |
| A refused change sends nothing | `operations.zig`: "a refused change counts nothing", "a refused decision change counts nothing" |
| A burst of changes comes as one event, newest ID | `Streams.zig`: "a burst of changes ends at the newest ID" |
| A stream gets only changes after it joined | `Streams.zig`: "a joining stream gets the changes after it joined, and only those" |
| The page re-reads on `changed` | `http-api.test.ts`: "calls back, with nothing, on each changed event" |
| Gap: a change before the stream joined or while it was away | `http-api.test.ts`: "calls back when the stream opens, the first time and on each reconnect" |
| Gap: the browser gives the stream up (a 503, a proxy's 502) | `http-api.test.ts`: "opens a new stream 3 s after the browser gives one up for good" |
| Gap: no stream for a long time (65th page) | `http-api.test.ts`: "calls back every 10 s while the browser has given the stream up" (M23.1) |
| Gap: the server restarted | `events.test.ts`: "hears of the server again after it restarts" |
| Gap: the server restarted on a new build | `http-api.test.ts`: "says when the served build is not the one the page runs" |
| Gap: a full pool | `test_tcp.zig`: "the 65th stream gets 503 until a slot is free" |
| Gap: a re-key between two pages | The re-read takes new cursors; `store` paging tests (M14) cover the cursor across a re-key |

## Seams

- **M22 (work-server: stalls, write size, stop).** M23 changes no server
  code, so it touches none of M22's files (`Server.zig`, the checkpointer, the
  bench, a migration). Two links:
  - The stalls (TL-166) delay a change's event by up to 58 ms today. M23's
    200 ms check runs on whatever server is on main when item 3 runs.
  - Docs: M22.9 edits design sections 4 and 10 and `server/MILESTONES.md`,
    and renames live updates to M23 there. M23.4 edits the same files, so it
    comes after M22.9 is on main.
- **M22a (work-decisions server, work-web web: search, colours).**
  - `http-api.ts` and `http-api.test.ts`: M22a.17 (colour half) adds
    `setColour` there. M23.1 changes `watch` in the same files, so it starts
    after M22a.17 is on main.
  - The colour change sends `changed`, as every change does (M22a's seams).
    M23 keeps `changed`, so M22a.25's check ("a second window sees the colour
    through `changed`") stays true.
  - `.scratch/web/checks/`: M22a.25 adds `search.mjs`. M23.3 extends
    `live-real.mjs`, not a new file, and uses `browser.mjs` and `guard.mjs`
    as every check does. If M22a.25 moves helpers (such as `call` or the MCP
    call) into a shared file, M23.3 uses that file.
  - Docs: M22a.12 (design sections 4, 6, 7, `server/MILESTONES.md`) and
    M22a.26 (`web/MILESTONES.md`): M23.4 comes after both.
- **Header buttons (work-web, `fix-header-buttons`).** `PageHeader` only; M23
  does not touch it.
- **One component per job.** The polling lives in `watch`, the one place
  that follows the stream; the page's read stays `requestRead`, with its
  one-under-way, one-queued rule. No second re-read path.

## Plan

Each item gets the web reviews (`mr-review` and `WEB_STYLE.md`, each in a
separate subagent), its findings applied and its own commit (`M23.1: …`).
Tests come first (the `tdd` skill).

- [x] 1. **Polling while the stream is given up.** `watch` in
  `http-api.ts`: when the browser gives a stream up for good, it calls back
  every 10 s (`pollDelayMilliseconds`, beside `reopenDelayMilliseconds`) until
  a stream opens or watching stops. The 3 s reopen stays as it is. Tests
  (fake timers): a call back at 10 s and at 20 s while given up; none after a
  stream opens; none after watching stops; a stream the browser is
  reconnecting to itself (`streamConnecting`) gets no polling.
- [x] 2. **The MCP event case.** In `events.test.ts`, against the real
  binary: a change made through `/mcp` calls the page back within a second.
  Closes the one row of the table with no test of its own.
- [x] 3. **The 200 ms check.** `live-real.mjs` times each outside change
  (one by HTTP, one by MCP) from the change's answer to the card's new name in
  the page, with a `MutationObserver` started before the change (the 50 ms
  polling of `shows` is too coarse for 200 ms). Three cases: the top level, a
  ticket's own level, and a column scrolled 20 pages. Each fails over 200 ms.
  Run in Chromium and Zen against a copy of the bench's one-level file (120
  MiB, the only kept file with a column that deep), never the operator's
  board (`guard.mjs`). The times go on the ticket.
- [x] 4. **Docs.** Design section 5: what M23 built (the polling), what was
  left out and why (the table above), the 64-stream limit text. Section 10 and
  `server/MILESTONES.md`: M23's row. `server/BRIEF.md`: the line "Live updates
  with event kinds (M22) come later". `web/MILESTONES.md`: M23's row.
- [x] 5. **The gate.** The web gate until a round finds nothing new;
  `npm run check`, `npm test` and `zig build test` pass; item 3 run again on
  the result.

## Decided (the operator may change any of them)

- **No load during the 200 ms check.** The bench already times the server's
  half (delivery and re-read, about 6 ms) under the load mix. The browser
  check adds the page's render, which the load does not change, as the load
  runs in other processes.
- **10 s polling, as the design says.** Not the 3 s reopen pace: each poll is
  a full re-read, and the reopen is a single request.
- **The one-level file for the check.** It has a column of 999,999 cards,
  so 20 pages is easy to reach, and a copy is 120 MiB, not the full-size
  file's 5.5 GiB.

- **The deep case's margin is recorded, with no change in scope** (comms, 26/11/2026). M23.3's worst time on a column scrolled 20 pages was 169 ms. The done-when is met; a single request for a column's loaded pages would be new scope.
- **M23.4 waits for M22a.26** (comms, 26/11/2026), so the docs go in as one commit after M22.9, M22a.12 and M22a.26.

## Real decisions for the operator (answered)

1. **Scope.** Answered 26/11/2026: the lean scope. Recommended: the lean scope above (polling, the MCP test, the
   200 ms check, docs; 5 items, web only). The other option is the design's
   full section 5 (event kinds, `rank`, buffer, `reload`): about 15 to 20
   items over the server and the page, for no change the operator would see.

## Item reviews

- **M23.1 Polling while the stream is given up** (01/12/2026, commit 56b99a7). `watch` in `http-api.ts` calls back every `pollIntervalMilliseconds` (10 s) from the first give-up until a stream opens or watching stops; the 3 s reopen is unchanged. Six new tests (fake timers): calls at 10 s and 20 s (with the 9,999 ms boundary); one beat through seven give-ups in a row; none after a stream opens; a new beat after a later give-up; none after stop; none while the browser reconnects by itself. Each checked red first (the reconnect case already held, through the existing guard). Reviews (mr-review, STYLE.md, WEB_STYLE.md, each in its own subagent), four rounds:
  - Round 1 applied: the constant renamed from the plan's `pollDelayMilliseconds` to `pollIntervalMilliseconds`, as it is a repeat period, not a one-time delay; one copy of the reason, in the `watch` comment, which names `watch` and the interval; the loop comment a full sentence (Web 6.2); the reconnect test sends a `changed`, so its name ("calls back only on events") is true.
  - Round 2 applied: the restart test checks 9,999 ms then 10,000 ms after the second give-up, so it pins the new beat to that give-up; `streams[1]!` where the stream must exist (Web 2.3 allows `!` in tests).
  - Not applied: the constant's comment as a full sentence (the same form as `reopenDelayMilliseconds` beside it); one word for "poll" and "calls back" (the constant's comment joins them); a comment on why `stop` does not reset `polling` (watching is over, as with `reopening`); `?.` in place of the `!` from round 2 (the reverse of a fix Web 2.3 supports); `!` in the reconnect test (it now expects one call, so a missing stream fails it); "from each give-up after a stream was open" in the comments ("until a stream opens" already covers the restart).
  - Kept, for the operator to see: during a proxy's 502 each failed poll shows the page's existing "Could not refresh the board" message, where before the board went stale with no message. It is true, and the first good read clears it. In the 503 case the reads succeed and no message shows. The docs item (M23.4) and the web changelog say so. The operator chose to keep it on 01/12/2026.
  - Round 3 applied: both comments say the beat runs until a stream opens or watching stops. Round 4 (on that change alone) found nothing new in any of the three passes.
  - Live check (a private server on port 4196 with its own board file, this branch's build, private debugging ports 9387 and 9388): with all 64 stream slots held, the 65th stream got 503; a ticket made through the HTTP API showed on the open page with no stream after 5.6 s (Chromium) and 6.6 s (Zen), within the 10 s beat. With the slots freed, the page's next reopen got a stream and the next change showed in 27 ms in both.
  - `npm run check`: 0 errors, 0 warnings. `npm test`: 58 files, 1,292 tests pass. Prettier clean.
- **M23.2 The MCP event case** (26/11/2026, commit 531f584). `events.test.ts`: a ticket made through `/mcp` (`create_ticket`) calls `watch` back within a second; `startServer()` split out of `serverTarget` in `contract-targets.ts`, so a test has the server's address. Checked red: with the MCP call removed, the test fails (`expected 1 to be 2`). Reviews (mr-review, code-style, WEB_STYLE.md, each in its own subagent):
  - Applied: the status is checked before the body is parsed, with the body in the failure message; all three tests start the server through `startServer()`; a comment on the first open, and on why the MCP request carries its method, tool and revision both in the headers and the body; the `serverTarget` comment says what it is.
  - Not applied: "the `() => {}` callbacks drop watch failures" (WEB_STYLE 4.4). That argument is `onNewVersion`, which these tests do not look at; a missed change already fails `vi.waitFor`.
  - `npm run check`: 0 errors, 0 warnings. `npm test`: 46 files, 1,076 tests pass. Prettier clean.
- **M23.3 The 200 ms check** (26/11/2026, commit fd16c33). `live-real.mjs` times each outside rename (HTTP API and MCP) from just before its request to the paint after the new name shows (a `MutationObserver` set before the change, then the next frame), at the top level, on TL-1's level, and on TL-1's level with Backlog scrolled 20 pages (1,950 cards). Each fails over 200 ms; the script exits 1 on any line that is not a PASS. Reviews (mr-review, code-style, WEB_STYLE.md, each in its own subagent):
  - Applied: a name already on the page is an error, not a quick pass; the time runs to the paint, not the DOM change; the time starts before the request (an upper bound, never below 0); a card is found by its exact name in `h3 button`; the deep case waits until no page load is under way; a failed name-back is reported; `renameByApi` beside `renameByMcp`, passed with its label, not a string flag; the 20 pages counted from the server's pages, not copied page sizes; guards for an empty top level and a short scroll; names (`showMilliseconds`, `cursor`, `left` and `right`); `undo` beside `report`.
  - Shared, not copied: `scrollColumnTo` is now in `browser.mjs`, and `level-reads.mjs` uses it in place of its own `scrollBacklogTo` (one component per job).
  - Runs on a copy of the bench's one-level file (`one-level-v7-t999999.db`), the server and web build of this branch, port 4199, no load. Two runs in each browser, all 7 lines PASS:

    | Case | Chromium | Zen |
    |---|---|---|
    | TL-1's level, API / MCP | 16 to 18 / 11 to 26 ms | 9 / 9 to 10 ms |
    | Scrolled 20 pages, API / MCP | 102 to 129 / 81 to 126 ms | 73 to 123 / 78 to 169 ms |
    | Top level, API / MCP | 3 to 4 / 12 to 24 ms | 5 to 6 / 12 to 23 ms |

  - The deep case is far slower than the plan's inferred 12 ms. A plain client reading TL-1's level and 19 next pages one after another took 59 to 92 ms with no load (about 3 to 4 ms a page from this deep in the column, against the bench's 0.61 ms p99 for a next page). So most of the time is the 20 sequential reads; the rest is the page's render. The margin to 200 ms is 31 ms at worst. A column scrolled further, or a change under the bench's load, could miss the target.
  - `level-reads.mjs` failed at its sidebar step (`.comments-toggle` no longer exists) on main as well, before M23. Main fixed it in 0e5a0a5, which came in with the rebase. The steps before it all pass with the shared `scrollColumnTo`.
  - The first Chromium run was stopped by a 5-minute timeout after its first two renames, and left their names on the board copy (now put back). Later runs found no hang; the cause was not found.
- **M23.4 Docs** (01/12/2026, commit 691696f). M23's parts only; M22a.12's server docs come from their own branch. Design section 5: an "M23" block with what was built (the polling fallback, the MCP test, the 200 ms check and its times), what was left out and why, and the 64-stream text; section 10's M23 row; `server/MILESTONES.md`, `server/BRIEF.md` (the live-updates line moved off the `--check` bullet to the `/api/events` bullets), `web/MILESTONES.md`, `web/BRIEF.md` and the web changelog (the polling and the 502 message the operator kept). Reviews (mr-review and STYLE.md, each in its own subagent), five rounds:
  - Round 1 applied: M19's 65th page did reopen every 3 s, so "did not reload itself" was wrong; the reason for leaving the event kinds out is "every case shows within 200 ms", as the scrolled case takes up to 169 ms, not "about 6 ms"; one phrase for the fallback in every row; `watch` calls back and the page reads; "interval", not "beat"; the cost list as a sub-list, with the two costs the table had; a line in `web/BRIEF.md`. STYLE 5.3 (no dead design kept as current): the unbuilt "Events", "How the page uses them" and "Gaps" removed, with a pointer to commit 474391b. STYLE 3.1 (one source of truth): the fallback stated fully once, in the M23 block, and pointed to from the rest.
  - Round 2 applied: "from the first give-up" (the interval runs on through later give-ups, `polling ??=`); section 10's row without "about 6 ms"; "within", not "well within", 200 ms; section 4's `rank` line no longer says the page places by rank; the MCP test makes `watch` call back; the done-when names the ticket's table of events and gaps; `server/BRIEF.md`'s `list_column` re-key gap points to section 4, not 5 (older text).
  - Round 3 applied: the `web/BRIEF.md` line points to the design; the M23 block names the `watch` callback, as `requestRead` does not read the decisions pane.
  - Round 4 applied: the re-read listed once (the decisions pane added to the M20 bullet, the M23 block points there); the `web/BRIEF.md` pointer is a link.
  - Round 5 found nothing new in either pass.
  - Sent to the operator, not applied: `TicketCard.rank` stays in the API with no use in the page (STYLE 5.3 by analogy). Removing it changes the API, the server and MCP, so it is a decision, not a docs fix.

## Gate (01/12/2026)

Over all of M23 (531f584, fd16c33, 56b99a7 on main; 691696f and the gate's commits on branch m23-4): the `mr-review` skill, a `STYLE.md` pass and a `WEB_STYLE.md` pass, each in its own subagent, seven rounds. The branch was rebased onto main twice (339b72c, then 9bd3a47), with round 5 run after the first.

- Round 1 applied:
  - The page's card count in one place for the checks (`scrollColumnTo` and `live-real.mjs` had two copies). On the second rebase main had made the same change (`cardsIn`, 6c251ff), so the branch uses main's.
  - `settled` loops with do/while, with no -1 to start it (STYLE 3.5).
  - `columnCards` gives null when the column has fewer than 20 pages; before, a 2-page column passed the guard and the deep case could time a shallow re-read.
  - The check's times only in design section 5; section 10 and `server/MILESTONES.md` point there (one source of truth).
  - The ticket: the table names the MCP test; item 1's commit is the one on main; items 1 to 4 ticked; the Status line.
- Round 2 applied: `columnCards` takes the level already read (one read, not two) and its comment says when it gives null; items 2 and 3 name their commits; the Board line no longer says "in To do".
- Round 3 applied: `columnCards` reads the parent from `level.parent.id`, not from a second argument.
- Round 4: nothing new in all three passes.
- Round 5 (after the first rebase) applied: one MCP request for the checks, `callTool` in `.scratch/web/checks/mcp.mjs`, used by `live-real.mjs` and `decisions.mjs` (one component per job); M23.4's commit after the rebase; the M22 naming note in the past tense.
- Round 6 applied: `toolArguments`, not `args` (Web 6.1); `mcp.mjs`'s comments as sentences that say why the request repeats its method, tool and revision, and that `callTool` is for tools that give a value.
- Round 7: nothing new in all three passes.
- Not applied:
  - Sharing `callTool` with `events.test.ts`'s own MCP request: that test runs under vitest in `web/` and cannot import from `.scratch/`; a wrong revision fails loudly (the server refuses it).
  - Prettier layout of the `.scratch` check scripts: they were never Prettier-formatted and sit outside `web/`.
  - `text.includes('"error"')` in the MCP call also matches a value that is exactly `error`: older than M23.
- Sent to the operator: `TicketCard.rank` stays in the API with no use in the page (from M23.4's reviews).

Checks on the result:
- `npm run check`: 0 errors, 0 warnings (12 to 28 s). `npm test`: 58 files, 1,329 tests pass after the second rebase (check and test 72 s together); 1,314 after the first (94 s), 1,304 before it (89 s). The first run before the gate failed only the known "scrolls as far in the same time at 60 and at 120 frames a second", which passed with its file alone.
- `zig build test`: exit 0 (186 s, then 345 s after the first rebase, each with a fresh cache), no server code in M23.
- Item 3's check (`live-real.mjs`, port 4199, private debugging ports 9395 and 9396, a copy of the bench's one-level file `one-level-v11-t999999.db`, this branch's server and web build), about 45 runs between 11:36 and 12:17 while other work ran on the machine (load average 7 to 64 on 10 cores):
  - The top level and TL-1's level passed in all runs but two, each at load 17 or more: TL-1's level at 301 and 219 ms (load 25), and the top level at 324 and 232 ms (load 18, the build from before the second rebase).
  - The deep case (Backlog scrolled 20 pages, 1,950 cards) failed in most runs at load 12 and over: 206 to 848 ms in Chromium, 207 to 783 ms in Zen.
  - At load 11 and under (12 runs, 12:06 to 12:10, before the second rebase): 11 passed all 7 lines, deep at most 176 ms (Chromium) and 138 ms (Zen); one Chromium run had the deep case by MCP at 235 ms.
  - After the second rebase (6 runs at load 12 to 49): 1 passed; deep up to 841 ms.
  - Not a regression: the web build of fd16c33 (M23.3) and of the gate's commit before the second rebase gave the same deep times as this branch, run in turn under the same load.
  - Where the time goes: in the browser the 20 page reads took 90 to 537 ms under load, against 22 to 32 ms from a plain client at the same time; the render after them took about 90 to 130 ms more. So the page's main thread, sharing the CPU, is the cost, not the server.
- Result: the reviews and the test suites pass. The 200 ms check passes on a quiet machine, but not reliably under the machine's other work, so the gate is not passed on that point. The decision is the operator's (the report to the main agent gives the options).
- The operator's decision (01/12/2026): the gate counts as passed. The deep case under load is not a regression (M23.3's own build gives the same times); its cause, 20 page re-reads on the page's main thread, is TL-272 "Faster re-read of deep columns". M23 is resolved.
