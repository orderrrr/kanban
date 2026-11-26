# M22: tail, writes and stop

Type: task
Labels: wayfinder:task
Mode: HITL
Status: in progress (plan, seams and limits approved by the operator, 26/11/2026)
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
4. **M22.4 The stall fix.** Written after M22.3, as one or more items.
   *Needs operator sign-off: the fix depends on the cause.*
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

## Out of M22

- Live updates (the event kinds, the event buffer, `reload` after a gap):
  M23 (numbering approved 26/11/2026; the web half runs as M22a), as M21's numbers showed M19's `changed` and a re-read are enough
  for now (SSE delivery 0.06 ms, re-read 5.81 ms).
- The re-key's cost (4.05 s for 999,999 sub-tickets): recorded only.
- A deploy to 4180: after the operator signs off M22. If M22.6 adds a
  migration, the deploy keeps a copy of `board.db` first.
- TL-108 (search) and TL-111 (ticket colours): web, not this milestone.

## Comments
