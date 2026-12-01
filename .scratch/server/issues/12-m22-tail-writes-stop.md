# M22: tail, writes and stop

Type: task
Labels: wayfinder:task
Mode: HITL
Status: resolved (signed off by the operator, 01/12/2026; deployed to 4180 the same day at 903d9cc)
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: 09 (M21, signed off 26/11/2026)

Takes in three Backlog tickets: TL-166 (rare 10 to 58 ms stalls), TL-163
(write less per change) and TL-164 (stop hangs if no wake connect).
Board: milestone TL-168; plan items M22.1 to M22.10 are TL-169 to TL-178.
The board cannot move a ticket to another parent, so the three stay under
TL-2, each with a comment naming TL-168.

## Goal

Make the server's tail as steady as its median, on the full-size board
under the bench's load mix:
- Find why every request kind has rare sends of 10 to 58 ms while its p99
  is 1 to 3 ms (TL-166). Fix that cause, not a symptom.
- Find which b-trees make up the 122 KB that each change writes to the
  SQLite log (TL-163), and write less.
- Make `Server.stop` end without a wake connection (TL-164).

Each fix starts from evidence. The diagnosis items come first, and each fix
item is written only after its diagnosis, with the operator's sign-off.

## Done when

- The cause of the stalls is named on TL-166, on this ticket and in design
  section 4, with the evidence that decided it (M22.3).
- The stall fix that the operator chose after M22.3 is in. Three default
  bench runs in a row (10 clients, 60 s) meet every p99 target, and no
  send of any kind takes more than 20 ms. If M22.3 shows the cause is
  outside the server (the bench's own threads), the fix is in the bench and
  this condition stays the same.
- The write probe shows the log bytes per change by b-tree, before and
  after (M22.5). The average over the probe's change mix on the full-size
  board is at most 61 KB (half of 122 KB), measured on the schema without
  M22a's search index (approved 26/11/2026; M22a measures its index's own
  write cost).
- `Server.stop` ends within 1 s when no client connects, with no wake
  connection; a test shows it.
- `zig build test` passes.
- The gate is passed: `mr-review`, `STYLE.md` and `TIGER_STYLE.md`, each in
  a separate subagent, until a round finds nothing new. The gate's bench run
  at defaults meets the conditions above. M22 is resolved only after the
  operator signs it off.

## Test seams (approved 26/11/2026)

1. **Pure functions** (the bench's choice of slow sends, the grouping of
   log frames by b-tree): tests with known inputs and hand-worked answers.
2. **The checkpointer's slow-checkpoint count**, through the store: a
   small store with the threshold at 0 counts each checkpoint.
3. **The schema change** (if M22.6 makes one): a small board on migration 6
   migrates and passes the store's counts check, as each migration has.
4. **The stop**, over TCP: a server on a free port stops within 1 s with no
   client and no wake connection.

The full-size runs are measurements, not unit tests, as each takes minutes
and gigabytes.

## Evidence that decides the stall fix (M22.3)

The candidates from TL-166, and what would show each one:

| Candidate | Evidence for it | Fix it points to |
|---|---|---|
| The checkpointer's PASSIVE checkpoint competes for the disk with the commits | Most stalls (at least 80%) fall inside a checkpoint logged by M22.2; with the checkpointer held off (the experiment build), the stalls stop | Smaller, more frequent checkpoints, or a different `synchronous` for the checkpoint: chosen in M22.4 |
| The operating system pauses threads, as the bench's 10 client threads share the 10 cores with the server | Stalls hit several clients in the same few milliseconds with no checkpoint; they stay at 1 client sending the same rate, or drop when the clients run at a lower priority | A bench change (client priority, or fewer client threads at the same rate), not a server change |
| Page-cache misses on the 5.5 GB file | Stalls come mostly from reads and from the first touch of a page; a second run on a warm system file cache, or a larger SQLite cache, cuts them | A larger cache, or memory-mapped reads: chosen in M22.4 |
| A slow change holds the one writer, and the changes queued behind it wait | Change stalls follow a slow change (often `comment_add`) by less than its time; reads do not stall at the same moments | The write-size work (M22.5 to M22.8) is the fix |

If the evidence names none of these, M22.3 reports what it shows and the
operator decides the next step.

## Plan

1. **M22.1 Slow sends in the bench report.** One function in the bench that
   keeps each send over 5 ms: its kind, client, wall-clock start and time.
   The bench writes them to `slow-sends.txt` in its `--dir`. Test with known
   samples.
2. **M22.2 The checkpointer logs a slow checkpoint.** One function: a
   checkpoint over 5 ms is counted and logged at info, with its wall-clock
   start, its time and its pages. The wall clock lets M22.3 line the log up
   with M22.1's file. Test through seam 2.
3. **M22.3 Diagnosis of the stalls (no code).** Three default runs on the
   full-size board, then the experiments in the table above: the
   checkpointer held off (a build that is not committed), 1 client at the
   same rate, the clients at a lower priority, a second run on a warm cache.
   Record the runs and the cause on TL-166 and on this ticket. work-web and
   work-decisions are told before each run.
4. **M22.4 The stall fix.** Decided by the operator on 26/11/2026, after
   M22.3 (option 1 of three): the bench opens each client's next connection
   ahead of its send and times from the moment it sends the request. The
   server does not change. Test with known moments: a send's time starts at
   its send, not at its connect.
5. **M22.5 Log bytes by b-tree in the write probe.** One function: after
   each change kind, the probe reads the page numbers of the new log frames
   and maps them to their table or index through SQLite's `dbstat` table.
   This needs `SQLITE_ENABLE_DBSTAT_VTAB` in the build (part of the SQLite
   source already built; no new dependency). Test with a small board, where
   a ticket rename writes to the `ticket` b-tree.
6. **M22.6 The write-size fix.** Written after M22.5, as one or more items.
   *Needs operator sign-off: likely a schema change (migration 7).*
   Candidates, to be checked against M22.5:
   - `comment_total` out of the `ticket` row into its own narrow table, so
     that a comment's 16.5 ancestor updates (on average) do not rewrite 16.5
     wide ticket pages;
   - the `comment_rollup_comment` index dropped, with the roll-up rows of a
     removed comment deleted along its ancestor chain (at most 32 keys);
   - `updated_at` and other columns that each change writes on each
     ancestor, if M22.5 shows them.
7. **M22.7 Stop without a wake connection: the test.** Seam 4: a server
   with no client stops within 1 s. It fails today only when the wake
   connects fail, so the test also checks that the server took no
   connection during its stop.
8. **M22.8 Stop without a wake connection: the accept wait.** One function:
   the accept thread waits for a connection with `poll` and a 100 ms
   timeout, and sees `stopping` at each timeout. `Server.stop` makes no
   wake connection, and the three-connect code and its log lines go.
9. **M22.9 Docs.** Design section 3 (any schema change), section 4 (the
   cause, the new numbers), section 10 (M22's row; live updates become
   M23), `server/BRIEF.md` and `server/MILESTONES.md`.
10. **M22.10 The gate.** The three reviews until a round finds nothing new,
    and the gate's bench run at defaults.
11. **M22.11 Probe E: the long tail of single changes** (added 30/11/2026 at
    the operator's choice, after the gate's run 1 stalled on a `description`
    change and a `comment_add`). One function in the write probe: on a
    clone of the full board, 1,000 `description` changes and 1,000
    `comment_add`s, each timed, with the log frames it wrote and the search
    index's segment rows before and after. It prints the ten slowest, and
    for each whether the segment rows fell (an FTS5 merge). Test with a
    small board. With it, probe D runs again on a clone (no code): the
    bytes a change writes with the search index.
12. **M22.12 Probe F: one-level page reads at two page sizes** (added
    30/11/2026 at the operator's choice, after `one_level_page` missed in
    all three gate runs). One function in the write probe: on a clone of
    the one-level file at 1 KiB and a `VACUUM INTO` copy at 4 KiB, the
    one-level bench's page reads, timed, with p99 and the longest, and the
    read's query plan. Test with a small one-level board. Changed at the
    operator's choice (30/11/2026, from mr-review): a third file, a packed
    copy at 1 KiB, so the clone against it shows the bench's wear on the
    file and the two copies show the page size; the reads go through the
    store's own reader (`list_column`), and the plan shown is the next-page
    query's (the page's other reads are key lookups).

The fixes these two show come to the operator as decisions, then as items.

Decided by the operator on 30/11/2026, after M22.11 and M22.12: the FTS5
merges move off the write; the slow `comment_add`s are proven before any
fix; the one-level misses are decided with them (do cold disk reads count
against M22's targets?). Items approved the same day:

13. **M22.13 Probe E counts cache misses.** One function in the SQLite
    wrapper: the connection's cache misses (`sqlite3_db_status64`,
    `SQLITE_DBSTATUS_CACHE_MISS`), tested on a small board; probe E prints
    each kept change's misses. One timed run on a fresh clone. Its result
    goes to the operator as the cold-read decision.
14. **M22.14 Migration 11: FTS5 automerge off.** `ticket_search`'s
    `automerge` set to 0, so no change runs a merge; the test reads it back.
    FTS5's `crisismerge` (16 segments on one level) still merges inside a
    change, so M22.15 keeps every level under it.
15. **M22.15 Bounded merge steps off the write.** The checkpoint thread
    runs `INSERT INTO ticket_search(ticket_search, rank) VALUES('merge', -N)`
    after each checkpoint, a small page budget N, so a change waits at most
    for one short step. Tests: segments stay bounded under many changes; a
    search still finds every row. N chosen from a timed measurement and
    recorded.
16. **M22.16 Docs.** Design section 3 (the merge steps, migration 11),
    section 4 (each miss's cause and what is established), `server/BRIEF.md`
    and `server/MILESTONES.md`.

Decided by the operator on 30/11/2026, after M22.13 (the slow
`comment_add`s are not cold reads, and their cause is not found; the
one-level misses are cold reads):

13b. **M22.13b Probe E names each change's longest statement.** One
    function in the SQLite wrapper: a hook on each finished statement
    (`sqlite3_trace_v2`, `SQLITE_TRACE_PROFILE`; SQLite times it to the
    millisecond), tested on a small file; probe E keeps each change's
    longest statement and its time, and prints them for the slowest. One
    timed run. Its result goes to the operator as the comment-add fix.
17. **M22.17 The one-level phase warms its file.** The bench walks the
    one-level column once, untimed, before it times the one-level reads,
    as the board phase is warmed by its load; design section 4 records the
    cold first read (up to about 20 ms) as a known start-up cost.

Decided by the operator on 30/11/2026, after the control run: keep M22.14
and M22.15 as planned, then the gate (a flush stall that remains comes back
with numbers); the old probe copy (`probe-pages.db`, 5.4 GB) and the v7
one-level board deleted (free disk 9.2 to 15 GB); after migration 11 the
bench's v10 files are renamed to their v11 names and migrate as the server
opens them, which tests the upgrade a live board takes, in place of a
9 GB reseed; the migration's `.before-11` copies (about 9 GB) take free disk
to about 6 GB for a few minutes and are deleted right after, before any
timed run (operator, 30/11/2026).

Then the gate (M22.10) again in full: the three reviews from round 1 over
all new code, and three default bench runs.

## Item reviews

- **M22.1 Slow sends in the bench** (26/11/2026). New `bench/SlowSends.zig`: each successful load send over 5 ms (`targets.change_microseconds_max`) is kept with its wall-clock start, operation, client, time and whether its client's previous answer held it up; at most 4,096 are kept and the rest counted; the bench writes them to `slow-sends.txt` in `--dir` before the report. Four review rounds (mr-review, STYLE.md, TIGER_STYLE.md, each in its own subagent).
  - Round 1: the wall-clock anchor was `start`, which a send that wakes a tick early can precede (an assert, and undefined behaviour in ReleaseFast): now `SlowSends.Clocks`, read once when the senders are made, a pure mapping with a hand-worked test; a wall clock before 1970 is an error where it is read (STYLE.md 4.5); the slow check is in the caller, so a fast send takes the lock once; `Entry` is 16 bytes with a u64 wall start; the file is streamed through a 4 KiB buffer, not a heap buffer with a hand-counted bound; `Entry` before the `@This()` alias; no ticket id in code.
  - Decided: a `held` column (one stall can make a run of held-up slow sends on one client; M22.3 counts the first of each run), and only successful sends are kept (a failed one has no time; the report counts failures). Both were judgement calls the mr-review raised.
  - Round 2: same job, one implementation: the report's number printing (`Report.decimal_print`) is now `board.Decimal`, used by the report and the slow sends; `board` is the std-only module every other imports, so M22.2's server log can print through it too. Also `*const Clocks`, no `created_at` alias, `createFile` options written out, the dropped count in the log, an empty-write test, the count postcondition and a dropped-implies-full assert in `add`.
  - Round 3: `*const Decimal`; `printInt` options written out; the `catch unreachable` names its invariant; the threshold is the change target, not a second 5,000; u64 sums in the asserts; the served line prints through `{f}` with no buffers (the table keeps `print`, as it pads columns); docs claim no server use yet.
  - Round 4 (STYLE.md and TIGER_STYLE.md: no should-fix): the module doc says "the server's log" until M22.2 adds it; the slow sends are written before the report, so a failed report leaves no earlier run's slow sends that look current; nits (a comment, import order, a test helper by pointer, a named `Decimal`). `zig build test`: 479 of 480 pass, the write probe skipped.
- **M22.2 The checkpointer logs a slow checkpoint** (26/11/2026). Each checkpoint of the checkpointer over 5 ms (`settings.checkpoint_slow_ms`; `Options.slow_ms`, 0 in a test) is counted (`checkpoint_count_slow`) and logged at info: `slow checkpoint: started <Unix s> (Unix s), took <ms> ms, folded <n> of <n> pages`, through the same `board.Decimal.unix_seconds` and `.milliseconds` as the bench's `slow-sends.txt`. The bench asserts at comptime that its threshold equals the server's. Three review rounds.
  - Round 1: "over 5 ms" (strictly), as the plan and the bench say, not "5 ms or more"; a pure decision (`run_slow`) with boundary tests and a negative thread test (a 60 s threshold counts none); the decision in `run`; the two thresholds tied by a comptime assert; names; a test comment on memory order corrected.
  - Decided: the writer's own folds inside a commit (past `wal_pages_bound`) are not logged. A log of them was tried in round 1 and dropped in round 2: the plan did not ask for it, `Wal.checkpoint_count_writer` counts requests (Busy ones too), and it had no start or duration. M22.3 cannot place a stall on a writer fold from the log; a fold happens only past 10,000 pages, which the slow-checkpoint lines' page counts show, and a stall left unexplained by the other rows would make the writer's folds an item of their own.
  - Round 2: one implementation of the shared format (`Decimal.unix_seconds`, `.milliseconds`, used by the bench and the store); a wall clock before 1970 logs "started before 1970", not a 0 start; `run_slow` a method; `run` counts, `run_slow_log` only logs; `Timed` beside `Options`.
  - Round 3: `checkpoint_count_slow` (qualifier last); no aliases of the frame counts; the Decimal constructors assert that places match the unit, with tests of their own. `zig build test`: 487 of 488 pass, the write probe skipped.
  - For M22.3: the bench starts the server with its stderr inherited, so a run must send its stderr to a file to keep the server's log.
- **M22.3 Diagnosis of the stalls** (26/11/2026, no code). All runs on the M21 data (the v6 files renamed to v7 and migrated with `server --check`: 43.7 s on the full board, 1.7 s on the one-level file; the `.before-7` copies deleted), from a clean worktree of 9a0401d, at the defaults (10 clients, 60 s). The other agents paused for each run. Files in `~/wrk/devex/kanban-bench/`, named `*-m22-*`; the analysis scripts are the agent's own, not committed.
  - Three default runs (`report-m22-run{1,2,3}.txt`). Misses: run 1 `ticket_remove` 6.14 ms; run 2 `move_last` 6.25, `rename` 10.35; run 3 five change kinds (`comment_add` 12.67). Reads met (p99 1.4 to 3.0 ms); no failures. Slow sends (over 5 ms): 142, 250, 321, about 90% reads. 77 to 93% of them had two or more other clients slow at the same moment, in clusters of 10 to 15 ms that recur every 1.013 s (median gap) and drift about 12 ms later each time. Only 0 to 9% fell inside a slow checkpoint, which cover 0.9% of the time. The WAL never passed 1,689 pages, so the writer never folded it.
  - Experiments (uncommitted builds): A, every checkpoint logged: checkpoints every 1.002 s, clusters every 1.013 s, and none of 33 clusters held a checkpoint start. B, no sync on the checkpointer's connection: checkpoints 2.1 ms median (7.8 in A), clusters unchanged. C, a 3 s interval and a 4,000-page trigger: checkpoints every 3.004 s, clusters still every 1.014 s. The checkpointer and its sync are not the cause; the vendored SQLite has no `F_FULLFSYNC` default either.
  - D, two probes outside the bench and the server: a process that only sleeps 1 ms at a time was late in 2 of 39 clusters; a process reading `/api/levels/top` every 22 ms was slow in 20 of 39 (about half, as its gap is about twice a cluster). New requests stall; the machine's CPU does not. The server has 12 threads, all its own, and no 1 s timer in the server or the bench fits.
  - E, no kanban code: Python, 440 new loopback TCP connections a second (the bench's rate), the accepting side closing first as the server does. A probe's connects stalled every 1.011 s, growing from about 5 to 12-15 ms over the first 30 s, the time macOS keeps a closed socket in TIME_WAIT (`net.inet.tcp.msl` 15 s).
  - Cause: every bench request opens a new connection, as the server closes each after its answer (`respond.zig`, no keep-alive). At 440 a second, macOS's periodic TCP work, inferred to be its sweep of about 13,000 TIME_WAIT sockets (not traced: that needs root), stalls each new connection for about 13 ms once a second. A kind's p99 sits at that edge (13 ms in each second is 1.3% of sends), so which kind misses changes from run to run. Not the server's code, and not a rate one operator's page reaches.
  - The stall fix (M22.4) went to the operator with three options: the bench opens each connection ahead of its send and times from the request (recommended; the server unchanged); HTTP keep-alive in the server and the bench; or no fix, with the done-when changed.
- **M22.7 and M22.8 Stop without a wake connection** (26/11/2026; TL-164). The accept thread waits with `poll` on the listener for `accept_wait_ms` (100 ms) and looks at `stopping` after each wait; `Server.stop` makes no connection to its own port, and the three-connect wake and its log lines are gone. A stop now waits up to 100 ms for the accept thread (the api tests went from about 9 s to 10 to 13 s). One commit for both items: the M22.7 test counts the connections the accept thread takes (`accepted_count`), and on the old code it counts the wake connection, so a commit of the test alone would fail. Three review rounds.
  - Round 1: one pause for a failed wait and a failed `accept` (`accept_pause`), with `accept_wait` returning its error; the two `stopping` checks that existed for the wake connection removed, so a client accepted during a stop is queued and served; a comptime assert that the wait is at least 1 ms (0 would spin, a negative wait has no end); the test stops through a watched thread, so a hung stop fails the test.
  - Decided: the listener stays blocking. TIGER_STYLE.md's review named a race as a must-fix: a client that resets between `poll` and `accept` could leave `accept` blocked. The mr-review checked it on this Mac: the reset connection stays in the accept queue and `accept` returns at once. A non-blocking listener is not possible here anyway: Zig 0.17.1's `accept` takes `EAGAIN` for a bug (`std/Io/Threaded.zig`, `errnoBug`), and on macOS an accepted socket inherits the listener's mode. A new test, "a connection reset before accept does not block accept", holds the behaviour on the system it runs on, and `accept_wait`'s doc gives the reason.
  - Round 2: the `revents` assert covers only `POLL.NVAL` (STYLE.md 4.5 over a TIGER_STYLE.md suggestion: the socket's other flags are its own state, which `accept` reports); one `server_stop_within` for both stop tests; a named 1 s limit; comments.
  - Round 3 (mr-review passed): the 1 s limit tied at comptime to ten accept waits; an `errdefer` and an allowed-error check in the reset test; comments. `zig build test`: 265 of 266 pass in the run that rebuilt (the write probe skipped).
- **M22.5 Log bytes by table or index** (26/11/2026; TL-163). Probe D in `bench/write_probe.zig`, run by hand with `KANBAN_PROBE_PAGES_DIR` and an APFS clone (`/bin/cp -c`) `probe-pages.db` of the full board: it takes the log over (checkpoints off, emptied with `wal_checkpoint(TRUNCATE)`), maps every page to its table or index through `dbstat` (`SQLITE_ENABLE_DBSTAT_VTAB` in the vendored build), and after each change reads the new log frames and counts them by their page's table or index. The probe's rounds now tell a recorder of each change (`Times` times them, `Pages` counts frames).
  - Measured on the M21 schema (worktree at 9a0401d with this diff, before M22a's search index, as approved), 1,000 rounds of five kinds: 122.5 KB a change on average (M21's 122 KB). Each touched page costs a whole 4 KiB frame, and each ancestor's row sits on its own page: `comment_add` 36.7 frames, 151.2 KB (15.9 `comment_rollup` and 15.8 `ticket` pages, one of each per ancestor, plus 5); `comment_remove` 146.8 KB, the same; `ticket_create` 37.0 frames, 152.5 KB (31 `stage_total` pages, one per ancestor at depth 31, plus 6); `ticket_remove` 148.4 KB, the same; `move_first` 3.3 frames, 13.6 KB (`ticket_place`). Pages the file grew by: 0.04 a move, none elsewhere. The write-size design (M22.6) went to the operator: 1 KiB pages (about 30 KB a change), a comment-total schema change (about 97 KB), both, or rolled-up totals rethought.
  - Decided: the small-board test adds a comment and checks the `comment` table, not the plan's rename, as the probe's change kinds have no rename; it also checks the frames counted against SQLite's own count of the log's frames. `dbstat` stays in the one shared SQLite library, the server's too: the server and the tests build from one module graph, a bench-only option would need separate build settings for the installed server, and the table is read-only with no client SQL reaching SQLite (the reason is in the build comment). The probe prints decimal KB, the target's unit.
  - Round 1: the grown pages were counted in one slot and printed from another, and pages `dbstat` does not list kept undefined names (both found by all three reviews; the first run's report lacked the grown line); a failed `init` leaked the log; a full checkpoint at open could have broken "the log only grows" (now the log is emptied first); `Names` split out; one `init` literal; `deinit` without parameters; the small-board test added; types, asserts, comments.
  - Round 2: `?u8` page names, no sentinel; one `wal_path_print` for probes B and D; decimal KB, not KiB under a KB label; the size check before the narrowing cast; frame counting a method of `Counts` with an options struct; the 16 MB log buffer a fixed field; a page size other than 4,096 refused.
  - Round 3 (mr-review passed): `per_change` a method of `Share`; the page size a constant, not a field; `io` passed, not kept; blank lines around resource groups; names; the test builds its log path through `wal_path_print`. `zig build test`: 65 of 67 bench tests pass, the two by-hand probes skipped.
- **M22.4 The stall fix** (30/11/2026; TL-172, after the operator's decision of 26/11/2026). Each load send connects untimed, then takes its sent moment: `Client.connect` and `Client.send_on` (`send` is the two together). `Pacing.Moments` gains `connect_at`: a send on time is timed from when it sent; a held-up send from when it was due, less its connect. The client is free again less its connect too, so a connect the system held up does not reach the next send. Two reviews rounds; mr-review's round 2 findings applied.
  - Decided: a connection is opened just before its send, not ahead during the sleep, which the decision's wording named. The server hands each accepted connection to one of its 8 request threads at once, and that thread waits for the first byte (up to 1 s, TL-109): ten idle pre-opened connections would hold more threads than the server has. The connect stays out of the time either way, which is the decision's point.
  - Round 1: a held-up send still counted its connect (now left out, with hand-worked cases of a 13 ms connect, on time and held up); asserts; a helper named for its caller; comments. Round 2: the failure of a connect is handled in `Sender.send` with the send's other failures (STYLE.md 4.1); `free_at` less the connect; stale comments (the queue comment now says the system may hold a connect up); a test that could not fail removed. A held-up send whose connect fails is counted as failed, not as held up. `zig build test`: 65 of 67 bench tests pass, the two by-hand probes skipped. Unverified until the next bench run: whether the stall is all in the connect, or partly in the server's accept after it.
- **M22.6 (a) Page sizes measured** (30/11/2026; TL-174, the operator's decision of 26/11/2026: 1 KiB pages). Probe D on copies of the full board made with `VACUUM INTO` at 1 and 2 KiB pages, M21 schema: 1 KiB 36.9 KB a change (meets 61 KB: `comment_add` 62.4, `ticket_create` 38.8, `ticket_remove` 37.7, `comment_remove` 41.6, `move_first` 4.0); 2 KiB 70.7 KB (misses). The pages touched barely change; `comment_add` touches more at 1 KiB (59.5 frames: page splits, 6.5 new pages an add), likely more than on a seeded or long-used file, as `VACUUM INTO` packs each page full (inferred, not measured). The 2 KiB copy was deleted; the 1 KiB copy is kept. (The probe took pages up to 4 KiB for this; since step (b) it takes only the store's page size, as the store rebuilds any other.)
- **M22.6 (b) 1 KiB pages in the store** (30/11/2026; TL-174). `settings.page_bytes = 1024` in the writer's pragmas, so a new file takes it. `migrations.page_bytes_migrate`, run by `Store.open_writer` after the writer's settings and before the WAL hook and the readers, rebuilds a file at another page size once: it leaves WAL mode (another connection: `Busy`, with words, before anything is copied), copies the board beside itself (`.before-pages`, through `copy_beside`, now shared with the migrations' copy), then `synchronous = FULL`, `temp_store = FILE`, `page_size`, `VACUUM`, and the writer's settings again. Logged before and after. The bench keeps a file only at the store's page size (an old 4 KiB file is seeded again, as a rebuild at the server's start would pass the bench's start-up wait); the probe expects the store's page size. BRIEF documents the copy and the disk a rebuild needs. Three review rounds.
  - Round 1 (must-fix, mr-review): re-applying the writer's settings removed the WAL hook (`wal_autocheckpoint = 0` clears it), so after a rebuild the WAL would grow without a bound for the whole run (now the rebuild runs before the hook is set, and a test makes a change after it); `VACUUM` built the new file in memory (`temp_store = MEMORY`, more than 5.5 GB on the bench file; now `FILE`); the bench would have reused its 4 KiB files and rebuilt 5.5 GB at the server's start (now not kept). Also: no query inside an assert, log lines, the copy-in-the-way words name their cause, stale 4 KiB figures, one `page_bytes_read`.
  - Round 2: leave WAL before the copy, so a busy file leaves no copy to block later opens; the rebuild puts the writer's settings back itself; `synchronous = FULL` while out of WAL; tests of a busy file, of a 4 KiB board at migration 6 rebuilt then migrated (the live board's path, both copies), of the copy in the way left untouched, and of the bench's page-size check; docs (the copy is at 1 KiB, the temp directory).
  - Round 3: SQLite fails the change out of WAL mode itself when another connection has the file (`Busy` at once), so the operator's words are recorded on that error (they were never reached); one `settings.journal_mode_is` for both journal-mode checks; a refused or failed rebuild leaves the file in rollback-journal mode until the next open (documented); named page-size constants with comptime asserts in the tests; the probe asserts SQLite's answer rows. `zig build test`: 474 of 476 pass, the two by-hand probes skipped.
  - Decided: the disk a rebuild needs (about twice the file beside it, once more in SQLite's temp directory) is accepted and documented; the live board is small. The rebuild is a step after the open, not a numbered migration: `VACUUM` and a journal mode change cannot run in a migration's transaction. Measured at the gate: the read times at 1 KiB, and the figure with the search index.
- **M22.9 Docs** (30/11/2026). Design section 3 (the `page_size` row, the checkpoint thread's slow-checkpoint line, the WAL figures at 1 KiB), the Migrations section (the page-size rebuild: when, in what order, `Busy`, the copy, the log lines), section 4 (the stalls' likely cause with its evidence and what is inferred, the bytes a change writes by table, before and after), section 6 (the accept thread's 100 ms wait, the stop), section 10 (M22 as built; live updates become M23, given its approved lean scope from its ticket; forward references to the event kinds say they are outside M23); `server/BRIEF.md` (the bench's slow-sends file, the untimed connect, the page-size rule, probe D, `--check`'s rebuild, the units); `server/MILESTONES.md`; and two stale references (`Rereader.zig`, the module plan's milestone range). One review round (mr-review, STYLE.md, TIGER_STYLE.md): M23's rows and references carried its old full scope (now its lean one, from its ticket); the 36.9 KB figure now names its schema (M21's, before the search index) and the `VACUUM INTO` caveat; the stalls' cause is marked inferred, the largest stalls (up to 58 and 73 ms) unexplained until the gate's run; one unit for one quantity (KB, MB); undocumented M22 changes (the slow-checkpoint line, the rebuild in Migrations, the accept wait, probe D, keeping the server's log); sentences split. The gate reviews the docs again with all of M22.
- **M22.11 Probe E** (30/11/2026). In the write probe, run by hand with `KANBAN_PROBE_TAIL_DIR`: 1,000 `description` changes and 1,000 `comment_add`s on a clone, each timed, with its log frames and the search index's structure (segment count and write counter, read from FTS5's structure record) before and after; prints the 11 slowest of each kind (the last is the p99 at nearest rank), each marked "merge due" (its writes crossed a unit of FTS5 merge work, 64 leaf pages) and "finished" (fewer segments after). Four review rounds:
  - Round 1: the log not emptied first (now `log_empty`, as D); ten kept were above the p99 (now 11); "merged" caught only a finished merge (now the write counter too); the small-board test now checks frames against SQLite's own count from an empty log; one `wal_frame_bytes` constant; an options struct; the query built from its size; assertions; names.
  - Round 2: "merge work" overclaimed (SQLite only merges when a level qualifies; now "merge due"); the counter's doc (flushed leaf pages and deleted rows); a short or corrupt record returns an error; a bound before the frame cast; a named text size; names.
  - Round 3: the merge budget's doc; a change over 4,000 frames returns `ChangeTooLarge` (a measured value); the text format named once, its size from `std.fmt.count`; an assert that a change writes a frame.
  - Round 4: nothing new but two nits (the budget is for each unit crossed; `version_2` in a test), applied.
  - Results (`probe-m22-E2-v10.txt`, at 1 KiB, schema 10, no other load; five work sessions paused): `description`: 32 of 1,000 due merge work; 10 of its 11 slowest finished a merge, the slowest 22.2 ms with 280 frames (segments 30 to 10), the next three 7.2 to 7.5 ms, each a merge. `comment_add`: 15 of 1,000 due merge work; none of its 10 slowest was due one or finished one (each added one segment); the slowest 17.0 ms with 72 frames. So FTS5 merges make the slow `description` changes (established in isolation); they do not explain the slow `comment_add`s. Neither reaches the gate's 69 and 57 ms, which ran under load with checkpoints.
  - Probe D again on a clone of the new board (no code; `probe-m22-gate-D-v10.txt`): 37.4 KB a change on average (target 61 KB); `comment_add` 51.3 KB, of which the search index's tables 7.6 frames.
- **M22.12 Probe F** (30/11/2026). In the write probe, run by hand with `KANBAN_PROBE_READ_DIR`: makes two packed `VACUUM INTO` copies of a clone of the one-level board (1 KiB and 4 KiB, in WAL mode), which reads every page of the clone, then walks all three through the store's own reader (`Store.open_reader`, now public) with `levels.get_level` and `list_column`, 1,000 next pages a walk, twice each, and prints p50, p99, the longest, the pages over 10 ms and the next-page query's plan (through `store.testing.Plan`, now public). A store-only floor, warmer than the bench's 100 pages over pooled readers (decided: a stable p99).
  - Round 1: it timed only the bare query on plain connections, with a different limit and first cursor (now the store's read path); an assert ran `VACUUM INTO`; a cursor default with no key; the copy's journal mode; a test that did not prove the wrap; the page-size check; assertions; names. Raised to the operator: a third file, a packed 1 KiB copy, to tell the file's wear from the page size (approved).
  - Round 2: the copies made after the clone's walk left the clone cold and the copies warm (now made first); `journal_mode_is` reused; an allocator passed in, buffers made once; one reader-open helper; checks before the walks; comptime checks of the files' order and names; the plan item updated.
  - Round 3: the store's plan reader reused; the `page_bytes` doc; the refusal said in one place (STYLE 4.2); asserts and names.
  - Round 4: nothing at must- or should-fix in mr-review; STYLE (walk counts default to 0; a file check the read-only open already makes, dropped from the reader, kept once on the clone for its clearer error, with the reason); TIGER (the worked wrap count tied to the walk length); a comptime check that repeated its constant, dropped. These last are left to the milestone gate's next round.
  - Results (`probe-m22-F2-v10.txt`, clone cold, copies just written): the clone's first walk had 4 of 1,000 pages over 10 ms, the longest 20.5 ms; its second walk at most 1.1 ms; the copies at most 2.7 (1 KiB) and 3.6 ms (4 KiB). `probe-m22-F3-v10.txt`, all three alike in the system's file cache: every walk at most 1.0 ms, none over 10 ms; p50 0.55 to 0.57 ms on all three. So neither the page size nor the file's wear makes the miss; the slow pages are cold reads from disk (established in isolation). Inferred: the bench's one-level phase runs right after the 8.7 GB board's run, which has pushed the one-level file out of the system's file cache, so its reads start cold.
- **M22.13 Cache misses in probe E** (30/11/2026). `sqlite.Database.cache_miss_count` (`sqlite3_db_status64`, `SQLITE_DBSTATUS_CACHE_MISS`: pages read from the database file or its log that the connection's cache did not hold), tested with a cold read and a cached re-read. Probe E records each change's misses on the writer and, at the operator's choice (from mr-review: a miss cannot tell the file cache from the disk), its disk reads from `getrusage`'s `ru_inblock` (on macOS one per read sent to the device, read-ahead included), and prints both for the slowest changes and in total for each kind. Two review rounds: a test's writer closed on every path; a pair assert on each delta; a named reset flag and a highwater assert; a test that a cached re-read adds no miss; totals as the baseline for the slowest; `@divFloor` intent, then totals in place of rounded averages; docs (misses come from the log too; device reads, not blocks).
  - Result (`probe-m22-E3-v10.txt`, a fresh clone, five work sessions paused): `description`: 2,000-odd misses in all; its slowest again merges (22.3 ms, 280 frames, 99 misses). `comment_add`: about 12 misses a change; its slowest 64.4 ms with 11 misses and 55 frames, then 25.4 ms with 14 misses, 19.7 ms with 175; no change of either kind sent a read to the disk. So the slow `comment_add`s are not cold reads: 11 page reads cannot take 64 ms even from the disk, and none went there. Their cause is still not found; nothing in the probe's counts (frames, misses, disk reads, merges) sets them apart from the fast ones. Caveat: macOS's `ru_inblock` was not checked against a cleared file cache (that needs `sudo purge`).
- **M22.13b Statement times in probe E** (30/11/2026). `sqlite.Database.profile_set` and `profile_clear` (`sqlite3_trace_v2`, `SQLITE_TRACE_PROFILE`: each finished statement, timed by SQLite on the wall clock to the millisecond, a trigger's and FTS5's own statements inside the outer one, COMMIT including FTS5's flush), tested; probe E keeps each change's four longest statements (decided from mr-review: with one kept, COMMIT always wins, as it holds FTS5's statements). Two review rounds: the hook cleared on every path with one `defer` in a timed block; a wall clock that steps back clamped; `*const StatementTime`, `profile_clear` in place of a null context; `tail_change` split under 70 lines (`tail_change_make`, `tail_frame_count`); names; test checks.
  - Results (`probe-m22-E4-v10.txt`, one longest kept; `probe-m22-E5-v10.txt`, four kept; fresh clones, sessions paused): E4's slowest `comment_add` 67.3 ms, of which COMMIT 66 ms; others 10 to 17 ms in COMMIT. E5 had no outlier that large (slowest 19.6 ms): in four of its seven slowest the COMMIT took 5 to 9 ms while every other statement, FTS5's included, took 0 to 1 ms; in the rest the time spread over the comment's inserts (2 to 6 ms each). `description`: the merge changes' COMMIT 25 ms, FTS5's deletes 1 ms each. With `synchronous = NORMAL` the commit does no fsync: it writes the log frames and FTS5 flushes its pending rows. SQLite's millisecond clock cannot split a COMMIT's 5 to 66 ms between FTS5's many sub-millisecond statements and the log write. Established: the slow comment adds' time is mostly in COMMIT; not established: which part of it.
  - Control, no code (`probe-m22-E6-notriggers.txt`): probe E on a clone with the five search triggers dropped, sessions paused. `description`: the slowest 1.3 ms (22 to 25 ms with them). `comment_add`: the slowest 18.6 ms (spread over 90 statements, 170 misses), the rest at most 5.7 ms, p99 4.3 ms; COMMIT at most 3 ms (5 to 66 ms with them). Established: the slow COMMITs are FTS5's work at commit (its flush and merges), not the log write.
- **M22.14 Migration 11: FTS5 automerge off** (30/11/2026). `0011_ticket_search_automerge.sql` sets `ticket_search`'s `automerge` to 0 in the index's config table, which every connection reads; FTS5's crisis merge (16 segments on a level) still runs inside a commit, which M22.15 must keep from. Tested from a board with rows at migration 10: no setting before, 0 after from a second connection too, and search still finds its rows. Consequences done in this item: the server's build check expects schema version 11; a WAL test empties the WAL first (opening the store now passes its lowered bound); FTS5 stops its write counter with automerge off, so probe E's merge-due path and write counter are removed (STYLE 5.3) and its small-board test checks one added segment; `log_empty` moved to `store.testing`, used by the probes and the WAL test (one implementation). Two review rounds: an upgrade test in place of a fresh-file one; the checksummed SQL comment states only what the probes established (about 25 ms a merge) and the crisis merge as fact; test asserts, grouping and order. Kept: `Structure` with one field. Noted for the gate: the renamed v10 bench board makes a `.before-11` copy (about 9 GB) on its first open; do not bench before M22.15.
- **M22.15 Merge steps off the write** (30/11/2026). `search.merge_step` runs FTS5's `('merge', N)` command in its own transaction; `Checkpointer` runs one, with N = `search_merge_page_count` (64), after every `search_merge_commit_count` (4) writer commits, under the store's writer lock, and logs one over `checkpoint_slow_ms` ("slow search merge", timed from when it holds the lock). Decided, against the plan's wording: a positive N (a negative one makes FTS5 optimize the whole index into one segment); a step every 4 commits, not after each checkpoint (a checkpoint can be 1 s apart, and level 0 reaches FTS5's crisis merge at 16); N = 64 (FTS5's unit of merge work, against 64 × levels for its own merge inside a commit) measured in the gate's bench through the slow-merge log, with the segment count at the run's end to show N keeps up (a probe would migrate a clone and need a second 9 GB copy). Decided by the operator (30/11/2026): the step takes the store's writer lock, so a change waits on the in-process lock for the step's hold, not on SQLite's file lock and its back-off sleeps; for it the lock moved from `api.Changes` to `Store.writer_lock`. The checkpointer's connection now commits, so it sets `synchronous = NORMAL` and `wal_autocheckpoint = 0`, as the writer does. Three review rounds: docs (FTS5 checks the budget only between terms, so a step on a common term can pass N; part-way and deleted-row merges; two connections write); a Busy step does not use up the once-only warning, and a failed step waits for the next commits; tests (one segment after a step; 15 commits under the crisis count, with a bound only steps give, waited for); `run_merge_due` returns its error and whether it merged, `run` holds the policy; `run` kept at 70 lines; asserts, names, comptime relations. Kept: the slow-checkpoint and slow-merge logs print different facts.
- **M22.17 The one-level case warms its file** (30/11/2026). Before it times anything, the one-level case reads the level and the 100 next pages its timed walk reads, untimed (`warm_run`), so its timed reads find the file in the system's file cache, as the board's reads do after its load; "walks the column once" in the plan is read as those pages, the ones the case times (the whole column is 10,000 pages). The level read that gives the first cursor is now one helper (`backlog_next_read`), and the next-page walk one function with a compile-time choice of timed or untimed (`pages_run`). The run asserts that the warm-up records nothing and starts from the timed walk's cursor. The cold first read's cost (up to about 20.5 ms, probe F) goes into design section 4 in M22.16, which the warm-up's comment cites. One review round: the shared level read and the paired cursor assert; names and wording; the module doc. Noted: moves to the middle and the end, and the re-key, may still read a cold page on their first sample.
- **M22.16 Docs** (30/11/2026). Design section 3 (the writer lock on the store and the second connection that writes; the checkpointer's `synchronous` and `wal_autocheckpoint`; the merge steps and their log line; migration 11), section 4 (each gate miss's cause, marked established or inferred; FTS5's flush still in the commit; the cold first read as a known start-up cost; the one-level warm-up; probes E and F; the read targets are for warm reads), section 6 and section 10's M22 row (its Done-when unchanged); `server/BRIEF.md` and `server/MILESTONES.md`; doc comments in `store.testing` and `settings`. Written by a subagent from the item records; two review rounds: an inference stated as fact, and the wrong run named, for run 1's stalls; a Done-when change without approval, reverted; run 2's 87 ms `one_level_read` added (inferred cold); overclaims about merges inside a commit and about what the gate's runs can show; the getrusage caveat; one merge figure with its source (22 to 25 ms, probe E); why Busy is not logged and that 256 KiB is not yet measured for a step; FTS5's real order of merges; wording (WAL frames, writer lock, headings). A code comment on Busy corrected with it. Noted for the gate: `store.testing.log_empty` says "log" for the WAL.

## Gate

Scope: M22's commits ec18798 (M22.1), 9a0401d (M22.2), b0554b8 (M22.3), bbc9cdd (M22.7, M22.8), 3b1d5b0 (M22.5), 9fbed78 (M22.4), ca9a1b6 (M22.6) and e8d79a8 (M22.9). Each round runs mr-review, STYLE.md and TIGER_STYLE.md, each in its own subagent, over all of that code.

- **Round 1** (30/11/2026). No wrong result on the board or its data; the findings sit at the seams between items and in docs the later items made stale. Must-fix (TIGER_STYLE.md): a `Pacing` test grew to 82 lines (split, the connect cases in a test of their own). Applied:
  - Bench: one `Moments.connect_duration` for the time and for `free_at`; the slow-sends file and `Entry.held_up` say a held send starts when it was due plus its connect (two head lines now); `Sender.send_record` keeps `Sender.send` under 70 lines; the probe's spike threshold is the change target; the probe asserts its page-naming loop's bound inside the loop.
  - Store and api: the rebuild returns `Busy` with words when SQLite answers with the mode it kept (an assert before, STYLE.md 4.5); the slow-checkpoint line says frames, not pages; SQLite's page-size range and default are constants in `settings`, used by the store, its tests and the bench; one `store.testing.page_bytes_sqlite_set` for the store's and the bench's 4 KiB boards; the copies' names built from the store's suffixes; the stop test's limit tied below the watcher's; the reset test's socket closed once, in its block; the checkpointer's options written out in `main`; `Decimal`'s constant checks at compile time; its module doc reflowed.
  - `Decimal` moved from `board` to a module of its own, `units` (STYLE.md 1.5: `board` is the board's rules; it sat there only as the module every other imports).
  - Docs: the M23 lines in BRIEF and design section 10 give M23's lean scope; the Migrations bullet says a `Busy` refusal stays in WAL mode; the 61 KB condition names its schema; BRIEF lists `units`.
  - Added at the operator's choice (30/11/2026, a design decision mr-review raised): the bench counts connects over 5 ms (`connect_slow_count`, a report line), so the gate's run shows whether the connect delay M22.3 inferred is still there, now left out of every time.
  - Kept: the probe's word "log" (it says "log (WAL)" once and "log" throughout, probes A to C included); `accepted_count` (M22.7's plan asks for the check; only a count of a connection reaches the old wake); `test_accept_once`'s assert on `ConnectionAborted` (a test thread, as in the other TCP tests); `Checkpointer.checkpoint_count_slow` (read by the tests and the gate's runs).
  - The connect timing (just before the send, not ahead) is recorded under M22.4 for the operator's sign-off.
- **Round 2** (30/11/2026, over 89e156b). No must-fix in mr-review or STYLE.md; one in TIGER_STYLE.md: a `Report` test grew to 71 lines (now a shared `test_report_known` and two tests). Applied: the report prints its slow-connect threshold from `SlowSends.threshold_microseconds` ("left out of every send's time", not "in no time"); the unused `board` import in `Report`; `send_record` takes the caller's `timed_from` (round 3: asserted equal to `moments.timed_from()`; the round 2 assert that it lay at or after due was wrong, as a sleep that wakes a tick early sends at once, timed from before due); the slow-connect check through `SlowSends.slow`; a bound on `connect_slow_count` in the load test; `Decimal`'s places in one constant each, checked at compile time; `page_bytes < page_bytes_sqlite_default` (the reason, not only the difference); a doc for each page-size limit; `page_bytes_migrate_wal_leave`'s doc names the kept-mode answer; a stale comment in `main` merged into the new one; aliases of the copy name in the store's tests; docs (`test-units` in BRIEF, a held-up send's start, the slow-connect count, the store's `testing` doc). Not tested, recorded: the branch where SQLite answers with the mode it kept (SQLite refuses at once with `Busy` instead in every case tried).
- **Round 3** (30/11/2026, over 8269627). STYLE.md found nothing. mr-review (must-fix): round 2's assert that a recorded send's start lies at or after its due moment fails on an early wake, which the bench handles on purpose (a Debug panic, undefined behaviour in the ReleaseFast bench); TIGER_STYLE.md (should-fix): the passed `timed_from` should equal `moments.timed_from()`. Both met by one assert of equality. Also: the report's module doc lists its slow-connect and held-up lines; the report test's name says it checks the lines.
- **Round 4** (30/11/2026, over d4ccc68). Nothing new: mr-review passed (the equality assert holds on every path that records a send: an early wake, a held-up send, a slow connect), STYLE.md and TIGER_STYLE.md clean. The review rounds are done; the gate's bench runs follow.
- **Bench runs** (30/11/2026, at 93ebe43; a new full-size board at schema 10 with 1 KiB pages, 8,736 MiB, built in 9 min 12 s; all seven work sessions paused; reports `report-m22-gate-run{1,2,3}.txt`, slow sends and server logs kept beside them). The "Done when" bench condition is not met:
  - Run 1: `comment_add` p99 5.34 ms (missed). Five sends over 20 ms, all on client 0 in two bursts: a `description` change of 69 ms, then held reads of 52 and 30 ms; a `comment_add` of 57 ms, then a held read of 35 ms. The checkpoint right after each burst folded 3,289 and 3,810 frames, three to four times the usual 450 to 1,060. Inferred, not established: each slow change was one write that set off an FTS5 merge in the search index (M22a; default `automerge`), as only the two kinds that write searchable text stalled.
  - Runs 2 and 3: every board p99 met; the longest board send 13.4 ms; no send over 20 ms on the board.
  - All three runs: `one_level_page` p99 15.35, 17.81 and 15.46 ms (missed, target 10). Over 100 samples, its p99 is its second-longest send. It was close before (p99 0.5 to 9.7 ms on the 4 KiB schema 6 and 7 files, missed once at 10.67 in experiment D); at 1 KiB and schema 10 it now misses each time. Run 2's `one_level_read` had one send of 87 ms (p99 met).
  - Connects over 5 ms, left out of every time: 107, 186 and 205 (M22.3's inferred cause is still present; it no longer reaches the times).
  - Reads at 1 KiB: board p99 0.74 to 1.69 ms, met with room.
  - Not measured in this entry: the bytes a change writes with the search index (probe D needs its own copy of the board). Measured later on a copy-on-write clone: 37.4 KB a change (see M22.11).
- **Round 5** (30/11/2026, over 93ebe43..ba9e0cd, items M22.11 to M22.17, with M22 as a whole). No wrong result on the board; every write goes through `Store.writer_lock`; no lock-order problem. Decided by the operator: the bench seed ends with FTS5 `optimize`, so every seeded board starts from a one-segment index (a fresh v11 seed leaves up to 15 segments a level, and merge steps then work a large higher-level merge while level 0 reaches the crisis merge); the gate's migrated board gets one `optimize` too before its timed runs. Applied: one segment count, `store.search.segment_count`, reading FTS5's structure record (probe E's parser moved there; the `_idx` scan helper removed); probe E runs merge steps as the server does, so it stays valid at v11; a test runs the slow-merge path; a stale probe comment claiming the WAL write; the segment count at the run's end as a by-hand gate step with its query; STYLE 3.1 (probe F's `copied` bool, now a clone name and a copies list); TIGER (`wal_empty` for `log_empty`, an options struct for two `u64`, `@divExact`, the shared temporary folder, asserts, the failure sources named in `run`'s comment, one `send` helper in the one-level case); wording. Left, older than M22: a 79-line test in `store.testing` ("the counts check finds every count that disagrees").
- **Round 6** (30/11/2026, over eb45639). No wrong result on the board. Applied: `segment_count`'s hex decode cannot fail but by a bug, so `catch unreachable` with its reason (STYLE 4.5); the seed's room check adds twice the search index's estimated bytes, as `optimize` holds the merged index in the WAL and leaves the old segments as free pages (mr-review, with a scratch FTS5 table as evidence); probe E's merge steps run on a second connection set up as the checkpointer's, as the server's do, not on the writer's (whose cache they kept warm); the comment on which failures `run` does not log; a test check that relied on two unordered atomics, dropped; a design line that the gate's migrated board gets one `optimize` before its runs. Noted for the gate's runs: `optimize` on the migrated board needs about 6.6 GB at its peak (WAL and file growth), so free disk dips under the floor: to the operator before the runs.
- **Round 7** (30/11/2026, over 75bd2d6). STYLE.md found nothing; mr-review passed (probe E's second connection and the page-cache claim checked against SQLite's source). Applied: the room test checks hand-worked figures (4,900 bytes for a 3-ticket one-level board, 17,544,384,000 for the full board), not its own formula; the hex decode's comment says substr() caps the blob; TIGER's blank lines around probe E's two connections. Decided by the operator (30/11/2026): the gate's migrated board gets its `optimize`, and free disk stays about 11.7 GB after it.
- **Round 8** (30/11/2026, over 8e03524). Nothing new: mr-review passed (both worked figures checked from the constants), STYLE.md and TIGER_STYLE.md clean. The review rounds are done again; the gate's bench runs follow.
- **Bench runs, second time** (01/12/2026, at fbc8081; the v10 board renamed to v11 and migrated by `--check`, its `.before-11` copy deleted, then one FTS5 `optimize` (one segment) on both boards; no other session asked to pause, at the operator's word; reports `report-m22-gate2-run{1,2,3}.txt`, slow sends and logs kept). Runs 1 and 3 passed: every p99 met, no board send over 20 ms (the longest 11.4 and 17.4 ms); `description` and `comment_add` p99 0.5 to 4.6 ms; `one_level_page` p99 0.3 to 0.4 ms. Run 2 missed: `schedule` p99 29.3 ms, `ticket_remove` 21.5 ms, `description` 7.6 ms, sends up to 102 ms, 96 held up, 208 slow connects (107 and 63 in runs 1 and 3). Its slow sends were one burst at 09:24:01: every client's sends, reads on their own connections among them, took 50 to 102 ms at once; the server logged no slow merge step then (none over 5 ms in any run), and its checkpoints around it took 5 to 7 ms. Inferred, not established: a stall of the machine, not of the write path (other sessions were busy). After the three runs the search index held 4 segments (13 levels), far under the crisis merge. The Done-when (three runs in a row) is not met as written: to the operator.
- **Bench runs, third time** (01/12/2026, same board and commit, nothing paused; `report-m22-gate3-run{1,2,3}.txt`). Runs 2 and 3 passed (longest board send 11.5 and 12.7 ms). Run 1 missed: `move_first` p99 6.52 ms, `comment_add` 5.88 ms, three sends over 20 ms (up to 24.5 ms), in short bursts at 09:27:23, :28 and :29 in which several clients' reads were slow together; no slow checkpoint or merge step lined up with them (the one 11.9 ms checkpoint started after the second burst). No merge step over 5 ms; 4 search segments after the runs. Across six runs, four passed; both misses were bursts across clients with no server-side cause logged, inferred to be the machine.
- **Gate passed** (01/12/2026), on the operator's acceptance: the Done-when's "three runs in a row" was not met as written (four of six passed); the two misses are recorded as inferred machine stalls on this ticket and in design section 4. M22 waits for the operator's sign-off to be resolved; nothing is deployed to 4180.

## Out of M22

- Live updates (the event kinds, the event buffer, `reload` after a gap):
  M23 (numbering approved 26/11/2026; the web half runs as M22a), as M21's numbers showed M19's `changed` and a re-read are enough
  for now (SSE delivery 0.06 ms, re-read 5.81 ms).
- The re-key's cost (4.05 s for 999,999 sub-tickets): recorded only.
- A deploy to 4180: after the operator signs off M22. On its first start the
  new server rebuilds the live board at 1 KiB pages, after a copy to
  `board.db.before-pages` (and runs any migrations, after their own copy):
  small on the live board, and logged.
- TL-108 (search) and TL-111 (ticket colours): web, not this milestone.

## Comments
- **Signed off and deployed** (01/12/2026). The operator signed M22 off. 903d9cc built in a clean worktree (ReleaseSafe), tried with `--check` on a backup of the live board (migrations 7 to 11 and the 1 KiB rebuild, 227 tickets kept, integrity ok), installed (the old binary kept as `server.before-m22`) and restarted with `restart4180.sh`. The live board is at schema 11, 1 KiB pages, with its own copies `board.db.before-7` and `board.db.before-pages`. M22a's server half on main (its search index and store code) went live with it; its routes and web half come with M22a.

