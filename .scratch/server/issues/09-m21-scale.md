# M21: proof of scale

Type: task
Labels: wayfinder:task
Mode: HITL
Status: done (signed off by the operator, 26/11/2026)
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: 07 (M20, signed off 25/11/2026)

## Goal

Measure the targets in design section 4 on a board of full size, on what
the page and MCP both use: the real server binary, over HTTP. A `bench`
executable (`zig build bench`) builds two full-size files and starts the
server on each. It drives the load mix on the full board from 10
clients (50 until D-2, 26/11/2026), runs the one-level case on the other,
and reports p50, p99 and the largest time for each operation. It exits 1
when any target is missed: a 99th percentile over its target, a failed
send, an operation with a target and no times, or start-up or memory over
its target. The numbers go on this ticket and into the design.

Done when (design section 10):
- `zig build test` passes, with tests for each bench part at small size.
- `zig build bench` on the full-size file (1,000,000 tickets over 32 levels,
  10,000,000 comments; 999,680 and 9,996,800, see Decisions) measures every
  target in section 4, with any miss recorded on this ticket and in the
  design, under the load mix (10 clients on one 10-core machine, 400 reads/s
  and 40 changes/s, 60 s, no errors; until 26/11/2026: "meets every target",
  with 50 clients, 2,000 reads/s and 200 changes/s; see "Decision
  26/11/2026" below):
  - a level read, a next page and a comment page: p99 ≤ 10 ms;
  - each change: p99 ≤ 5 ms;
  - a change reaches an open stream (SSE): p99 ≤ 200 ms;
  - start-up ≤ 1 s, and memory ≤ 256 MiB.
- On the second file (999,999 sub-tickets under one ticket, as the board's
  limit of 1,000,000 tickets counts the parent), the level read, the next
  page and the moves to index 0, 1,000 and the end meet their targets. The
  move to the middle (index 499,999) and one full re-key are recorded only.
- The two files' sizes, the re-read time (below) and every number are on
  this ticket and in design section 4. Any fix a missed target needed is on
  the ticket.
- The gate is passed: `mr-review`, `STYLE.md` and `TIGER_STYLE.md`, each in
  a separate subagent. M21 is resolved only after the operator signs it off.

After M21, the operator decides M22's scope (design section 10, decided
24/11/2026): whether M19's `changed` event and a re-read are enough. The
bench gives the numbers for that: the page's re-read time after a change
(its level, its loaded pages and its sidebar page) and the SSE delivery
time, both under load.

## Test seams (approved 25/11/2026)

The full-size run is the measurement; it is not a unit test, as it takes
minutes and gigabytes. Each part of the bench has a test at small size:
1. **Pure functions** (the board shape, the percentiles, the targets check,
   the open-loop schedule, the mix choice): tests with known inputs and
   hand-worked answers.
2. **The seeded file**, through the store: a small board seeded by the bench
   (1,000 tickets over 32 levels, 10,000 comments) passes the store's counts
   check (`store.testing.expect_counts`) and reads back through
   `store.levels` (a level, a next page, a comment page). It catches a seed
   that writes rows the store would not. It misses timing.
3. **The bench against a real server**, over TCP: the load runner drives a
   server on a free port and a small seeded file for one second at a low
   rate. Every request answers 2xx and the report has each operation. It
   catches a wrong request, a wrong mix or a broken report. It misses the
   targets, which only the full-size run measures.

## Plan

Each item is small: one function, one type or one test. Each gets the three
reviews, its own commit and its result on this ticket.

- [ ] M21.1. **The bench step.** `zig build bench` builds `bench` in
  ReleaseFast and runs it. Arguments: `--dir` (where the files live),
  `--seconds` (60) and `--clients` (50). Test: argument parsing, with a
  refusal for each bad value.
- [ ] M21.2. **Percentiles.** A fixed-size record of durations for one
  operation, giving p50, p99 and the largest. Test: known samples.
- [ ] M21.3. **Targets.** The section 4 targets as constants, and the check
  that gives the verdict for a report. Test: one pass and one miss for each.
- [ ] M21.4. **The board shape.** A pure function from a ticket's number to
  its parent, stage and depth: 1,000,000 tickets spread evenly over 32
  levels (31,250 a level), each level's tickets spread over the parents in
  the level above, and 10 comments on each ticket. Test: small sizes, worked
  by hand.
- [ ] M21.5. **The full-size seed.** Writes the shape into a new file by SQL
  in batched transactions: tickets with keys from `board.rank.key_even`,
  comments, roll-up rows, `comment_count`, `comment_total`, `stage_count`
  and `totals`. Test: seam 2.
- [ ] M21.6. **The one-level seed.** 1,000,000 sub-tickets in one column
  under one ticket (999,999 as built: the board's limit counts the parent;
  see Goal). Test: seam 2 at small size.
- [ ] M21.7. **The files kept.** A file is built once and kept in `--dir`,
  named by the schema version and the seed's sizes, so later runs and later
  gates reuse it. Before it builds, the bench checks the free disk space and
  stops with the size it needs. Test: the name, and the refusal.
- [ ] M21.8. **The server process.** The bench starts the real `server`
  binary on the file and a free port, and measures the start-up time (until
  `GET /api/levels/top` answers) and, at the end, the peak memory. Test: it
  starts and stops a server on a small file.
- [ ] M21.9. **The bench client.** One request per connection, as the
  server answers, with fixed buffers; it times each request from its planned
  send time. Test: against a server on a small file.
- [ ] M21.10. **Open-loop pacing.** Each client sends at fixed times (40
  reads and 4 changes a second each, for 2,000 and 200 in all at 50
  clients; 400 and 40 at the default 10 since M21.17e), and a late
  answer delays nothing: its time counts from when it was due. Test: the
  schedule.
- [ ] M21.11. **The mix.** Reads: level reads, next pages and comment pages,
  on random levels. Changes: moves (to index 0, up to 1,000 and the end),
  renames, schedules, descriptions, comment adds and removes, ticket creates
  and removes. They balance, so the file keeps its size across runs. Test:
  the choice over many draws.
- [ ] M21.12. **The load run.** 50 client threads (10 by default since
  M21.17e) for `--seconds`, each operation into its own record; any non-2xx
  answer is an error. Test: seam 3.
- [ ] M21.13. **The one-level case.** On the second file: the level read,
  the next page, and moves to index 0, 1,000, 500,000 (499,999 as built;
  see M21.13's record) and the end. One full re-key, through the public
  path: moves into one gap until the column's re-key count goes up, timing
  that move. Test: seam 3 at small size.
- [ ] M21.14. **SSE delivery.** Two clients hold `GET /api/events` open
  during the load run; the bench times each change from its answer to each
  stream's event. Test: seam 3.
- [ ] M21.15. **The re-read time (for M22).** After an event, a client does
  what the page does: reads its level, three loaded next pages and one
  comment page. The bench times the whole re-read as one operation. Test:
  seam 3.
- [ ] M21.16. **The report.** A table of every operation (p50, p99,
  largest, count, target, pass), the start-up time, memory and file sizes,
  printed and written to `--dir`. The exit code is 1 when a target is
  missed. Test: a report from known records.
- [ ] M21.17. **The full-size run.** Run `zig build bench` on both files and
  put the report on this ticket.
- [ ] M21.17a. **Bench timing** (added 25/11/2026, approved by the operator
  after the first full-size run missed). A send is timed from its due moment
  only when the client was held up by its own previous answer; when the OS
  merely woke it late, from the actual send. Test: both cases, worked by
  hand; the report counts the sends held up. Board: TL-158.
- [ ] M21.17b. **Write-path diagnosis** (added 25/11/2026, approved by the
  operator after the re-run missed). Under the load, time where a slow change
  spends its time, with as little server code as possible; prove or rule out
  the checkpoint cause and the 380 ms outlier. Board: TL-160.
- [ ] M21.17c. **Checkpoint off the commit path** (approved 25/11/2026,
  option A). The writer sets `wal_autocheckpoint = 0`; a background thread
  with its own connection runs a PASSIVE checkpoint when the log passes a
  size limit or every second, with a bound so the log cannot grow without
  limit. Test: both triggers and the bound. Board: TL-161.
- [ ] M21.17d. **Close the store on stop** (approved 25/11/2026, option D).
  The server closes the store on SIGTERM and SIGINT, folding the log into the
  file; this reverses M16's "no signal handling" decision (recorded in the
  design). `restart4180.sh` waits for the clean stop. Board: TL-162.
  Neither M21.17c nor M21.17d goes to 4180 until M21's gate passes and the
  operator signs off M21.
- [ ] M21.17e. **The bench's default is 10 clients** (decided by comms, the
  communication agent `work-3256`, which relays the operator, 26/11/2026,
  within D-2). `--clients` defaults to 10, so a run with no flags but
  `--dir` measures the targets as decided; the rate asserts and a pacing
  test follow. Board: TL-167.
- [ ] M21.18. **Docs.** The numbers in design section 4; `server/BRIEF.md`
  and `server/MILESTONES.md` name the bench.

If the full-size run misses a target, the agent stops and brings the numbers
and the cause to the operator: a fix is work beyond this plan.

## Decisions (answered 25/11/2026)

- Disk: the operator frees about 15 GB on this disk. M21.17 waits until the
  bench's disk check (M21.7) passes.
- Decisions 2 to 5 as recommended (decided by the communication agent): the
  even shape of 31,250 tickets a level with 10 comments each; times at the
  client over loopback against the real binary; the full-size file seeded
  by SQL, proved by the counts check at small size; the files kept and
  reused.
- The full board (decided by the communication agent, 25/11/2026, from
  M21.6's note): 31,240 tickets a level (999,680 tickets, 9,996,800
  comments), not 31,250. `Shape.full` at the board's limit would make every
  create in the load mix a `TicketLimit`; the 320 tickets and 3,200 comments
  under the limits leave room for the mix's creates and comment adds.
  `Shape.full` changes with M21.11.
- The bench measures a ReleaseSafe server (M21.8). The full-size run
  (M21.17) waits until M21b has landed on main; the bench then takes
  migration 6 and checks the seed and the counts check still pass.

The questions as asked

1. **Disk space (blocks M21.17, not the code).** The disk has 2.4 GB free.
   The full-size file needs about 6 to 8 GB: 10,000,000 comments, and about
   165,000,000 roll-up rows (comments times their average depth of 16.5)
   with their index. Building it needs room for the write-ahead log too.
   - Recommended: the operator frees about 15 GB, or gives a `--dir` on
     another disk with that much room. The bench checks the space and stops
     before it fills the disk (M21.7).
   - Alternative: fewer comments (the shape stays). That leaves the comment
     target unproven at full size, against section 4.
2. **The board's shape.** 1,000,000 tickets spread evenly over 32 levels
   (31,250 a level), each level's tickets spread over the parents in the
   level above, and 10 comments on every ticket, each of about 60
   characters.
   - Recommended: this shape. Every level has real work, the deepest level
     is full, and the roll-up rows are what an even board makes.
   - Alternative: most tickets at the top and few below. That makes fewer
     roll-up rows, so a smaller file, but it proves less at depth.
3. **What the times measure.** Section 4 says "server time".
   - Recommended: time each request at the client, over loopback, against
     the real binary. This is stricter, as it adds the HTTP and the socket,
     and it needs no timing code in the server.
   - Alternative: time inside the server. That needs new timing code in the
     request path, which every request would pay for.
4. **How the full-size file is made.** By SQL in the bench, not through the
   store's changes: 10,000,000 adds, each with up to 32 roll-up rows, would
   take hours.
   - Recommended: SQL, proved by seam 2 (the counts check at small size). At
     full size the bench checks only the totals and a few tickets' counts,
     as the full counts check would read all 165,000,000 roll-up rows.
   - Alternative: the store's changes, slower by hours on every rebuild.
5. **The files are kept and reused** (M21.7), as the bench runs at every
   gate from M21 on. Recommended: yes, as the mix keeps the board's size. If
   the operator wants a fresh file for each run, that is minutes per run.

## Decision 26/11/2026: how M21 measures 50 clients

Recorded as D-2 on TL-73. Question: how should M21 measure 50 clients?
Options:
1. The bench's clients on a second machine on the LAN, the server on this
   Mac (recommended by the agent). Cost: a second machine (none registered),
   a `--host` argument and a server bind address for the test.
2. One machine, 10 threads each pacing 5 clients (the same 2,200 requests a
   second). Cost: a pacing change; the server still shares the cores.
3. Accept the 10-client run as the measurement on this hardware. Cost: a
   plan change, and the target stays unproven at 50 clients.

The operator chose 3. The targets are measured at 10 clients on one
10-core machine; 50 clients on one machine measures contention for the
cores, not the server. The operator saw that at 10 clients three change
kinds missed 5 ms, each by its one slowest send.

Measured at main 2535782 (M21.17c and M21.17d in), reports in the bench
folder:

| Clients, run | Reads p99 (target 10 ms) | Changes p99 (target 5 ms) | Sends held up |
|---|---|---|---|
| 10, 20 s | 1.4 to 3.1 ms: met | 0.8 to 4.8 ms for 7 of 10 kinds; missed for 3, each by its one slowest send: move_first 5.5 ms, schedule 6.4 ms, move_last 10.6 ms | 0 |
| 25, 20 s | 12.2 to 13.1 ms: missed | 1.0 to 22.8 ms: missed for 9 of 10 | 92 |
| 50, 60 s | 18.6 to 19.6 ms: missed | 14.1 to 21.4 ms: missed for all 10 | 1,199 |

The load has 3 read kinds and 10 change kinds. An earlier version of this
table (commit 4918bfa) and the TL-90 comments counted 13 change kinds; that
was wrong.

At 10 clients each change kind had about 80 sends in 20 s, so its 99th
percentile is its slowest send. The load kinds' 50th percentiles (3 reads,
10 changes) stay at 0.4 to 1.6 ms at every count. No failures at any count;
SSE delivery and the one-level targets met at every count; start-up
(0.57 s) and memory (88 MiB) met in the 50-client run. The one-level
re-key took 4.15 s in the 50-client run (recorded only). Board: TL-90
comments C-215, C-217 and the correction C-220.

Then comms decided within D-2 (the M21.18 review question): the
measurement is a 60 s run at 10 clients, about 240 sends a change kind,
and the bench's default `--clients` becomes 10 (M21.17e). The 60 s run
(`report-run3-c10-60s.txt`, bench code of 4918bfa, server code of
2535782): reads p99 1.95 to 2.79 ms, met; 9 of 10 change kinds p99 0.85
to 3.34 ms, met; `schedule` p99 9.11 ms over 267 sends, missed; no
failures; SSE delivery p99 0.06 ms; re-read p99 5.81 ms; start-up 0.009 s
(full board) and 0.019 s (one level); memory 38.3 MiB (full board) and
218.7 MiB (one level).

`schedule` writes the same one row as `rename` (no roll-ups, no index on
the dates). Its p99 is its third-slowest send of 267; its three slowest
sends took 9.11 to 17.95 ms. Most kinds show such stalls in their largest
time (up to 57.6 ms). TL-166 (Backlog under TL-2) tracks them, as an input
for M22. The "Done when" above changed from "meets" to "measures,
with any miss recorded" (decided by the agent from D-2, which accepted the
10-client run with its misses stated plainly).


The measurement in full, as in design section 4, "Measured (M21,
26/11/2026)":

| What (10 clients, 60 s) | Measured | Target |
|---|---|---|
| Reads p99: level, next page, comment page | 1.95 ms, 2.58 ms, 2.79 ms | 10 ms: met |
| Changes p99, 9 of the 10 kinds | 0.85 to 3.34 ms | 5 ms: met |
| Change p99, `schedule` (267 sends) | 9.11 ms (largest 17.95 ms) | 5 ms: missed |
| Failures | 0 | none: met |
| SSE delivery p99 | 0.06 ms | 200 ms: met |
| One-level read, next page; moves to 0, 1,000 and the end, p99 | 0.73 ms, 0.61 ms; 0.17 ms, 0.17 ms, 0.28 ms | 10 ms and 5 ms: met |
| One-level move to the middle (index 499,999), p99 | 20.91 ms | recorded only |
| One-level re-key of 999,999 sub-tickets | 4.05 s | recorded only |
| Re-read of a page after a change, p99 (for M22) | 5.81 ms | recorded only |
| Start-up: full board, one level | 0.009 s, 0.019 s | 1 s: met |
| Memory: full board, one level | 38.3 MiB, 218.7 MiB | 256 MiB: met |
| File size: full board, one level | 5,496.4 MiB, 119.7 MiB (5,763,428,352 and 125,587,456 bytes; the report rounds down) | recorded only |

## On the live board

- TL-73 "M21: proof of scale", under TL-2 Kanban, in To do.
- One sub-ticket for each plan item, in Backlog: M21.1 TL-74, M21.2 TL-75,
  M21.3 TL-76, M21.4 TL-77, M21.5 TL-78, M21.6 TL-79, M21.7 TL-80, M21.8
  TL-81, M21.9 TL-82, M21.10 TL-83, M21.11 TL-84, M21.12 TL-85, M21.13 TL-86,
  M21.14 TL-87, M21.15 TL-88, M21.16 TL-89, M21.17 TL-90, M21.18 TL-91.

## Item reviews

- **M21.1** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `zig build bench -- --dir <dir>` builds the bench in ReleaseFast from a private copy of the modules (`createModule`, as `addModule` refuses a name twice) and runs it in `server/`, so a relative `--dir` is the same folder wherever `zig build` starts. `test-bench` runs its tests and is part of `test`. The exported modules and every other step are unchanged.
  - Decided: `--seconds` is 1 to 3,600 (default 60; a longer run only repeats what it measured) and `--clients` 1 to 64 (default 50; the server's connection queue holds 64, so more would measure its `503`).
  - mr-review and TIGER_STYLE.md (must-fix): `build_modules` was 75 lines. One helper (`build_modules_add`, with `Linking`) now owns the "exported or private" choice for every library module, `sqlite` included, and the two executables' modules moved to `build_modules_executables`; `build_modules` is 48 lines. The settings aliases are gone.
  - TIGER_STYLE.md (must-fix): the comptime check that the argument buffer fits a `u8`, as the server's `main` has.
  - Nits applied: the snapshot option is read once in `build`; the bench's step passes no snapshot option; the bench imports only what it uses (`api`, `log`; others come with the items that use them); `duration_seconds` with typed constants; the skipped program name's reason restored; `parse_number` drops its dead empty-value guard and names the server's copy (decided: keep the two copies, as the bench does not import the server's executable module); `Settings`'s doc names its one job; refusal tests for a number too large for its type, a missing value before a flag, and leading zeros.
  - For later items: the server under test is built from the same fast set (M21.8); two SSE streams beside 64 clients are checked against the queue in M21.14. The bench's own asserts are off in ReleaseFast, as the approved plan says.
- **M21.2** (mr-review, STYLE.md, TIGER_STYLE.md):
  - Decided: the plan's "fixed-size record of durations" is a histogram (`bench.Histogram`): a count for each 10 µs up to 1 s, one count for all times past it, and the exact longest. Raw samples for a one-hour run at 2,000 reads a second (7.2 million) do not fit a fixed buffer; the histogram is 400 KB whatever the length. A percentile is by nearest rank and gives the top of its bucket, so it is at most 9 µs over the real one and never under it; a rank past the last bucket gives the longest time, as an upper bound. An empty histogram gives null, which the report shows.
  - mr-review (must-fix): the first draft had 1 µs buckets up to 100 ms, below the SSE target of 200 ms, so an SSE p99 past 100 ms would have been the longest time, a false miss. Now 10 µs buckets to 1 s (five times the longest target, asserted at comptime), with a test of 99 deliveries at 150 ms and one at 300 ms.
  - STYLE.md 3.6 (must-fix): the fields have their defaults inline; no `empty` constant.
  - TIGER_STYLE.md (must-fix): paired asserts after `record` and `merge`, and after the walk past the last bucket; a test across the edge of the last bucket and of the 100th percentile.
  - Nits applied: `total_count` and `duration_microseconds_max` (qualifier last, no overloaded `count`); comptime checks that the bucket constants fit `u32`; fields before constants; the doc says why `u32` counts hold the longest run and that a histogram is never a stack local. Kept: `total_count` beside the bucket counts, so a percentile needs one pass (an assert checks they agree).
  - For later items: M21.9 converts a timer's nanoseconds to `u32` microseconds with a saturating `@min`; M21.12 makes each thread's histograms once, in place (about 280 MB in the bench process for 14 operations and 50 threads, outside the server's memory target).
- **M21.3** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.targets`: `Operation` lists every operation the bench times (the three reads, the ten changes, the seven one-level measures, SSE delivery and the re-read). `operation.target_microseconds()` gives section 4's target: 10 ms for a read, 5 ms for a change (the one-level moves to 0, 1,000 and the end too), 200 ms for SSE delivery; null for the move to the middle, the re-key and the re-read, which are recorded only. `operation.verdict(histogram)` is met at or under the target, missed over it or with no time counted (an operation not measured), and recorded with no target. `verdict_measured` gives the same verdict for start-up (1 s) and memory (256 MiB).
  - mr-review (must-fix): a 99th percentile exactly at its target came out missed whenever a longer time existed, as a bucket gave its top (5,000 µs read as 5,009). The histogram now rounds a time up into its bucket (bucket `i` holds the times over `10 × (i - 1)` and up to `10 × i`; 100,001 buckets, the last top 1 s), so every target, a multiple of 10 µs, is a bucket top and exact. Still never under the real time, at most 9 µs over. This changes M21.2's `Histogram`.
  - STYLE.md 2.3 (must-fix): the target and the verdict are methods on `Operation`.
  - TIGER_STYLE.md (must-fix): one comptime loop asserts, for every operation's target, that it is a bucket top and that five times it fits the buckets (no hand-listed pairs); asserts on the verdict's percentile; a met and a missed case, with a longer stray time, for each kind of target (read, change, SSE); start-up and memory met and missed.
  - Nits applied: the full target table in the test, written out; `duration_microseconds_p99`; "the longest operation target"; no milestone id in a comment. Kept (STYLE.md nit 4): `missed` also covers "not measured", as the report shows a null percentile.
- **M21.4** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.Shape`: a pure function from a ticket's number to its parent, depth, stage and column index, and from a comment's number to its ticket. `Shape.full` is 1,000,000 tickets on 32 levels (31,250 a level), 10 comments each; comptime asserts tie it to the board's limits.
  - Decided: each level's tickets go in blocks of 50 under the first 625 parents of the level above. Spreading a level evenly over all its parents would give each parent one child, so every level read below the top would load one card. Blocks of 50 give columns of 13, 13, 12 and 12 below the top; the top level's columns of about 7,812 give the next-page reads their paging. mr-review agreed, and counted the result: 908,801 tickets (91%) are under TL-1, so TL-1's comment total is about 9.09 million, a strong comment-page case (a page reads one index range whatever the subtree's size). Spacing the parents 50 apart instead would put children only under the backlog and in-progress columns, a worse skew.
  - TIGER_STYLE.md and mr-review (must-fix): each division says its intent (`@divExact`, `@divFloor`); `place` asserts its postconditions (no parent only at depth 1; a parent on the level above; a block's parent within the level; a column index within a column's size); a shape needs at least one ticket a level; no alias of a limit.
  - Nits applied: `level_count` for the shape's levels (a ticket's `depth` is another thing); `level_position` for a ticket's place on its level; one `if` for the top and lower levels; the stage taken from the list of stages, not a cast and `.?`; the reason for 50 on `full`; postconditions on the small functions; a test that walks every ticket of an uneven shape (7 children over levels of 20) and of the full board, checking each parent is one level up and each column runs from 0 with no gap; the two sides of a block's edge at full size.
  - For later items: M21.5 needs each column's size for `key_even` and `stage_count` (add it to `Shape` then); M21.11 picks level reads from the 625 parents a level that have children, next pages only on the top level (a column below holds at most 13), and removes only the tickets the mix created.
- **M21.5** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.seed.write(path, shape, tallies)` makes and migrates the file through the store, then writes the board through its own connection in transactions of 100,000 rows: tickets with `key_even` keys and both comment counts, `stage_count`, `stage_total` (migration 5, added after the plan was written), comments of 60 bytes, the roll-up rows, then `totals`. One pass from the last ticket up fills each ticket's stage totals into `tallies` (16 MB at full size, given by the caller). `Shape` gains `child_count` and `column_ticket_count`, with hand-worked tests, and the place walk now checks each column's count against `column_ticket_count`.
  - Seam 2, changed: the seam named 1,000 tickets over 32 levels. That is not whole levels, and its top columns would hold 8, so no column would have a next page. The test board is 8,192 tickets (256 a level, 50 children a parent) and 2 comments each (16,384), so a lost `comments_per_ticket` factor fails. It passes the counts check, reads the top level (64 in Backlog), the next page (TL-201 to TL-253), and the comment pages of the deepest ticket and TL-1. Mutation checks: a wrong comment total and a wrong stage total each fail it.
  - Applied: a file with any ticket is `NotEmpty`, with a test; only a finished seed writes `totals`, so a caller deletes a file whose seed failed (mr-review). Comments are 60 bytes, as decision 2 says (mr-review). Asserts for programmer errors in place of `RowGiven` and a missing totals row (STYLE.md 4.5, TIGER_STYLE.md); a comment and comptime asserts on why each `bufPrint` cannot fail (STYLE.md 4.3, TIGER_STYLE.md); asserts in each write function, including that each parent's columns hold its sub-tickets once and that the tallies add up to the board (TIGER_STYLE.md); the make-and-migrate step and the empty check in their own functions (TIGER_STYLE.md); `u32` loops, not `usize` (TIGER_STYLE.md); a nested `if` in `child_count` (TIGER_STYLE.md); the column key in the place test is `?u32`, not 0 for the top (STYLE.md 3.5); the 104-column line wrapped; `cache_kib` named, and why foreign keys stay off on the seed's connection; `column_ticket_count` and `tallies_fill` for clearer names; `seed.write` in place of `seed.seed`.
  - Kept: no `errdefer` rollback, as closing the connection undoes an open transaction (STYLE.md 4.1 nit; a comment says so).
  - For later items: the roll-up rows are about 165 million at full size, written in comment order, so each comment's rows land in up to 32 places in the key order. M21.17 records the seed's time; if it is too slow, write them in ancestor order. Decision 4's spot check of a full-size file (the totals and a few tickets' counts) belongs to M21.7, when a file is kept.
- **M21.6** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.seed.write_one_level(path, sub_ticket_count)` writes TL-1 at the top and its sub-tickets in its Backlog, with `key_even` keys over the whole column, their column counts, TL-1's stage total and the board's totals. There are no comments.
  - Decided: the full file has 999,999 sub-tickets (`one_level_sub_ticket_count_full`), not the plan's 1,000,000, as the board's limit of 1,000,000 tickets counts TL-1 (a create past it is `TicketLimit`). One ticket fewer changes nothing the case measures, and its moves and re-key create no tickets. Design section 4 now says so.
  - Seam 2 for this file: a board of TL-1 and 200 sub-tickets passes the counts check, and reads TL-1's card (200 below it), TL-1's level (200 in Backlog, TL-2 to TL-51) and the next page (TL-52 to TL-151). It has no comments, so no comment page.
  - Applied: both seeds share `seed_open` (make and migrate, settings, the empty check) and `ticket_name` (mr-review); a `NotEmpty` test for this seed (mr-review, TIGER_STYLE.md); TL-1's row in its own block, so its key cannot be used after the loop overwrites the buffer (TIGER_STYLE.md); TL-1's number and depth named once and bound, not written into the SQL (TIGER_STYLE.md); asserts in the loop and after it (TIGER_STYLE.md); both comment counts written as 0 (mr-review); one row for each `batch.run`; the module doc and the constant's place; clearer names. STYLE.md: no findings.
  - For later items: `Shape.full` is the whole board limit, so a create in the load mix (M21.11) on the full file would be `TicketLimit`. M21.11's plan must make room (for example, remove first, or a full shape one block smaller). The counts check does not check `depth`; both seeds write it from the shape (pre-existing, low risk).
- **M21.7** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.files.ensure(allocator, io, path, board)` gives `kept`, `built` or `no_room` (the free and needed bytes, for the caller to report). A file is kept only when its `totals` match the board: only a finished seed writes them, so a seed that stopped part-way is rebuilt. Anything else at the path is deleted (with `-wal` and `-shm`) before the free space is read, so a stale file frees its room. `Board.name` gives the schema version and the seed's sizes (`board-v5-t1000000-l32-p50-c10.db`, `one-level-v5-t999999.db`). The free space comes from `df -Pk` (POSIX output), as Zig 0.17 has no binding for it and macOS's `statvfs` uses 32-bit block counts.
  - Decision 4's spot check: after a build, TL-1's stage totals and comment total, the last ticket's comment count and the top level's column counts are read and compared with the shape (`SpotCheck` on a mismatch). It runs after a build only, not on each reuse.
  - The size estimate comes from a seeded file: 8,192 tickets make 8.9 MB, so 200 B a ticket, 130 B a comment and 24 B a roll-up row, plus a quarter. The full board comes to about 6.8 GB with the margin, as decision 1 expected (6 to 8 GB). A test checks the estimate against a real file both ways.
  - Applied: the room check runs after the delete (mr-review); the estimate measured, not guessed (mr-review); the spot check, as decision 4 says (mr-review); no log and return of the same failure: `no_room` carries the numbers (STYLE.md 4.2); no file I/O inside an assert (STYLE.md 4.5); `name` and `bytes_needed` are `Board` methods, and `rollup_row_count` a `Shape` method with its hand-worked 165,000,000 (STYLE.md 2.3); only "no such table" (`Other`) counts as not a board, so a busy file is never deleted (STYLE.md 4.3, TIGER_STYLE.md); a comptime check that the longest name fits (TIGER_STYLE.md); `Room` in place of two `u64` arguments (TIGER_STYLE.md); `@divExact` and `divCeil` (TIGER_STYLE.md); asserts in each function; split conditions; `std.process.run`'s options given; `bytes_free` and `bytes_needed` (units last); `ensure` first in the file; two more cases of bad `df` output; no milestone id in a comment; fewer `pub` names.
  - For later items: `ensure` has no caller yet. The run (M21.12) calls it for both files, and must make `--dir` first, as `df` fails on a missing directory.
- **M21.8** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.ServerProcess`: `start` runs the server binary on a file and a free port and waits until `GET /api/levels/top` answers `200`; the start-up time runs from just before the spawn to that answer. `stop` sends `SIGTERM`, waits, and gives the peak memory (the child's max RSS from `wait4`, in bytes on macOS and Linux). Test: a small one-level file is served, answers, and stops under the memory target; a missing binary does not start.
  - Decided: the bench measures a server built in ReleaseSafe, the mode deployed on 4180 (the deploy memory now names it), not the bench's own ReleaseFast set. This changes the M21.1 note "the server under test is built from the same fast set": the targets are about the operator's server, so the bench measures that mode. The cost is one more compile of the modules for `zig build bench`. The server's path comes to the bench as a build option, so the tests start this build's server.
  - Applied: each try reads its answer with a 1 s socket timeout, so a server that takes the connection and says nothing cannot stop the 60 s limit (mr-review, TIGER_STYLE.md must-fix); an answer that is not `200` is `StartRefused` at once, not a 60 s wait (TIGER_STYLE.md); the start-up time is read after the answer that ends it (mr-review); `stop` always ends and collects the process, and a server already gone is still collected (STYLE.md 4.4, mr-review, TIGER_STYLE.md); the test stops the server before it checks anything (STYLE.md 4.1, mr-review); `Options` names the two paths, and `start` fills the struct in place (TIGER_STYLE.md); the free port comes from `api.Server.listener_open`, as the server opens its own, not `std.Io.net` with `SO_REUSEPORT` (mr-review); comptime asserts tie the port digits, the request buffer and the wait to their limits (TIGER_STYLE.md); asserts in each function; the reasons on each `catch unreachable` (STYLE.md 4.3); a test for a missing binary (TIGER_STYLE.md).
  - Kept: a server that exits at once shows as a timeout after 60 s, with its own log giving the cause (mr-review nit; the doc says so).
- **M21.9** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.Client.send` sends one request on a new connection with `Connection: close` and the Host the server answers, reads the whole answer into the caller's 512 KiB buffer until the server closes the connection (some answers have no length), and gives the status, the body (for the mix's cursors and IDs) and the time from the planned send to the last byte, in `u32` microseconds, saturating. Tests: a parse table (a whole answer, one with no length, an empty one, one cut short, and five that are not answers); against a real server on a small file, a read (200), a create (201), a missing ticket (404), and a request planned 20 ms early counting those 20 ms.
  - Applied: an answer shorter than its `content-length` (a connection the server closed early) is `AnswerShort`, never a success with a short time (mr-review); the plan must be on the awake clock and not in the future, asserted before the connect (mr-review); one `socket.read_timeout_set` for the client and the server process (mr-review); the parse tests (mr-review, TIGER_STYLE.md); no one-field `Timing` struct (STYLE.md 5.1); the status must be three digits and a space (mr-review); comptime asserts that the buffer holds a comment page and fits `u32`, and that the longest head fits the writer's buffer (TIGER_STYLE.md); asserts in each function; `u32` passes, not `usize`; why the connect and the write need no limit of their own; helper names prefixed with `send_`; `answer_wait_seconds_max` (units then qualifier).
- **M21.10** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.Pacing` gives one client's send times: 44 slots a second (40 reads, 4 changes), each due at `slot × 1/44 s` plus the client's phase, a share of one gap. `wait_nanoseconds` gives 0 for a send already due, so a late send keeps its due time and its time counts from then. The fixed times come from the slot number, so they do not drift.
  - mr-review (must-fix): every client sent its changes in the same slot, so 50 changes came within 23 ms four times a second (about 2,200 a second at the peak). Each client's change slot is now one place on from the client before it, so each slot carries 4 or 5 changes. Test: 50 clients over one second, no slot over 5.
  - Decided: the type is `Pacing` (the plan's word), not `Schedule`, which is `board.Schedule` (a ticket's dates) and one of the mix's changes (mr-review nit).
  - TIGER_STYLE.md (must-fix): each function asserts the slot is under the longest run's count and checks its result; the phase assert is exact (`phase × 44 < 1 s`, and 0 for the first client); units in every nanosecond name; tests of every client count up to 64 (the phase starts at 0, rises and stays under one gap) and of the last send of a 3,600 s run.
  - Nits applied: typed, private rate constants; comptime asserts that 50 clients make 2,000 reads and 200 changes; no assert that `@divExact` already makes; `client_count` documented; the module doc says a slow answer moves no due time (it can still make a send late); tests of a send exactly on time and one several slots overdue.
  - Kept: the branch in `wait_nanoseconds`, with the subtraction under its check (TIGER_STYLE.md), not STYLE.md's `-|` nit, as STYLE.md 5.2 keeps a guard that reads more clearly.
- **M21.11** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.Mix.choose(random, kind, held)` gives each send's `Choice`: the operation (a `targets.Operation`) and its subject. Reads, a third each: a level read on a random level (the top, or a parent with sub-tickets on levels 1 to 31, each level as likely), a next page of a random top-level column, and the comment page of a random ticket. Changes, a tenth each: moves to index 0, near and the end, rename, schedule, description, a comment add or remove, a ticket create or remove. It is pure: the requests, the cursors and the IDs from the answers belong to M21.12.
  - `Shape.full` is now 31,240 tickets a level (999,680 tickets, 9,996,800 comments, 164,947,200 roll-up rows), as decided; the full board's tests, the file name (`board-v5-t999680-l32-p50-c10.db`) and a seed comment follow. `Shape.level_parent_count` gives the 625 tickets a level that have sub-tickets.
  - The board keeps its size: a client creates or adds only when it holds none, and removes only what it holds (`Held`, the numbers). Moves stay in the ticket's own column, and creates go under level-31 tickets with no sub-tickets, so no column the mix moves in changes size, and each move's index is within its column.
  - STYLE.md 3.1 (must-fix): `Held` held two flags, which M21.12 would have mirrored beside the IDs. It now holds the numbers (`?u32`, null by default), and the removes carry them.
  - mr-review (should-fix): about half the clients still hold a ticket or a comment when a run ends, and a create or add whose answer is lost leaves one behind; then `files.ensure` finds the totals changed and rebuilds the 6.8 GB file. The module doc and the room assert now say the board keeps its size only when every client removes what it holds. **For M21.12:** each client removes what it holds at the end of the run, and the report names any create or add with no 2xx answer read, as the next run rebuilds the file.
  - Decided (mr-review, design question): a near move picks a top-level ticket. Below the top a column holds 13 at most, so a uniform pick gave 31 of 32 near moves an index of 12 or less, while design section 4's target is "an index up to 1,000", whose cost grows with the index (`OFFSET`). This follows M21.4's choice for next pages. A comptime assert checks the top columns reach past 1,000. Moves to 0 and the end stay on random tickets.
  - TIGER_STYLE.md (must-fix): a comptime assert ties the 3 read kinds and 10 change kinds to `Choice`'s 13 tags; `choose` asserts the choice's kind (`Choice.kind`) matches the slot's; `column_ticket_count` for the count; the three "every level read" checks split.
  - Nits applied: `Target` with the types; `choose_move` and `choose_top_ticket`; `level_parent_count` calls `assert_valid` and asserts the exact rounded-up division; each `catch unreachable` names its guarantee (STYLE.md 4.3); no unexplained `1_000` in `Shape`'s comptime block (the room is asserted in `Mix`); the balance test checks creates ≥ removes before subtracting; hand-worked moves on the small board (TL-5's last index is 2; TL-23 is alone in its column, so every move is to 0). The count tolerance is 5% (over 5 standard deviations), as a 3% bound failed on a fixed seed by chance (10,327).
  - Kept: `child_count` keeps its own block arithmetic beside `level_parent_count` (STYLE.md reviewer's remark, no rule); both are checked against each other on the full board.
- **M21.12** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.load.run(records, gpa, io, options)` reads the top level once, untimed, for each top column's first next-page cursor, then starts one thread for each client. Each sleeps to a common start 100 ms ahead, then sends every slot of its `Pacing` at its due time: it draws a `Mix.Choice`, builds its request (target and body from comptime-checked formats), sends it with `Client.send` from the planned time, and records the time in the operation's histogram. A send with no answer, a status that is not 2xx, or an answer whose ID or cursor cannot be read is a failure and records no time. A client holds the ID of what it created or added, removes it when the mix says, and removes what it still holds at the end, untimed. `Records.changed_count` counts every create, add or remove whose result is unknown and everything a client could not remove: each may have changed the board's size, and the report (M21.16) must show it, as the next run then rebuilds the file.
  - Decided: one shared `Records` under a mutex (22 histograms, about 9 MB), not one set for each thread (M21.2's note of about 280 MB). The lock is taken after each time is measured, about 2,200 times a second. `Histogram.merge` had no other caller and is removed. The answers are read by small text scans (`answer_id`, `answer_column`, `answer_next`), checked against `api/answer.zig`: an ID is a ticket's or comment's first field, cards have no `next`, and cursors need no escapes.
  - Seam 3, changed: 8 clients for 2 s at the full rate a client sends, not one second at a low rate, so every operation of the mix comes up (each count is checked) and every slot is counted once. It checks no failures, no change, and the board's totals unchanged after the run. A second test runs the mix for a board twice the file's size: its sends for tickets the file does not hold answer 404 and count as failures, no create is made, every slot is timed or a failure, and the board keeps its size.
  - mr-review, STYLE.md and TIGER_STYLE.md (must-fix): an unreadable page cursor counted as a change and as both a time and a failure; now the answer is read before the time is recorded, and `changed` follows `Mix.Choice.size_change()` (new: makes, removes or none, exhaustive), true only for an unknown create, add or remove, or a refused remove. `request_build` (94 lines) is split into its method, target and body. Five lines over 100 columns. Asserts in each function (the choice's kind matches the slot's; a create or add only when nothing is held; nothing held after the end; the request's target and body; the failure and change counts). Each request format is checked at comptime with its largest values, and a rename's name against the name limit (STYLE.md 4.3). The wait after two sleep passes sends at once, not `unreachable`, as sleep timing is the environment's (STYLE.md 4.5); a planned time is never after now.
  - mr-review (should-fix): every thread read the top level for the same cursors, and one failed read silently ended a thread; now `run` reads it once and returns its error. The senders are made in place on the heap and each thread gets a pointer (TIGER_STYLE.md).
  - Nits applied: the cursors are an `EnumArray` in a small `Pages` type that restarts a column at its first page (STYLE.md 2.4); the sender holds the slot count, not the options (STYLE.md 5.1); the final removes build only a target, with no dummy slot (STYLE.md 3.5); the column key buffer sized from the longest stage name, asserted; one `status_success`; `u32` slot loop; `duration_microseconds`, `gpa`, `key_index`, `wait_pass_count_max`; the due time computed where it is used.
  - For later items: M21.7's note (call `files.ensure` for both files, and make `--dir` first) moves to M21.16, which wires `main`.
- **M21.13** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.one_level.run(records, io, client, sub_ticket_count)`: one client, no other load, each request timed from just before it is sent. It times 100 level reads of TL-1, 100 next pages (walking the Backlog, starting again at the first cursor at its end), and 100 moves of random sub-tickets to each of index 0, 1,000, the middle and the end, all through the load run's request formats. Then one full re-key: it moves random sub-tickets to index 1, reads the column's re-key count from the Backlog cursor of an untimed level read after each, and records only the move whose count went up (at most 2,000 moves). Any answer that is not 2xx stops the case with an error.
  - Decided: the re-key moves into the gap between the first two keys (index 1). The first draft moved to index 0 and found no re-key in 2,000 moves: at either end `board.rank.key_between` counts on 4 characters, so only a gap between two keys grows (about one character per five moves, a re-key at about 300).
  - Decided (mr-review, design question): the middle is half the others, index 499,999 at full size, not the literal 500,000, so the small test still moves to a middle distinct from the end. Design section 4 now says so.
  - Decided: 100 samples of each timed operation, under the 300 moves into one gap that re-key (asserted at comptime), so the near and middle moves never re-key and the re-key is the last step; a successful run leaves even keys for the next one. A run that fails part-way leaves long gaps, and the next may re-key sooner (the doc says so).
  - Applied (STYLE.md must-fix): the 2xx check is `Client.Answer.success` (2.3); `Cursor` is its own file (1.4); a re-key count that goes down is an error, not an assert, as it comes from the server (4.5).
  - Applied (TIGER_STYLE.md must-fix): asserts in every function (records empty at the start and full at the end, the operation's count up by one, the moved ticket a sub-ticket, the cursor's ticket a sub-ticket, as an error); `Position` in place of `Target`, a third meaning of the word (also in `Mix`).
  - Applied (mr-review): the move formats, the body size and the near index are shared with `load` and `Mix`, not copied, so the load run's seam test covers them; the comptime assert names the 300 moves the claim rests on; `scan.column_next` for the three reads of a Backlog cursor; the helpers are methods of a `Case` (STYLE.md 2.2); named fields for the moves; the test column is 4,000, so the near (1,000) and the middle (1,999) are far apart; the seed's reason; no aliases; the scanners' asserts.
  - Also in this item: the answer scanners moved from `load.zig` into `scan.zig`, and `load.Records.record` is public, so both runs share them.
  - For M21.17: the re-key gives all 999,999 rows new keys in one transaction before it answers. If that takes over 10 s, `Client.send` times out and the case stops with no re-key time. If so, the one send needs a longer wait.
  - Deferred (before this change): the tests keep `errdefer server.child.kill` after `server.stop`, so a failed check after the stop kills a process already collected.
- **M21.14** (mr-review, STYLE.md, TIGER_STYLE.md; two rounds, as the design changed during the first):
  - `bench.delivery`: two `Listener`s open `GET /api/events` and join before the clients start, read with a 1 s timeout until the run stops them, and time each committed change from its answer to the first event that covers it, into `sse_delivery`. After the clients end, the run caps the bounds, waits up to 2 s (ten times the target) for both streams to cover every change, stops the listeners, and counts each change a stream never covered as an `sse_delivery` failure. The seam-3 test checks each stream had every committed change and the longest delivery is under the wait; a pure test works the bound and delivery logic by hand.
  - Decided (asked by the communication agent): the measure is a strict upper bound, never under the real time. The server's event ID counts commits, but a change's answer does not say its number, and answers can come back out of commit order. So each change send is counted before it goes (`Answers.begin`), a 4xx takes it back (`refuse`; a 5xx stays counted, as it may follow a commit), and each 2xx answer records a bound: the larger of that count and the previous bound. A change is timed to the first event whose ID reaches its bound, or 0 when that event came before the answer. The time is over the real one by at most the time the server takes to commit and announce the changes in flight at the answer, up to one for each client, so a missed target cannot hide. The first draft took the n-th answer as commit n, which could read faster than real.
  - Round 1 (must-fix): the "bounds rise" assert was false after a refusal (TIGER_STYLE.md, mr-review); an out-of-order event ID was an assert on server data (TIGER_STYLE.md, STYLE.md 4.5); two lines over 100 columns; asserts; `errdefer` for the listeners' stop (STYLE.md 4.1); `committed_count` for a name one letter from `changed_count`. Also: a pure unit test (mr-review), the lost-send note, the queue reason, one `answer_add`, `thread_config`, guard clauses in `join_read`.
  - Round 2 (must-fix): a refusal still in flight when the run ended left bounds past the server's last event, so real deliveries counted as failed (mr-review): `Answers.bounds_cap` lowers each bound to the run's final count, still an upper bound. The newest event is one optional (STYLE.md 3.5) and the listener's fields have defaults (3.6). A compound condition split into a `refused` helper (4xx only). Also: an event ID past every change begun is `EventAhead`, as the bounds rest on the run's changes being its server's only ones (stated in `load.run`); the ID checks under one lock; asserts in `begin`, `wait`, `close`, `answer_add`; `refuse`, `answered_count_read`, `failures_add`; no `Records.committed_count` (the test derives it).
  - Settled from M21.1: two streams beside 64 clients fit, as the streams join before the clients start and the server hands them to its stream pool at once, which leaves the queue to the clients.
  - Documented, no code: a change sent with no answer, or answered 5xx, that did not commit makes every later change one commit late and the last ones failed deliveries; the send is already a failure.
  - **For M21.16:** a target's verdict reads only its histogram, so an operation with failures (such as deliveries a dropped stream never had) can show as met. The report must not show a target met when its operation has failures.
- **M21.15** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `bench.Rereader`: during the load run, a thread follows the first listener's events. After each new event it does the page's re-read, one at a time (events during one are taken by the next, as the page queues one re-read at most): the top level, three next pages of its Backlog one after another, and TL-1's comment page, timed from the first request to the last answer into `re_read` (recorded only, for M22's scope). A non-2xx answer, or a column too short for three pages, is a `re_read` failure. It has its own answer buffer and stops with the listeners.
  - Decided: the open level is the top (only top columns have next pages on the full board) and the sidebar is on TL-1 (its comment page covers the whole board below it). No real page holds both (the top level has no sidebar; TL-1's own level has no next pages at full size), so the re-read joins the costliest level re-read and the costliest sidebar re-read, and its time is an upper bound on a page's (mr-review; the module doc says so).
  - Decided (mr-review, design question; for the operator to change): the re-reader runs inside the load run, so the targets are measured with one open page's re-reads on top of design section 4's mix (it is about a 51st client, five requests per loop), as a real open page would add. The M21.16 report should say so. The other way would run it in its own phase.
  - Applied: no 0 for "no event yet" (STYLE.md 3.5): the newest event ID is `?u32`. The seam test board is 4 levels of 1,600 (top columns of 400), so a re-read reaches its third next page, and a short column now fails it (mr-review: with columns of 64 the test never read a second page). `Client.send_now` (send now, 2xx or error) replaces the copies in the re-reader and the one-level case. Comptime checks of the re-reader's own targets; one `stage` constant; asserts in each function; `comment_ticket_number`, `duration_microseconds_signed`, `background_threads`; the queue comment in `Client` names the re-reader's connection.
  - Kept: the re-reader looks for a new event every 1 ms under the answers' mutex (about 1,000 locks a second beside the senders' 2,200); a separate atomic copy of the ID would be a second source of truth. `@min` for its duration, which is never negative, beside `clamp` in `delivery`, where a time can be negative.
  - Rebased onto main df27578 (M21b signed off); `zig build test` passes.
- **M21.16** (mr-review, STYLE.md, TIGER_STYLE.md; two rounds, as round 1 found a real bug):
  - `bench.Report`: a table of every operation (count, p50, p99, longest, target, failures, verdict), each server's file, size, start-up time and peak memory against their targets, the sends that may have changed the board's size (with "the next run builds a new file" when there are any), the re-read's two notes, and the result. `main` now makes `--dir`, ensures both kept files (stopping, as missed, with the bytes needed and free when there is no room), runs the load on the full board's server, stops it, runs the one-level case on its own server, then prints the report, writes it to `<dir>/report.txt` (rewritten each run) and exits 1 when a target is missed. An error anywhere is logged once in `main`, with exit 1. M21.7's note (ensure both files, make `--dir` first) is settled here.
  - Decided: any failure of an operation makes it missed and the run fail, as "any non-2xx answer is an error" (M21.12), so a verdict never shows met with failures (M21.14's note). Start-up and memory targets apply to both servers, as both files are full size. One `Records` holds both runs' operations (the one-level case asserts its own start empty).
  - Round 1 (must-fix, STYLE.md 4.4 and mr-review): `main` read the server's start-up time after `ServerProcess.stop` had set it undefined, so a Debug report showed start-up as always missed and ReleaseFast read it by luck. Now `served_stop` reads it, and the file size, before `stop`; the `errdefer` kill ends before `stop`, so a failed or finished stop is never killed again. A test serves a one-level board of 4,000 and checks the start-up time, memory and size. Also: a report test where an operation under its target with one failure is missed (mr-review: the test did not prove failures count); `changed_count` 2 in the test; `Served`'s methods (STYLE.md 2.3); lifetimes on borrowed fields (6.4); `decimal_print` takes a struct (TIGER_STYLE.md, two `u64`); `run` returns pass or miss; the shape and sub-ticket count come from the ensured `files.Board`; `memory_bytes_peak`; clearer re-read sentences.
  - Round 2: no must-fix but assert density (TIGER_STYLE.md): asserts in `write`, `write_operation`, `milliseconds_or_dash`, `run`, `file_ensure`, `file_bytes_read`. Nits applied: the file's name is taken from its path, not passed beside it (STYLE.md 3.1); the decimal format and its largest part derived from `places_max`; comptime checks that every operation name fits the table's first column and the whole report fits its buffer; `PathParts` for `path_join`; `writeFile` truncates explicitly; `microseconds_per_second`, `duration_microseconds_max`; `Decimal` beside `Served`.
- **M21.17a** (mr-review, STYLE.md, TIGER_STYLE.md; added and approved by the operator 25/11/2026):
  - Why: the first full-size run missed every load-mix target. On this Mac a ~23 ms sleep wakes 6.6 ms late at p50 and 10 ms at p99 (timer coalescing), and the bench timed each send from its due moment, so a sender's own late wake counted as server time (10 clients, 440 requests a second: reads p99 10.9 ms, though one unloaded request takes about 0.35 ms).
  - `Pacing.timed_from(&Moments{ due_at, free_at, sent_at })`: a send held up by its client's own previous answer (free only after it was due) counts from its due moment, so a slow answer's delay still counts (open loop), with the bench's own work on that answer; otherwise from when it was really sent, as a late wake is the operating system's. The sender keeps `free_at` (from before the run's start, then the end of each send, answered or failed) and reads `sent_at` before the answers' lock, so that lock wait stays timed as before. `Records.held_up_count` counts the held-up sends, and the report prints it, so a run shows how often the server's answers made clients fall behind. Hand-worked test: held up (sent at once and later), free 1 ns after due, woken late, free exactly at due, woken early.
  - Applied: three timestamps in a row could be swapped, now a named struct (TIGER_STYLE.md, mr-review); `free_at` starts before the start delay, as an early wake could put the first send before the start and fire the assert, which rests on the scheduler (STYLE.md 4.5); the module and `wait_nanoseconds` docs no longer say every time counts from the due moment (all three); `sent_at` read before the answers' lock (TIGER_STYLE.md); `timed_from` in place of `planned_at`; `free_at`'s doc names failures; asserts on `wait_until_due`'s result; paired asserts written earlier-first; why `test_at` adds a second.
  - Changed the plan's test line, which the agent had written, to the operator's wording ("tests that prove both cases"): a test of the load run's times would rest on timing and could fail by chance; the held-up count is shown and checked against the sends instead (mr-review offered either).
  - Kept: `timed_from` in `Pacing`, with the other timing functions (STYLE.md reviewer: allowed); each test file's own `test_at`. Not done (new scope, for the operator if wanted): recording the largest lateness of a send behind its due moment.
- **M21.17b** (mr-review, STYLE.md, TIGER_STYLE.md; approved by the operator 25/11/2026):
  - `bench/write_probe.zig`: a test that skips unless `KANBAN_PROBE_DIR` names a folder of fresh APFS clones (`cp -c`) of the kept files. It drives the store directly (no server, no HTTP, no other load; ReleaseSafe, forced with a fresh `--cache-dir`) through 1,000 rounds of a comment add, a ticket create, a top ticket moved to the top, and the comment and ticket removed (5,000 changes). No server code changed.
  - Measured (second run, `kanban-bench/probe-2.log`; the first agreed):
    - A, SQLite's default auto-checkpoint (1,000 pages): 24 changes over 5 ms; p99 comment_add 5.3 ms, ticket_create 4.5, comment_remove 4.5, ticket_remove 4.2; worst 18 ms.
    - B, auto-checkpoint off: 4 over 5 ms; p99 ticket_create 0.58 ms, comment_remove 0.61, ticket_remove 0.53, comment_add 3.95 (it writes about 32 roll-up rows). Each change wrote 121,988 bytes of log, so the 4 MB auto-checkpoint runs every ~33 changes, inside whichever change commits then. One PASSIVE checkpoint of the 5,000 changes' 610 MB log (149,314 frames, all folded in) took 210 ms.
    - C, a one-level clone with the 117 MB log a killed server left: open 54 ms, first move 391 ms, then 0.03-0.14 ms. Control, the same with the auto-checkpoint off: first move 0.18 ms. So the 380 ms outlier is the auto-checkpoint of the leftover log, and the log is left because the server has no signal handling and never closes the store when stopped (`server/main.zig`).
  - Conclusion (proved): the change spikes are the WAL auto-checkpoint on the commit path; the first slow write after a restart is the leftover log's checkpoint. Not the write path: the read tail at 50 clients (the bench's threads share the cores). The operator chose A (M21.17c, TL-161) and D (M21.17d, TL-162); C, writing less per change, is deferred (TL-163, Backlog under TL-2).
  - Applied from the reviews: the control run for C (mr-review: the first run did not prove the cause); the B checkpoint's result read and checked whole; a missing clone is an error, not a new empty board, and an open failure prints SQLite's words; only a missing log counts as none; the statement finalized by `defer`, its row checked; the create parent derived from `Shape.full` and checked at comptime; counts from `Kind` and named constants; asserts; lines within 100 columns; no milestone id in the code; the doc says to make fresh clones and force the run, and to leave the variable unset otherwise.
- **M21.17c** (mr-review, STYLE.md, TIGER_STYLE.md; approved by the operator 25/11/2026, option A):
  - The writer's settings set `wal_autocheckpoint = 0`. `store.Wal` is the writer's WAL hook (`Database.wal_hook_set`): after each commit it keeps the WAL's pages and a commit count, and past `settings.wal_pages_bound` (10,000 pages) it asks for a PASSIVE checkpoint inside that commit, so the WAL cannot grow without limit while reads are short. `store.Checkpointer` runs on its own thread and connection (`settings.apply_checkpointer`), looks every 10 ms, and runs a PASSIVE checkpoint when there are new commits and the WAL has reached `wal_pages_trigger` (1,000 pages) or 1 s has passed since its last try. Only a checkpoint that folded the whole WAL counts; a reader's snapshot makes it try again when due. `server/main.zig` starts it after the store opens and stops it before the store closes. `write_probe` sets the auto-checkpoint itself in each probe.
  - Tests: the size trigger, the interval trigger, the first look folding what the migrations left, the writer's bound with no checkpointer, and a held snapshot letting the WAL pass the bound until it ends; in `sqlite`, the hook seeing each commit and a hook that checkpoints keeping the WAL small. The tests wait until the folded commit count equals the writer's; the size test first waits for the first look's fold, then holds a reader snapshot while it commits, so its second fold can only come from the size; a test of `run_due` alone needs no thread or clock.
  - Round 1: a failed or partial checkpoint counted as done, and a page-count equality missed a WAL that had started again; now `Checkpoint.complete()` and a commit count.
  - Round 2 (must-fix, STYLE.md 4.5 and 4.3, mr-review): the hook asserted that its inline checkpoint returns only OK, BUSY or LOCKED, so an I/O error, a full disk or no memory past the bound would crash the writer after its commit. Now other codes go to `on_checkpoint_failed`, which `Wal` counts and the checkpointer logs once. Also: the tests' race with a fold part-way through their commits (mr-review); the first look now folds the migrations' WAL, which the comment had claimed (mr-review, TIGER_STYLE.md); `run_due` takes the time waited; asserts; compound conditions split; blank lines around acquisitions.
  - Round 3: the writer's and the thread's failures had one log flag, so one could hide the other (all three); the fold was published before it was counted, a test race (mr-review); field defaults (STYLE.md 3.6); `start`'s error set; doc fixes.
  - Round 4: "must not move" contracts on `Store.open` (the hook holds `&store.wal`) and `Checkpointer.start` (mr-review); the bound now means past it (`pages > pages_bound`), as the prose says; the hook switches on the action; stale comment.
  - Round 5: the hook uses `errors.primary_code_mask`, now public, in place of a copy of it; `Mode.read_write_create`'s doc names the checkpointer; a paired assert.
  - Round 6 (TIGER_STYLE.md; the other two found nothing): `apply_checkpointer` states the WAL case positively, as `apply_writer` does, says why another mode is an error (another process can change the file's mode) and has a test; `checkpoint_count_writer` is a u64, as its assert would take a wrap to zero for no checkpoint; `checkpoint_count_failed`, qualifier last.
  - Round 7 (nits): the size trigger is "reaches" in the prose, as in the code; the refusal test uses a file on disk; `apply_checkpointer` after `apply_reader`; `Checkpoint.frames_wal` and `frames_folded`.
  - Round 8 (should-fix, mr-review): the first look waited a full interval, so after a crash a commit in the first second would fold the leftover WAL (117 MB in M21.17b) inside that commit, the very outlier this item removes; now the first look is due at once, and the migrations test proves it with a 1 h interval. The checkpointer's cache was SQLite's default (about 2 MiB) and not counted: now `cache_kib_checkpointer` (256 KiB, as a checkpoint copies frames through its own buffer), read back in a test, and `Checkpointer.memory_kib_max` (cache and stack) is asserted in `api.limits` within the reserve. Nits: one named constant for SQLite's default pragma in `write_probe`; `pages_commit_max`; a second assert in the hook.
  - Round 9 (should-fix, mr-review and TIGER_STYLE.md): no test proved that a look below the trigger waits for the interval, so a checkpointer folding after every commit would have passed; now a direct test of `run_due`. `@divExact` for the stack's KiB. Decided (round 9's design point, option (a)): the hook is set in `open_writer` right after the writer's settings, before the migrations, so the bound covers the migrations' commits too, not only later ones. Nits: a redundant assert in `api.limits`; named bounds in the tests, and the held-snapshot test checks the WAL starts again; `autocheckpoint_off` in `write_probe`.
  - Round 10 (should-fix, mr-review): the size test could pass with a broken size trigger, as the first look's fold could do its work; it now waits for that fold first and expects a second. The bench figures live only in `settings`; a reflowed doc; why the hook test's bound is 4 pages.
  - Round 11 (should-fix, mr-review): the first look came after a 10 ms pause, so a change in that window could still fold a crashed server's WAL inside its commit; now the pause follows each look (the loop's continue expression). The hook expects only OK and BUSY, as `error_from_code` does (LOCKED needs a shared cache, which no connection uses); `checkpoint_count_writer`; tests lower the bound before a checkpointer starts; `test_insert_count`.
  - Round 12 (should-fix, mr-review): the size test expected exactly two folds, but a look that read the commit count before the last commit folds once more with nothing left, so it could fail under load; now at least two, all after the first from the size (the interval is an hour). Nits: the two bound tests test `Wal`, so they moved to `Wal.zig`, with their helpers in `store.testing`; "other than Busy" in the hook's and `Wal`'s docs; `checkpoint_passive` asserts no open transaction; `start` asserts the interval is longer than the pause.
  - Round 13 (nits only; mr-review passed, STYLE.md found nothing): two doc comments reflowed; `testing.tickets_make` names its tickets "Ticket" and asserts a count; `testing.snapshot_hold` asserts a reader, gives the read back on a failure (`errdefer`) and asserts the snapshot is held; the size test's fold check inlined, as its helper had one caller.
  - Round 14 (one nit, TIGER_STYLE.md; mr-review passed, STYLE.md found nothing): "24 of the 26,400 sends", an exact count. Committed after this round.
  - Round 14 (nits; mr-review passed): `thread_stack_bytes` private; the hook asserts its checkpoint never gives MISUSE, as `error_from_code` does. Declined (STYLE.md nit): an `errdefer` rollback after `snapshot_hold` in two tests, as those tests roll back explicitly and then go on, so a later failure would roll back twice and panic; the store's close rolls back an open read anyway.
  - Round 15: STYLE.md and TIGER_STYLE.md found nothing; mr-review passed with two nits, both kept as they are: `filename().?` beside the comment that says why it is never null, which acts as `orelse unreachable` does; `--check` also starts and stops the checkpointer, which proves the server can start on the file (accepted in round 7). The gate's rule is met: the round found nothing new to fix.
  - Rebased onto M21.17d (9b3c566): `run` stops the server, then the checkpointer, then closes the store. A real server given SIGTERM after a change exits 0 and leaves no WAL.
  - Kept: the checkpointer opens with `.read_write_create`, as no read-write mode without create exists and the file is open in the store; the folded count starts one short of the commit count (documented), so the first due look folds the migrations' WAL; above the trigger, a snapshot held by a reader makes it try every 10 ms (each read is one short transaction); the nested guard for the writer's failure log (TIGER_STYLE.md, over a STYLE.md nit to merge it).
  - Not deployed to 4180 until M21's gate passes and the operator signs off M21.
- **M21.17e** (mr-review, STYLE.md, TIGER_STYLE.md; decided by comms 26/11/2026 within D-2; commit e736599):
  - `--clients` defaults to 10. The comptime rate asserts pin the default at 400 reads and 40 changes a second.
  - Round 1: the 50-client pacing test still called itself the load mix (mr-review, TIGER_STYLE.md). Now one helper (`test_expect_rates`) with two tests: the default clients (400 and 40, at most one change a slot) and 50 clients (2,000 and 200, 4 or 5 a slot), kept because `--clients 50` is still a valid run. The doc uses the design's words.
  - Round 2 (TIGER_STYLE.md, mr-review nits): asserts in the helper on the client count and the expected bounds; field names with the qualifier last; the helper above its tests, named like `test_expect_places`; the doc comment in three sentences.
  - Round 3: nothing new. Kept: one doc comment above both defaults, the two test names, and a per-slot minimum of 0 that states the expectation.
- **M21.18** (mr-review, STYLE.md, TIGER_STYLE.md):
  - `server/BRIEF.md` names the bench (what it builds, runs and reports, its flags and defaults, the build modes, the files' sizes and the free-space check, the write-path probe), the checkpointer and the writer's bound, and the `test-bench` step; `server/MILESTONES.md` and design section 10 give M21's condition (measured at 10 clients, the one miss); design section 4 "Measured" holds the 60 s 10-client run as the measurement, with the 20 s, 25-client and 50-client runs beside it.
  - Round 1 (all three): "proves" became "measures"; the measured server is ReleaseSafe, not "speed-built"; the files' size is measured and the free-space check's 6.8 GB estimate given; the checkpoint bullet no longer contradicts the writer's bound; the store module lists `Wal` and `Checkpointer`; section 4 gains the file sizes, the re-read time, the one-level times, the middle move and both servers' memory, each from the 60 s run; the re-key rewrites 999,999 keys; long sentences split. Two decisions: the "Done when" says "measures, with any miss recorded" (the agent, from D-2), and the measurement is a 60 s run with the default at 10 (comms, option 1).
  - Round 2 (must-fix, mr-review): the load has 10 change kinds, not 13 (13 counts the reads too), so the measured run met 9 of 10 and the 20 s run 7 of 10; the earlier tables and the TL-90 comments said 13, now corrected here and on TL-90. Also: "most kinds", not "every kind", show stalls (9 of 13 load kinds reach 10 ms); the 50th percentiles are 0.4 to 1.6 ms; the comparison table gives targets and verdicts again; "the move to the middle"; "with only `--dir`"; the checkpointer's 512 KiB is of the 24 MiB spare; held-up sends defined, with why 24 of about 26,400 leave the load as decided; the reports' folder named; one unit for sizes (GiB, MiB); why the stalls matter to M22; the one-level file is 119.8 MiB.
  - Round 3 (must-fix, mr-review and TIGER_STYLE.md): `schedule`'s p99 is its third-slowest send of 267 (nearest rank), not "the slowest of its slowest three". Also: the ticket's Goal says "measure" and 10 clients; 999,999 sub-tickets under one ticket; WAL sizes in KiB and MiB (119 KiB a change, the 3.9 MiB checkpoint at 1,000 pages), and design section 3's row no longer says no change folds the WAL in its commit; where the report copies come from; the free-space estimate is about 6.4 GiB; a relative `--dir` is read from `server/`; "a report every run"; 57.6 ms; the one-level size as the report prints it (119.7 MiB, rounded down).
  - Round 4 (should-fix, mr-review and TIGER_STYLE.md): design section 3's checkpoint bullet in MiB too (3.9 and 39 MiB); section 10's M21 row names the checkpoint and the stop, as MILESTONES does. Nits: "How tests check each target"; the run's bench code (4918bfa, before M21.17e) named; the exact "Measured" heading; the Goal says the load runs on the full board and the one-level case on the other; "measures" in seam 3; notes on plan items M21.6, M21.12 and M21.13 where the built values differ.
  - Round 5 (should-fix, TIGER_STYLE.md; mr-review passed): M21.17e made only `--clients` a new default (`--seconds` was already 60). Nits: "The bench report records" in section 10's row; the start-up, memory and re-key figures named as the 50-client run's; "a test checks each one" in design section 1; lines re-wrapped.
  - Round 6 (should-fix, TIGER_STYLE.md; mr-review and STYLE.md passed): the 0.4 to 1.6 ms 50th percentiles are the load kinds' (the re-read and the one-level moves differ). Nits: BRIEF says the writer's bound "happens only if the checkpointer falls behind"; one statement of the M21.17e default in section 4; section 4's "Other measurements" names memory and the re-read. Left for the operator, raised by the spec-review as judgement calls on text that passed earlier rounds: some long sentences and phrasal verbs, "checkpoints" beside "folds", and, applied: "the move to the middle" everywhere, and "comms" defined in the ticket.
  - Round 7 (must-fix, TIGER_STYLE.md; mr-review passed): section 4 gave the store alone (M21.17b) change p99s of 0.5 to 0.7 ms; the probe's second run gave 0.36 to 0.61 ms for four kinds and 3.95 ms for `comment_add`, and "the checkpoint off" there meant no checkpoint at all; corrected. Also: the bench exits 1 on any missed target (a p99, a failed send, start-up or memory), not only on a p99; design section 1 says M21 measures the targets; the D-2 follow-up states its choice, not "option 1"; "missed its 5 ms target (p99 9.11 ms)"; "the two files' sizes"; "under one ticket"; the re-read sentence split; "comms" defined at its first use; a paragraph re-wrapped.
  - Round 8 (must-fix, TIGER_STYLE.md; mr-review passed): `comment_add` writes a roll-up row and a `comment_total` update for its ticket and each ancestor, 16.5 of each on average over the probe's random tickets and up to 32, not "about 32 roll-up rows" (the M21.17b record above keeps its own words). Also: an operation with a target and no times is a miss too; the BRIEF's re-read sentence said once; the probe's file names; the D-2 follow-up says its choice once; wraps.
  - Round 9 (nits only; mr-review passed, STYLE.md found nothing): "The store alone" as its own bullet, with the four change kinds named and why it is there; one name, "load mix" (design target row, section 4 step 3, the ticket's Goal); "SSE delivery"; "a full board" in BRIEF; "the measurement" in the seams; how to force the probe's run; a wrap.
  - Round 10 (should-fix, TIGER_STYLE.md; mr-review and STYLE.md found nothing): plan item M21.10 notes the default's rates (400 and 40 at 10 clients). Nits: "SSE delivery" in the D-2 follow-up; "differs from run to run" (not "moves", beside the move kinds); why 999,999 (the limit counts the parent); the page size at its first use in BRIEF; wraps.
  - Round 11 (should-fix, mr-review and TIGER_STYLE.md; STYLE.md found nothing): design section 3 said the bench re-keys 1,000,000 tickets; now 999,999, with its 4.05 s. The comparison table names its server code (2535782). Nit: "bench code of 4918bfa". For the gate (code, outside this item): four bench doc comments still say "load test mix" (`Arguments.zig`, `Mix.zig`, `bench/root.zig`).
  - Round 12 (should-fix, TIGER_STYLE.md; mr-review passed, STYLE.md found nothing): the comparison table's sentence names its four runs; the D-2 follow-up says which values are p99s and which server each start-up and memory value is for. Nits: design section 11 keeps the operator's 23/11/2026 wording with a note on the built value; a wrap.
  - Round 13 (nits only; mr-review passed, STYLE.md found nothing): "p99" on the change values in the D-2 follow-up; a paragraph break. Kept: the headline result in several files, each now the same.

## Gate

Scope: the M21 commits fa1084e (M21.1) to d775530 (M21.18) and the two fixes made during M21, 4a46ac9 (an idle connection frees its request thread after 1 s) and 9edf893 (a stream's reconnect wait). Each round runs mr-review, STYLE.md and TIGER_STYLE.md, each in its own subagent, over all of that code.

- **Round 1** (26/11/2026). mr-review: no must-fix in the server's runtime paths; should-fix in the bench's error paths: a failed check after `ServerProcess.stop` killed an undefined child; `Child.kill` waits forever for a server that blocks SIGTERM in start-up; a failed one-level case lost the load run's report; the stop-signal test could abort the test binary; "load test mix" and "122 KB" in code comments. Nits: two timing bounds in tests that load can break; the report's "builds a new file" is only possible; `--check` starts the checkpointer (kept, with a comment). STYLE.md (6 should-fix, 7 nits): free functions that belong to `Pacing.Moments` and `Client.Answer`; the event listener ended silently on an error; a malformed `content-length` read as none; the probe both printed and returned an open failure; two trivial `init`s; a one-function file; guard clauses in `apply_writer` and `apply_checkpointer` (STYLE.md wins over the earlier TIGER_STYLE.md if/else shape, as its preface says); a sentinel maximum in `Histogram`; asserts on files from outside; the checkpointer's `commit_count -% 1` sentinel. TIGER_STYLE.md (1 must-fix, 8 should-fix, 9 nits): `verdict_measured` takes two `u64`s; constants without a type; plain divisions; unpaired asserts; library defaults; a discarded `close`; swappable path parts; functions without asserts; names without units; a non-exhaustive switch; probe names; store names in `_milliseconds` beside the server's `_ms`. The spec-review also asked for the measured numbers on this ticket (below) and named duplications as judgement calls.
  - Fixes, in three commits: cf795db (chunk 1, the bench's error paths: `ServerProcess.abort` with SIGKILL on every error path, errdefers that end at `stop`, the report kept when the one-level case fails, a stop-signal test that cannot abort the binary, wording, two test bounds, comments); 52b460c (chunk 2, STYLE.md: methods on `Pacing.Moments` and `Client.Answer`, the listener logs its error, a malformed content-length is an error, the probe's open, field defaults in place of trivial `init`s (the Debug test binary grows by about 9 MB; ReleaseSafe does not), `socket.zig` folded into `Client.zig`, guard clauses and one journal-mode check in `settings`, `Histogram.duration_max`, a kept file with two totals rows is not kept, the checkpointer without its sentinel: it folds the opened WAL until one complete checkpoint has); 0205944 (chunk 3, TIGER_STYLE.md: `Measurement` for `verdict_measured`, typed constants, divisions with intent, paired asserts in `api.Client`, explicit spawn options, `listener.deinit`, one shared `path_join`, asserts, names with units, an exhaustive `Choice.kind`, probe names and an enum, named test arguments, `_ms` in the store, doc comments, `Cursor.length`). The duplications the spec-review named are fixed in chunk 4 (the operator's standing rule, 25/11/2026: same job, one implementation; relayed by comms after the agent had first deferred them): one `serve` in `bench/main.zig` for both cases; one `Client.request_open` for the client, the start-up probe and the event streams (the stream request now also sends `Connection: close`, which the server ignores); one `Histogram.microseconds_since`; `Shape.childless_parent` for the mix and the probe; `Board.comments_per_ticket` and `top_column_count` for `files.spot_check`; one INSERT text per table in `seed`; one `api.Server.argument_number_parse` for both executables' arguments; `Modules` built from `Libraries` in `build.zig`; `api.Client.options_set` takes both timeouts at once, and the bench sets its read timeout through `api.Client.timeout_set`. Not the same job, so not merged: `load.zig`'s switches on `Mix.Choice`, each a different attribute (method, path, body, kind, size change); `board.Id` and `api.column_cursor` parse digits with no leading zeros, a different rule. `answers.begin` after `sent_at` stays, as M21.17a accepted the lock wait in the time. `zig build test`: 433 of 434 pass, the write probe skipped.
- **Round 2** (26/11/2026, over round 1's four chunks, d775530 to 2b09831). No must-fix. mr-review: a failed wait in `ServerProcess.stop` left the server running; `port_free` written twice in M21 (the bench and the server's stop-signal test); the checkpointer's first-fold flag duplicates `checkpoint_count >= 1` (STYLE.md and TIGER_STYLE.md too); the report said "not run" for a one-level case that ran part-way; nits: one wording left over, `timeout_set` public with a raw option. STYLE.md: `argument_number_parse` in the HTTP `Server.zig`; `serve` takes `Arguments` only one case reads; nits: `microseconds_since` in `Histogram` (kept, with the reason in its doc), `abort` as a method, a named default wait. TIGER_STYLE.md: `request_open` and `timeout_set` take swappable arguments; `column_count` is a per-column maximum; nits: an assert in `serve`, "sqlite" printed as "on", a test constant's type. Added under the operator's rule (same job, one implementation): the api and mcp TCP tests set read timeouts with their own code, older than M21; they now use `api.Client.timeout_set`.
  - Fixed in d373aba (round 2's fixes).
- **Round 3** (26/11/2026, over d373aba). No must-fix. mr-review: round 2's kill on a failed wait in `ServerProcess.stop` never ran, as Zig 0.17.1's `Child.wait` clears `child.id` on every return; `stop` now ends and collects the server by the pid it holds (`pid_abort`, sharing `pid_kill` with `child_abort`). Same job, one implementation: `api.Client.option_set` is public and the api TCP tests and a `Streams` test set their socket options through it, their own copies deleted. Nits (STYLE.md, TIGER_STYLE.md): `abort`'s doc said it does nothing after `stop`, true only after a failed one; `Case.one_level`'s doc says it is a count; `timeout_set` shows its division intent.
- **Round 4** (26/11/2026, over 07d85a9). No must-fix; STYLE.md found nothing. mr-review: `api.Server.listener_open` still set `SO_REUSEADDR` with its own `setsockopt` (older than M21, the last copy beside `api.Client.option_set`; same job, one implementation), now through `option_set`; `child_abort` had the failed-wait gap that round 3 fixed only in `stop`: it now collects by pid (`pid_collect`, shared with `pid_abort`). No test reaches these paths, as only a failed `Child.wait` does; they rest on reading Zig 0.17.1's std, recorded here. TIGER_STYLE.md: asserts in `pid_abort` and on `waitpid`'s result; `stop`'s and `abort`'s docs no longer claim more than the code does; top-down order (`child_abort`, `pid_abort`, `pid_collect`, `pid_kill`); one name for the test socket's handle.
- **Round 5** (26/11/2026, over e1c74cb). No must-fix. mr-review and TIGER_STYLE.md: the `abort` doc still claimed a retry on a path where `child.id` is already cleared; now it names the one path that retries (`stop`'s `SIGTERM` and the `SIGKILL` after it both failed); the `stop` doc says it acts when the signal or the wait fails. TIGER_STYLE.md nits: `pid_collect` logs "waitpid failed", unlike `child_abort`'s "wait failed"; an assert on `child_abort`'s pid. STYLE.md (rules 1.1, 2.3): `option_set` and `timeout_set` act on a raw socket handle and now serve the listener and the tests, not only `Client`: they move with `Direction` to `api.socket`, a namespace for socket options.
- **Round 6** (26/11/2026, over 0970a3f). No must-fix; TIGER_STYLE.md found nothing. STYLE.md (rules 1.1, 2.3): round 5 moved only part of the socket helpers: `options_set`, `Timeouts` and `send_flags` act on raw handles too (the stream pool's sockets) and now live in `api.socket`, `options_set` first. mr-review nit: `api/test_tcp.zig` no longer imports `Client`, which it stopped using.
- **Round 7** (26/11/2026, over aa7bf57). No must-fix. All three found the same leftover: `api/Streams.zig` still imported `Client`, unused since the move (deleted). Nits (mr-review, TIGER_STYLE.md): `api.socket`'s module doc names the write flags too; the types stand together before `send_flags`; `options_set`'s doc no longer describes the stream pool, whose reason for setting the timeouts again moved to its call site in `Streams.slot_join`.
- **Round 8** (26/11/2026, over 185deda). No must-fix; STYLE.md found nothing; mr-review passed and found no unused import left in the 71 files the gate touched. TIGER_STYLE.md: the comment moved to `Streams.slot_join` said what, not why: it now says the one stream thread must be held by a stuck client for less than a request's timeout, and that the read timeout takes the same value only because `options_set` sets both. Nits (both): `slot_join`'s doc names its socket options (`socket.options_set`) and the `retry` field; `send_flags`' doc describes flags, not a yes or no.
- **Round 9** (26/11/2026, over 2489004). No must-fix; STYLE.md found nothing; mr-review passed. TIGER_STYLE.md: the new comment said "the pool never reads", but `slot_gone` peeks; it now says the pool never waits on a read. Nits: `send_flags`' doc states the real condition (no `SO.NOSIGPIPE`), not the OS; the round 8 line above named "both timeouts" for a doc that names the socket options. mr-review (TIGER_STYLE.md, assert relationships): `Server.start` now asserts at run time that the stream write timeout is below the socket timeout, which only the constants in `api.limits` checked before.
- **Round 10** (26/11/2026, over 3731382). Nothing new: mr-review passed (the new assert holds for every caller of `Server.start`), STYLE.md and TIGER_STYLE.md clean. The review rounds are done.
- **The gate's bench run** (design section 4: the bench runs at every gate). Defaults (10 clients, 60 s), main 3731382, report `report-gate-3731382.txt` in `~/wrk/devex/kanban-bench/`. Reads p99 1.78 to 3.13 ms, met; 7 of 10 change kinds met (1.08 to 4.79 ms); missed: `schedule` 7.56 ms, `move_near` 6.83 ms, `ticket_create` 6.57 ms, each by its slowest few sends (largest times 10.5 to 13.0 ms); no failures; SSE delivery 0.07 ms; re-read 5.69 ms; one-level targets met (next page 9.38 ms, just under 10); move to the middle 22.46 ms, re-key 4.39 s (recorded); start-up 0.659 s and 0.022 s, memory 38.2 and 218.9 MiB, met. Against the measurement in design section 4 (only `schedule` missed), the kinds that miss changed again, as TL-166 describes; the largest times are lower (reads up to 19.6 ms, not 57.6). Gate passed on 26/11/2026; M21 waits for the operator's sign-off.
- **Sign-off** (26/11/2026). The operator signed off M21, with the gate's misses recorded as decision D-2 allows (`schedule`, `move_near` and `ticket_create` over 5 ms by their slowest few sends; TL-166 tracks the rare stalls), and approved the deploy of M21.17c and M21.17d to 4180 (the server binary only). M21 is resolved.

## Fixes outside the plan

- **Idle connections hold request threads** (TL-109, approved 25/11/2026, decided by the communication agent). A connection that sends nothing held one of the request threads until the 10 s read timeout. With 8 idle connections on the default 8 threads, a real request waited 9.90 s; with 4, 0.02 s. Zen opens such spare connections, all at once after a server restart, so its page stalled for 10 to 15 s. Fix: a new connection's first read waits `limits.first_byte_timeout_ms` (1 s); once the first byte has come, the rest gets the usual 10 s. Two TCP tests: an idle connection on a 1-thread server, then a request that waits about 1 s (at least 0.5 s, under 2 s) while the idle client gets no answer; and a head that pauses 1.5 s after its first byte, still served.
  - Reviews (mr-review, STYLE.md, TIGER_STYLE.md): STYLE.md found no rule broken. Must-fixes applied: comptime asserts that the first-byte timeout is at least 1 ms and under the socket timeout, and that the pause test's 1.5 s stays under the socket timeout; the idle test checks the idle client's closed connection and a lower bound on the wait. Applied too: the stale texts (limits, `Client`, `Server.Options`, the design's timeouts, BRIEF.md); no sleep before the request (the queue is first in, first out); the test named for what it shows; `first_read_timeout_ms` for the local; no pending timeout when the first read already has the full time; no assert right after the line that makes it true. Kept: `read_timeout_pending_ms` as named, and a client whose first byte comes after 1 s gets a closed connection with no log, as a spare connection is no fault.
- **A stream's reconnect wait** (TL-114, approved 25/11/2026 once confirmed, decided by the communication agent). After a server restart Zen took 15 s to reload the page, Chromium 3 s: when the stream drops, the browser's `EventSource` waits its own reconnect time, and the server sent no `retry` field. work-3256 confirmed it with a proxy that added `retry: 1000` to each stream: 930 ms in Zen, against 15,038 ms. Fix: a joining stream gets its head and then `retry: <limits.stream_retry_ms>` (1,000 ms) in one send. Test first: the TCP helper `events_open` reads the head, then expects exactly `retry: 1000\n\n`; every TCP stream test goes through it.
  - Reviews (mr-review, STYLE.md, TIGER_STYLE.md): STYLE.md found nothing. Must-fixes applied: comptime bounds on `stream_retry_ms` (at least 100 ms, so no tight loop; under the heartbeat), and `connection_queue_count >= stream_count_max`, as every stream's browser reconnects at about the same moment after a restart and a `503` ends an `EventSource` for good. Nits applied: `head_text` stays the HTTP head, with `retry_text` and `join_text` (one send) beside it; the test comment names the limit and keeps the bytes as an independent check; `events_open`'s doc; design §5 names the field. Not changed: the M19 issue file's contract text (an older record).

## The build cache

On 25/11/2026 `server/.zig-cache` was 24 GB, which left 2.7 GB of disk. The cause was 1,856 old build outputs of about 13 MB each in `o/`: each source edit builds a new set of test binaries (each links SQLite and Tracy), and Zig never removes the old ones. The tests' temporary files (`tmp/`) were only 17 MB, and the bench keeps its large files in `--dir`, outside the cache. A clean build with every test is 178 MB; each edit then adds about one set of test binaries (up to about 150 MB). To keep it small, the agent deletes `server/.zig-cache` after each milestone gate, and before a full-size bench run, after telling work-3256 (whose `npm test` builds `server/`).

## Comments
