# server: brief

The board's server: one Zig program that owns the board's SQLite file. The web page and MCP clients reach the board only through it. The design, with the reasons and the targets, is [.scratch/server/design.md](../.scratch/server/design.md); the operator answered its decisions on 23/11/2026.

## What it does

- Opens one SQLite file (`--db`), makes it if it is missing, and brings it to the newest schema with numbered migrations embedded in the binary.
- Before it migrates a file at a schema version above 0, it copies the file to `<file>.before-<n>` (`n` is the first migration to run), so the operator can go back. It never overwrites an earlier copy: it stops and logs the copy's path for the operator to move. A file made with another page size than the store's 1 KiB is rebuilt once at 1 KiB when it opens (logged), after a copy to `<file>.before-pages`, which holds the board's rows at the new page size, not the old file byte for byte; a copy already there stops the open in the same way, and so does another connection to the file (`Busy`, before anything is copied). The rebuild needs about twice the file's size beside it (the copy and the rollback journal) and once more in SQLite's temp directory (`SQLITE_TMPDIR`, else `TMPDIR`); on the live board that is small, on the full-size bench file, three times its size (the bench seeds its files at 1 KiB instead). It refuses a file from a newer server, and a file at schema version 0 that already has a schema (another program made it, or its version was reset); it changes neither.
- One connection writes the board's changes and a fixed set (`--readers`, 1 to 12, default 8) only read; the checkpointer's connection also writes, for its search merge steps (below). The file is in WAL mode, so readers and the writer do not block each other. The writer keeps up to 64 MiB of cache and each reader 12 MiB, so even 12 readers, each with its request thread's 2 MiB, keep the server within the design's 256 MiB, with 24 MiB to spare for the rest of the process. The checkpointer takes 512 KiB of those 24 MiB: a 256 KiB cache and a 256 KiB stack, counted in `api.limits`.
- The checkpoint is off the commit path (M21). On the full board each change wrote about 122 KB of WAL at 4 KiB pages (about 37 KB at today's 1 KiB, on the M21 schema; M22.6), so SQLite's default checkpoint at 1,000 pages (about 4 MB at 4 KiB a page, about 1 MB at 1 KiB) ran inside about one change in 33. It took several milliseconds of that change, against the 5 ms target (measured in M21.17b). So the writer disables SQLite's auto-checkpoint. `store.Checkpointer` runs a PASSIVE checkpoint, which waits for no reader and no lock, on its own thread and connection:
  - when the WAL reaches 1,000 pages;
  - each second when there are new commits;
  - at once on start-up, to fold the migrations' WAL or one a crashed server left.
- A change checkpoints inside its commit only when the WAL passes 10,000 pages (about 10 MB at 1 KiB a page), which happens only if the checkpointer falls behind (`store.Wal.on_commit`, the writer's hook). A checkpoint stops at the oldest snapshot a reader holds, so this bound holds while each read is one short transaction, as every read here is.
- The search index's merges are off the commit path too (M22.14, M22.15). Migration 11 turns FTS5's own merge (`automerge`) off, so a change no longer merges the index inside its commit (about 22 to 25 ms a merge on the full board, probe E). The one exception is FTS5's crisis merge at 16 segments on a level, which still runs inside a commit; the steps are meant to prevent it. The checkpointer merges it instead: after every 4 writer commits, one step of about 64 leaf pages (`store.search.merge_step`), in its own transaction. For each step it takes the store's writer lock (`Store.writer_lock`), as a change does, so a change waits at most for about one step (a step on a common term can write more than 64 pages). Its connection has `synchronous = NORMAL` and `wal_autocheckpoint = 0`, as the writer's has. A step over 5 ms is logged as `slow search merge`, with its wall-clock start, as a slow checkpoint is.
- The store keeps the board's tickets (M14). Each change runs in one `BEGIN IMMEDIATE` transaction, with the error order of `web/src/lib/api.ts` and the server's limits in the design's section 4:
  - `store.tickets`: `create`, `rename`, `set_schedule`, `set_description`, `move` and `remove`. Each refuses with a `board.refusal.Refusal`; a value in the file the store could not have written is `Corrupt`.
  - It keeps the column counts and the board's total beside the tickets (`stage_count`, `totals`), so no read counts rows.
  - `create` and `move` place a ticket with a position key between its neighbours; `move` turns an index among the other tickets into those neighbours. A moved ticket whose key still fits keeps it. When no key fits, the store re-keys the whole column in the same transaction: every ticket there gets a new, evenly spaced key, and the column's re-key count goes up by 1.
- The store keeps the board's comments (M15), with the same rules and transactions:
  - `store.comments`: `add` (to a ticket, refused for a missing ticket, the text's rules, then `comment_limit`: 10,000,000 on the board, 10,000 on one ticket, or numbers used up) and `remove`.
  - A comment is rolled up: `add` writes one `comment_rollup` row for its ticket and for each ticket above it, so any ticket's comments, and those of its whole subtree, read from one index range.
  - Each ticket's own `comment_count`, its `comment_total` (the number of comments on it and on every ticket below it, one for each of its roll-up rows; migration 4) and the board's `totals.comments` are kept with every change. Removing a ticket takes its comments off the board's count and off the comment total of each ticket above it; the comments and their roll-up rows go by the schema's cascades, found by index (migration 3).
- The store keeps decisions (M21b, `store.decisions`), questions agents ask the operator on a ticket, with the same rules and transactions:
  - `ask` (open), `record` (an agent's own, decided by it), `decide` (the operator; the same answer again changes nothing, another is `already_decided`) and `reopen` (any decided decision);
  - each is rolled up to its ticket, every ticket above it and the board (`decision_rollup`), with open and decided totals kept beside them (`decision_total`, migration 6); removing a ticket takes its decisions and their totals with it;
  - `get` reads one, and `list` a page of 20 of a scope's open (oldest first) or decided (newest first) decisions, with the scope's totals; a level gives its totals and each card its open ones.
- The reads run on a reader, each in one read transaction (`store.levels`):
  - `get_ticket`: a ticket with its trail (the tickets above it);
  - `get_level`: a parent with its comment total, or the top (no total), its trail, and for each stage its count, its first 50 cards with their progress, and a cursor when more follow;
  - `list_column`: the next 100 cards after a cursor. The cursor holds the last card's number, its key and the column's re-key count. Paging never skips or repeats a ticket that did not move. The one gap is a re-key between two pages after the cursor's ticket moved at all: within its column, to another, or removed (the design's section 4).
  - `list_comments`: a ticket's rolled-up comments, each with the name of the ticket it is on, newest first, 50 at a time, from the newest or before a comment number (numbers only grow, so a page never shifts).
- The binary serves the board over HTTP on `127.0.0.1` (M16, `api`), the routes in the design's section 6:
  - each request passes the Host, Origin and JSON checks (section 8), then its route; malformed requests are `400` before any rule, and refusals keep the shape and order of `api.ts`;
  - answers are JSON, written straight to the socket (a page, a ticket, a level);
  - `--web <dir>` serves the web build at `/`;
  - one accept thread and a queue of 64 (`503` when full); one request thread for each reader, one request each, then the connection closes; changes take turns at the writer under one lock (`Store.writer_lock`); every request socket read and write times out after 10 s, but a new connection's first byte has 1 s, so a spare connection that sends nothing frees its thread soon.
- It serves live reload at `GET /api/events` (M19, `api.Streams`; the design's section 5):
  - after the usual checks, the request thread hands the socket to the stream pool and goes back to its queue; a 65th stream gets `503`, and from M23 that page reads again every 10 s until a stream opens (the page's side, no server code; the design's section 5);
  - `changed` is the only event: event kinds, `rank`, the event buffer and `reload` were left out in M23, as a change reaches another page within 200 ms (M21's bench, M23's browser check; the design's section 5);
  - one stream thread writes every stream: the head, then `id: <n>`, `event: changed`, `data: {}` after each committed change (from a route or from MCP), and a `:` line every 15 s; each write waits 1 s at most, and a stuck or closed stream is dropped (one stuck stream holds the others back that long; with every stream stuck, one pass takes about 64 s, up to about three times that for slow readers).
- It serves MCP at `POST /mcp` (M17, `mcp`), revision 2026-07-28 (the design's section 7):
  - after the API's checks, `api` gives the request to the hook `mcp.handle`, so `api` never imports `mcp`;
  - `server/discover`, `tools/list` and `tools/call`; a notification gets `202`; one JSON answer per request, no session, no streaming;
  - eighteen tools (M22a added `search_tickets` and `set_ticket_colour`), one per operation but `decide` and `reopen`, which only the operator does from the page (four of them for decisions since M21b), each through the same `api.operations` call as its route, in its error order; a value comes as `structuredContent` and as the same JSON in the text; a refusal as `isError` with `{ code }` and a sentence;
  - the MCP headers are checked against the body (`-32020`, `-32022`).
- `--check` only opens and migrates the file (and rebuilds it if its page size is not 1 KiB), then exits.
- The `bench` executable (M21, `src/bench/`) measures the design's section 4 targets on full-size files, through the real binary over HTTP:
  - It builds and keeps two files: a full board (999,680 tickets over 32 levels, 9,996,800 comments) and a one-level board (999,999 sub-tickets under one ticket).
  - On the full board it runs the load mix from `--clients` threads (default 10) for `--seconds` (default 60). During the load it also times SSE delivery and the re-read of a page after a change (`Rereader`, the input for M23's scope), so the load's times include the re-read's requests.
  - After the load, on the same server, it runs the search case (M22a.11): 600 searches from one client, warm, recorded as `search_found` and `search_fuzzy` with no target.
  - On the one-level board it runs the one-level case: the reads, the moves and one re-key. It first reads, untimed, the level and the 100 next pages it then times, so it times them warm, as the load warms the board's reads (M22.17).
  - It writes a report every run, and exits 1 when a target is missed.
  - The targets are measured at 10 clients on one 10-core machine, decided by the operator on 26/11/2026 (decision D-2 on TL-73). The measured results are in the design's section 4, "Measured (M21, 26/11/2026)": one change kind, `schedule`, missed its 5 ms target (p99 9.11 ms).

## How it is built

- **Zig 0.17**, one build in `server/` (`zig build`, `zig build test`). Each module has its own test step (`zig build test-board`, `test-units`, `test-sqlite`, `test-store`, `test-api`, `test-mcp`, `test-server`, `test-bench`).
- **Modules:**
  - `board`: the rules with no SQLite: the limits, the refusals and their order, the stages, ticket, comment and decision IDs, a decision's options and answer, the cleaning of names, descriptions, comments and a decision's texts, schedules, the position keys (`board.rank`), the six ticket colours (`board.Colour`) and the search rules (`board.search`, with the Unicode lower-case table, M22a);
  - `units`: numbers printed in a larger unit with fixed places (`Decimal`), shared by the bench's report and slow sends and the server's log of slow checkpoints;
  - `sqlite`: a thin wrapper over SQLite's C API (connections, statements, errors, transactions), and two diagnostics the write probe uses: a connection's cache misses (`Database.cache_miss_count`) and a hook on each finished statement with its time (`Database.profile_set`, `profile_clear`);
  - `store`: the connection settings, the schema and its migrations, the open store and its writer lock (`Store.writer_lock`), the writer's WAL hook (`Wal`), the checkpointer (`Checkpointer`) and the search index's merge step it runs (`search.merge_step`) and its segment count (`search.segment_count`), every SQL statement it runs (`Statements`, prepared once on each connection), the ticket, comment and decision changes (a ticket's colour included), and the level, decision and search reads (`search.search`, M22a);
  - `api`: the HTTP layer: the request checks, the routes, the board's operations (`operations`, which the routes and the tools share), the JSON bodies and answers, the web files, the MCP hook (`McpCall`), the event streams (`Streams`), and the server's threads (`Server`, `Client`, `Connections`);
  - `mcp`: the MCP server: the JSON-RPC message (`Envelope`), the header checks, the answers, the tool table (`tools`), each tool's arguments and call, and `handle`, the hook;
  - `server`: the executable: its arguments, then the store, its checkpointer and the server with the MCP hook;
  - `bench`: the bench executable (M21): the board's shape, the two seeds, the kept files, the server process, the client, open-loop pacing, the load mix and run, the one-level case, SSE delivery, the re-read, the search case and the report; and the by-hand write probes (`write_probe`, and `search_probe`, probe G).
- **Dependencies** are vendored in `../vendor/` and nothing is fetched: SQLite 3.54.1 (the amalgamation); the operator's `log`, which carries `ztracy` (MIT; off unless `-Denable_ztracy`); and the operator's `snapshot` (tests only). Sources and commits are in `../vendor/README.md`.
- **The bench:** `zig build bench -- --dir <dir> [--seconds <n>] [--clients <n>]`:
  - It builds the bench (ReleaseFast) and the server it measures (ReleaseSafe, as the operator runs it, with its safety checks).
  - It makes or reuses the two files in `<dir>` (a relative path is read from `server/`). Before it builds a file, it checks for room: that file's estimated size plus a quarter, and twice its search index's estimated size for the seed's `optimize` (once for the WAL, once for the file's growth; `files.zig` says why). Each seed ends with one FTS5 `optimize`, untimed, so every seeded board starts with a one-segment search index (`seed.zig` says why). In M21, at 4 KiB pages and before the search index, they were 5,763,428,352 and 125,587,456 bytes; the gate of M22 records their sizes at 1 KiB with the index.
  - It writes `<dir>/report.txt`. With only `--dir`, it measures the targets as decided.
  - It also writes `<dir>/slow-sends.txt` (M22.1): each load send over 5 ms, with its wall-clock start, operation, client, time and whether its own previous answer held it up. It keeps 4,096 and counts the rest. The server logs each checkpoint over 5 ms with its start in the same form (M22.2). The bench passes the server's log to its own standard error, so send that to a file to keep it.
  - Each load send connects first, untimed, and its time starts when it sends; a send held up by its own previous answer starts when it was due, plus its connect (M22.4). The report counts connects over 5 ms, so a run shows whether the system's connect delay is still there. At the load's rate of new connections, macOS delays a connect by about 13 ms once a second (M22.3; inferred), which is not the server's time.
  - It keeps a file only at the store's 1 KiB page size. It deletes a file at another page size and seeds it again, as the server would rebuild it at start-up, which takes longer than the bench waits for a start.
- **The write-path probe:** with `KANBAN_PROBE_DIR` set to a folder of fresh copies of the kept files (`probe-a.db` and `probe-b.db` of the full board, `probe-one.db` and `probe-one-off.db` of the one-level board, each with its `-wal`), `zig build test` also runs `bench/write_probe.zig` (force a run with a fresh `--cache-dir`, as the build caches test runs), which times the store's changes with no server and no other load (M21).
  - Probe D, with `KANBAN_PROBE_PAGES_DIR` set to a folder with a fresh copy `probe-pages.db` of the full board (macOS's `/bin/cp -c`), counts the WAL frames each kind of change writes by table or index, through SQLite's `dbstat` table (`SQLITE_ENABLE_DBSTAT_VTAB`, built into the one shared SQLite library) (M22.5).
  - Probe E, with `KANBAN_PROBE_TAIL_DIR` set to a folder with a fresh copy `probe-tail.db` of the full board, times 1,000 `description` changes and 1,000 `comment_add`s. For each it records the WAL frames, the writer's cache misses, the reads sent to the disk, its four longest statements and the search index's segments before and after, and it prints the 11 slowest of each kind (M22.11, M22.13, M22.13b). As the server's checkpointer does, it runs one merge step (`store.search.merge_step`) after every 4 changes (`store.settings.search_merge_commit_count`), on a second connection set up as the checkpointer's, untimed and outside each change's readings.
  - Probe F, with `KANBAN_PROBE_READ_DIR` set to a folder with a fresh copy `probe-read.db` of the one-level board, first makes two packed copies beside it, `probe-read-1k.db` and `probe-read-4k.db`. It then walks the one-level column on all three through the store's own reader, and prints the next pages' times and the next-page query's plan (M22.12). Delete the two copies after each run: a run refuses to start over them.
  - Probe G (`search_probe.zig`, M22a.11), with `KANBAN_PROBE_SEARCH_DIR` set to a folder with two fresh copies of the full board, `probe-index.db` and `probe-no-index.db`, each with its `-wal`: it drops the search index's triggers on the second, then times the same changes on both, taking turns, and prints each kind's p50 and p99 with the index and without. It then times the slowest searches on the store and gives the index's size. Run it as the other probes: `zig build test` with a fresh `--cache-dir`, and fresh copies before each run.
- **Tests:** `zig build test` runs every module's tests and the built binary (with `--check`) on a new file. The API's tests send raw HTTP through `api.request.handle` in memory, and a few start a real server on a free port (`api/test_tcp.zig`): requests at once, a full queue, the timeouts, a client that leaves. Every change test ends with a counts check (tickets, comments, decisions, their roll-up rows, and the comment, stage and decision totals), except the few that set the counts by SQL, and a query-plan test fails if any statement reads a whole table that grows. Each MCP part has its own unit tests; the end-to-end MCP tests send raw HTTP through `api.request.handle` with the hook, on a real store: each tool, the transport, and a contract test of each tool against its route; one reads `server/discover` from a running server. `store.testing` holds helpers the store's tests and the write probe share, among them `wal_empty` (fold the WAL and empty it). `zig build test -Dsnapshot=true` rewrites the snapshots in `snapshots/` (the schema, and the `tools/list` result).
- **Style:** [`docs/STYLE.md`](../docs/STYLE.md) and [`docs/TIGER_STYLE.md`](../docs/TIGER_STYLE.md); functions and variables are `snake_case`, and a file that is a type is `PascalCase` (`STYLE.md` 1.1).

## Running it

```
cd server
zig build
./zig-out/bin/server --db board.db [--readers 8] [--port 4180] [--web ../web/build]
./zig-out/bin/server --db board.db --check
```

It logs `listening on http://127.0.0.1:4180` and `MCP at http://127.0.0.1:4180/mcp`, and serves until `SIGTERM` or `SIGINT`, then stops serving, closes the board's file (folding SQLite's log into it), logs `stopped cleanly` once the close is done, and exits 0; without `--web`, the log says there is no web build, and every page path is `404`. `--check` exits 0 when the file is ready. Wrong arguments (with the usage text), or a file, web build or port that is not usable (another server on the port included), exit 1 with a logged reason.

To connect Claude Code to a running server:

```
claude mcp add --transport http kanban http://127.0.0.1:4180/mcp
```

or, in a project's `.mcp.json`: `{ "mcpServers": { "kanban": { "type": "http", "url": "http://127.0.0.1:4180/mcp" } } }`.

## Rules

- The server listens on `127.0.0.1` only, with Host, Origin and JSON-only checks. A bearer token comes later.
- A new database starts as an empty board. The synthetic seed in `web/` is only for tests and the fake `Api`.
- No secrets or personal data in the code, the tests or the snapshots.
