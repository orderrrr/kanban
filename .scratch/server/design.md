# Server, web client and MCP server: design and milestones

Status: the operator answered the decisions on 23/11/2026 (section 11). Each milestone's plan and record is in `issues/`; the server is built to M21b (decisions), on its branch.

## The request

The operator, 20/11 to 23/11/2026:

> I like this as a POC. can we now move to a server and a client.. and make an MCP server to interact the same as the client. I would like this to be the main plane of interaction to management. can we have it run on a small sqlite db and lets make sure it runs fast and scales to a large amount. and is able to be updated with more and more features as we go.

What this design takes from it:

- One server owns the board. The web page and an MCP client (Claude Code, for example) are two equal ways in, with the same operations.
- The board lives in one SQLite file.
- "Fast" and "a large amount" get target numbers (section 4), and a test checks each one.
- A new feature follows one fixed path through the code (section 9).

What exists today:

- `web/` is a static SvelteKit site with no server. `web/src/lib/api.ts` defines the `Api` contract. `types.ts` holds the types, the limits and the error codes. `fake-api.ts` implements the contract in the browser and saves the board to `localStorage`.
- The module plan (`.scratch/kanban/assets/module-plan.md`, 03/11/2026) chose a Zig server with Postgres and the modules `board`, `store`, `api` and `server`. It also put MCP inside the server.
- `vendor/` holds the operator's Zig libraries `log` and `snapshot`, already fixed for Zig 0.17. The machine has Zig 0.17.1 and Node 26.13.1.

This design keeps the module plan and changes it in three places:

- SQLite replaces Postgres, so the pg.zig research is no longer needed.
- MCP is built straight after the HTTP API.
- Each level of the board is read one page at a time, not the whole board at once.

## 1. Shape

```
 browser (web build)  ──HTTP /api, SSE /api/events──┐
                                                    ├──  kanban server  ──  board.db (SQLite, WAL)
 MCP client (Claude)  ──HTTP /mcp (Streamable)──────┘
```

- **One process**, the `server` executable, opens the SQLite file. It is the only writer. No other program opens the file while the server runs.
- **Both clients reach the same operations.**
  - Each operation is written once, in `board` (the rules) and `store` (the SQL).
  - The HTTP routes in `api` call these operations, and so do the MCP tools in `mcp`.
  - The routes and the tools are thin adapters. They read the input, call the operation, and write the output.
  - So the web page and MCP cannot disagree about a rule.
- **The server also serves the web build** (`web/build/`) at `/`. The page and the API then have the same origin, so the server needs no CORS.
- **The Zig code lives in `server/`**, next to `web/`. It is one build (`server/build.zig`), and each module is exported on its own with its own test step, as in the module plan:
  - `sqlite`: a thin wrapper over the C API;
  - `board`: the rules and the position keys;
  - `store`: the schema, the migrations and the SQL;
  - `api`: the HTTP routes;
  - `mcp`: the MCP tools;
  - `server`: the executable.

### Where MCP runs: inside the server (Option A, decided)

MCP is an HTTP endpoint (`POST /mcp`) on the same server. It uses the MCP "Streamable HTTP" transport.

Reasons:
- The module plan chose this.
- A tool calls the operation directly, with no second HTTP client and no second copy of the error mapping.
- There is one process to start, watch and secure.
- Claude Code connects to HTTP MCP servers directly: `claude mcp add --transport http kanban http://127.0.0.1:4180/mcp`.

A separate process (Option B) would only be needed for a client that speaks MCP over stdio and nothing else. If one is ever needed, a small stdio bridge can be added without changing the server.

## 2. Language and stack (decided: Zig)

- **The language and libraries:**
  - Zig 0.17, `std.http.Server` and `std.json`.
  - SQLite as its single C file (the amalgamation, public domain). It is vendored in `vendor/sqlite/`, and `server/build.zig` compiles it. Nothing is fetched.
  - A small `sqlite` Zig module that wraps the C API.
  - MCP written by hand (section 7), because there is no MCP SDK for Zig.
- **Why Zig:**
  - The module plan, `docs/STYLE.md`, `docs/TIGER_STYLE.md`, the three-review gate and `vendor/` were all made for it.
  - It builds one static binary, with no runtime and with fixed memory.
- **The main cost: the rules exist twice**, in `fake-api.ts` and in `board`.
  - In M18, the tests in `fake-api.test.ts` become one contract suite.
  - The suite runs against the fake `Api` and against the HTTP `Api` on a real server. A difference between them then fails a test.
- **Other costs:**
  - The `sqlite` wrapper and the MCP subset are extra code.
  - Each Zig release can break `std.Io` and `std.http`, so upgrades cost time.

TypeScript on Node was the other option. Its costs: Node at runtime, npm dependencies, no style guide for a server, and the Zig work so far dropped.

## 3. SQLite

### Connection and settings

At open, the server sets:

| Setting | Value | Why |
|---|---|---|
| `journal_mode` | `WAL` | Readers do not block the writer, and the writer does not block readers. |
| `synchronous` | `NORMAL` on the writer and on the checkpoint thread's connection (M22.15) | Safe in WAL mode, because a crash of the server loses no committed change. A power failure can lose the last few changes. It is much faster than `FULL`. |
| `wal_autocheckpoint` | 0 on the writer (M21.17c) and on the checkpoint thread's connection (M22.15) | A change folds the WAL into the file inside its commit only past 10,000 pages (below). On the full board each change wrote about 122 KB of WAL at 4 KiB pages, and SQLite's default checkpoint at 1,000 pages ran inside about one change in 33 for several milliseconds (M21.17b). The checkpoint thread does it instead (below). The checkpoint thread's merge steps commit too, and fold nothing either. |
| `page_size` | 1024 (M22.6) | A change writes one WAL frame for each SQLite page it changes, and its ticket's ancestors each have their rows on pages of their own. So a smaller page writes less: about a third of the bytes at 4 KiB (section 4). A new file takes it at its first write. A file with another page size is rebuilt once when it opens (see Migrations). |
| `foreign_keys` | `ON` | Comments and sub-tickets cannot point at a missing ticket. |
| `busy_timeout` | 5000 ms | Only a backup tool would ever hold a lock. |
| `cache_size` | -65536 (64 MiB) on the writer, -12288 (12 MiB) on each reader | Holds the hot pages of a large board, while the writer and up to 12 readers, each with its request thread's 2 MiB (M16), stay within the 256 MiB memory target with 24 MiB to spare for the rest of the process. |
| `temp_store` | `MEMORY` | |

- **One writer lock:**
  - One write connection, behind the store's writer lock (`Store.writer_lock`).
  - Since M22.15 a second connection also writes: the checkpoint thread's merge steps on the search index (below). Each step takes the same writer lock first, so a change and a step take turns in the process, not on SQLite's file lock and its back-off sleeps.
  - Every change is one `BEGIN IMMEDIATE` … `COMMIT` transaction. So the server checks the rules and the limits inside the same transaction that writes the change, and two changes cannot race.
- **Readers:** a fixed pool of read-only connections, opened at start-up (8 by default, at most 12).
- **Checkpoints (M21.17c, `store.Checkpointer`):** one thread with its own connection folds the WAL into the file with a PASSIVE checkpoint, which waits for no reader and no lock, when the WAL reaches 1,000 pages (SQLite's default threshold, about 1 MB at 1 KiB pages) or when it has new commits and a second has passed. A checkpoint counts only when it folded the whole WAL; one a reader's snapshot stopped part-way is tried again. A checkpoint over 5 ms (`settings.checkpoint_slow_ms`, the change target) is counted and logged (M22.2): `slow checkpoint: started <Unix s> (Unix s), took <ms> ms, folded <n> of <n> frames` (WAL frames). The bench's slow sends use the same threshold, asserted at compile time, so the two lists line up. The writer's WAL hook gives it the WAL's size, and past 10,000 pages (about 10 MB) the writer folds the WAL itself, inside the commit, so the WAL stays bounded if the thread falls behind. A fold stops at the oldest snapshot a reader holds, so the bound holds while reads are short, as every read here is (one transaction a request); SQLite's own checkpoint has the same limit. The thread stops before the store closes, so the writer is the last connection and folds the WAL. Its first look folds at once what the board was opened with (the migrations' WAL, or a large one a crashed server left), so no early commit folds it past the bound. Its connection has a 256 KiB cache, as a checkpoint copies frames through a buffer of its own. A merge step reads and writes the index's pages through the cache. Whether 256 KiB is enough for a step is not yet measured; the gate's slow-merge log would show a slow step, not whether the cache made it slow. Its thread has a 256 KiB stack; `api.limits` counts the cache and the stack in the memory beyond the page caches.
- **Search merge steps (M22.15, `search.merge_step`):** FTS5 no longer merges the search index inside a change's commit (migration 11, below), except for its crisis merge at 16 segments on a level, which the steps are meant to prevent. So the checkpoint thread merges the index in small steps.
  - After every 4 writer commits (`settings.search_merge_commit_count`), it runs one step of FTS5's `merge` command on its own connection, in its own transaction, under the store's writer lock.
  - A step aims to write about 64 leaf pages (`settings.search_merge_page_count`, FTS5's own unit of merge work). FTS5 checks this budget only between terms, so a step on a common term can write more. A step with nothing to merge writes nothing.
  - So a change waits at most for one step, not for a whole merge. A step every 4 commits is expected to keep level 0 under FTS5's crisis merge at 16 segments. FTS5 continues a part-way merge on a higher level before level 0 when that merge has more input segments than level 0 holds, so this is not established. A crisis merge runs inside a commit, so the slow-merge log never shows it: the gate's runs can show it only as a slow change send, and they show the total segments at the run's end.
  - A step over 5 ms (`settings.checkpoint_slow_ms`) is counted and logged: `slow search merge: started <Unix s> (Unix s), took <ms> ms`. Its time starts when it holds the lock, so it is how long a change waits for it.
  - A failed step is tried again after the next 4 commits; a failure other than `Busy` is logged once. `Busy` is not logged: under the writer lock only another program (a backup tool, say) can hold the file, and the next step tries again.
  - The gate's bench runs measure whether 64 pages a step keep up with the load, through the slow-merge log and the segments at the run's end. Each seeded board starts with one segment, as the seed ends with FTS5's `optimize`.
  - The segment count at the run's end is a by-hand gate step: read it after the server stops, with `store.search.segment_count`'s query, `SELECT hex(substr(block, 1, 12)) FROM ticket_search_data WHERE id = 10`. Decode it as that function does: after the 4-byte cookie and the version 2 mark `FF000001`, the level count, then the segment count, each a varint. It is the total over all levels, not each level's.
  - The gate's migrated board gets one FTS5 `optimize`, untimed, before its timed runs (the operator's decision, on the M22 ticket). So it starts from one segment, as a seeded board does.
- SQLite is built with `SQLITE_THREADSAFE=2`, so each connection is used by one thread at a time.

### Schema (migrations 1 to 6, and notes on later ones)

```sql
CREATE TABLE ticket (
  number        INTEGER PRIMARY KEY AUTOINCREMENT,  -- "TL-" || number; never reused
  parent        INTEGER REFERENCES ticket(number),  -- NULL at the top level
  depth         INTEGER NOT NULL CHECK (depth BETWEEN 1 AND 32),
  stage         INTEGER NOT NULL CHECK (stage BETWEEN 0 AND 3),  -- backlog, todo, in_progress, done
  rank          TEXT NOT NULL,                      -- position key: byte order is board order
  name          TEXT NOT NULL,
  start_date    TEXT,                               -- YYYY-MM-DD
  due_date      TEXT,
  description   TEXT NOT NULL DEFAULT '',
  comment_count INTEGER NOT NULL DEFAULT 0,         -- comments on this ticket itself
  created_at    TEXT NOT NULL,
  updated_at    TEXT NOT NULL,
  comment_total INTEGER NOT NULL DEFAULT 0          -- migration 4: comments on this ticket
    CHECK (comment_total >= 0),                     -- and on every ticket below it
  CHECK ((start_date IS NULL) = (due_date IS NULL))
);
CREATE UNIQUE INDEX ticket_place ON ticket (coalesce(parent, 0), stage, rank);
CREATE INDEX ticket_parent ON ticket (parent);

-- How many tickets sit directly under each parent (0 = the top level) in each
-- stage: the column counts, without counting rows.
CREATE TABLE stage_count (
  parent      INTEGER NOT NULL,
  stage       INTEGER NOT NULL,
  count       INTEGER NOT NULL,
  rekey_count INTEGER NOT NULL DEFAULT 0,  -- migration 2: the column's re-keys, for cursors
  PRIMARY KEY (parent, stage)
) WITHOUT ROWID;

-- Migration 5: how many tickets are below each ticket, at any depth, in each
-- stage: the progress on its card and its header. A missing row is 0.
CREATE TABLE stage_total (
  ticket INTEGER NOT NULL REFERENCES ticket(number) ON DELETE CASCADE,
  stage  INTEGER NOT NULL CHECK (stage BETWEEN 0 AND 3),
  count  INTEGER NOT NULL CHECK (count >= 0),
  PRIMARY KEY (ticket, stage)
) WITHOUT ROWID;

CREATE TABLE comment (
  number INTEGER PRIMARY KEY AUTOINCREMENT,         -- "C-" || number
  ticket INTEGER NOT NULL REFERENCES ticket(number) ON DELETE CASCADE,
  text   TEXT NOT NULL,
  at     TEXT NOT NULL                              -- UTC, as Date.toISOString gives
);
CREATE INDEX comment_ticket ON comment (ticket);

-- One row per comment and per ticket at or above the commented ticket, so the
-- comments rolled up under any ticket read newest first from one index range.
CREATE TABLE comment_rollup (
  ancestor INTEGER NOT NULL REFERENCES ticket(number) ON DELETE CASCADE,
  comment  INTEGER NOT NULL REFERENCES comment(number) ON DELETE CASCADE,
  PRIMARY KEY (ancestor, comment)
) WITHOUT ROWID;
-- Migration 3: the cascade from a removed comment finds its roll-up rows here.
CREATE INDEX comment_rollup_comment ON comment_rollup (comment);

-- The board totals, in one row, for the limits.
CREATE TABLE totals (
  one      INTEGER PRIMARY KEY CHECK (one = 1),
  tickets  INTEGER NOT NULL,
  comments INTEGER NOT NULL
);
INSERT INTO totals VALUES (1, 0, 0);

-- Migration 6: decisions, questions agents ask the operator on a ticket.
-- Migration 12 (TL-299) rebuilt the table so `ticket` may be NULL: a
-- decision on the board itself, with no ticket.
-- Open while `decided_at` is NULL; decided, it has exactly one of `chosen`
-- (an option's index) and `other` (words). `decided_by_agent` is NULL for
-- the operator. (The CHECKs that tie these together are in 0006, made again in 0012.)
CREATE TABLE decision (
  number INTEGER PRIMARY KEY AUTOINCREMENT,   -- "D-" || number
  ticket INTEGER REFERENCES ticket(number) ON DELETE CASCADE,  -- NULL on the board
  question TEXT NOT NULL, option_count INTEGER NOT NULL, recommended INTEGER NOT NULL,
  asked_by TEXT NOT NULL, asked_at TEXT NOT NULL,
  decided_at TEXT, chosen INTEGER, other TEXT, decided_by_agent TEXT,
  note TEXT NOT NULL DEFAULT ''
);
CREATE INDEX decision_ticket ON decision (ticket);
CREATE TABLE decision_option (
  decision INTEGER NOT NULL REFERENCES decision(number) ON DELETE CASCADE,
  option_index INTEGER NOT NULL, label TEXT NOT NULL, cost TEXT NOT NULL,
  PRIMARY KEY (decision, option_index)
) WITHOUT ROWID;
-- One row per decision and per ticket at or above its ticket, and one for
-- the board (ancestor 0), in the decision's state. `ancestor` has no foreign
-- key, so 0 can be the board.
CREATE TABLE decision_rollup (
  ancestor INTEGER NOT NULL, open INTEGER NOT NULL,
  decision INTEGER NOT NULL REFERENCES decision(number) ON DELETE CASCADE,
  PRIMARY KEY (ancestor, open, decision)
) WITHOUT ROWID;
CREATE INDEX decision_rollup_decision ON decision_rollup (decision);
-- Open and decided decisions on each ticket and below it, and on the board
-- (ticket 0). A missing row is 0. No foreign key, so ticket 0 can be the
-- board: the store deletes a removed ticket's rows itself.
CREATE TABLE decision_total (
  ticket INTEGER NOT NULL, open INTEGER NOT NULL, count INTEGER NOT NULL,
  PRIMARY KEY (ticket, open)
) WITHOUT ROWID;
```

Notes:
- **IDs:** the database stores numbers, and the API shows `TL-n`, `C-n` and `D-n`. `AUTOINCREMENT` keeps the rule "numbers are never reused".
- **Parent and depth never change**, because no operation moves a ticket to another parent. So the server stores `depth` when it creates a ticket, and the depth limit is a check on the parent row. The trail to a ticket is at most 32 lookups by primary key.
- **Counts are kept, not counted.** Each change updates `stage_count`, `stage_total`, `totals`, `comment_count` and `comment_total` in the same transaction. Counting 1,000,000 rows on every read would be too slow.
- **Rolled-up progress (migration 5):** `stage_total` keeps, for each ticket, how many tickets are below it at any depth in each stage.
  - A create adds 1 to Backlog on each ticket above the new one. A move to another stage takes 1 from the old stage and adds 1 to the new one, on each ticket above. A remove (only of a ticket with no sub-tickets) takes 1 from its stage on each ticket above.
  - Each change reads the tickets above it once, by primary key (at most 31). It then changes 1 total on each of them, or 2 for a move: at most 62 rows written.
  - Migration 5 fills the totals of an existing board from its tree: each ticket counts once, in its own stage, on each ticket above it. The walk stops after 31 steps, so a damaged parent chain cannot loop.
  - A row at 0 means the same as no row. Each of these means a damaged file (`Corrupt`): a total that is missing or at 0 where a change must take 1; a removed ticket whose own totals are not all 0; a level's parent whose total in a stage is below that column's count.
  - The counts check in the tests (`testing.count_checks`, the ninth query) compares each ticket's totals with a count of the tree below it, both ways: a total that is wrong or missing, and a total with no ticket below it in that stage.
- **Decisions (migration 6, M21b):** a decision is asked on a ticket (open), or recorded by an agent already decided.
  - Asking or recording writes one `decision_rollup` row for its ticket, each ticket above it and the board (ticket 0, `Statements.ticket_board`), and adds 1 to the matching `decision_total` rows: at most 33 of each.
  - **On the board (migration 12, TL-299):** a decision may have no ticket (`ticket` NULL). It has one roll-up row, the board's, so it is listed and counted at the top level only, and the top level's open and decided totals (the board's) take it in. The store's `Decision.place` and `decisions.AskPlace` are sum types, the board or a ticket. The reads join `ticket` with a left join; a ticket number with no ticket is `Corrupt`. A ticket's removal still removes its own decisions; none moves to the board (the operator's decision, 02/12/2026).
  - Deciding or reopening moves those rows and 1 on each total from one state to the other. Removing a ticket takes its own totals off every ticket above it and the board, after checking them against its decisions.
  - A level's open and decided totals, and each card's open total, are one lookup by key each. A page of a scope's open (oldest first) or decided (newest first) decisions reads one index range of `decision_rollup`.
  - The counts check compares the roll-up rows with each decision's chain and state, the totals with the roll-up rows, and finds totals of removed tickets.
- **Whole numbers (migration 8, TL-206):** SQLite keeps 2.5 as REAL in an `INTEGER` column, and 2.5 passes a `BETWEEN` CHECK. Triggers refuse a value that is not an integer in each column whose CHECK is a range: `ticket.depth`, `ticket.stage`, `stage_total.stage`, `decision.option_count` and `decision_option.option_index`. They fire before an insert, and before an update of those columns only. The `BETWEEN` CHECKs stay and bound the range. Changing the CHECKs would rebuild the tables, and with `foreign_keys` on inside the migration's transaction, dropping `ticket` would delete its comments, totals and decisions (decided 26/11/2026). Since TL-299 a migration can run with foreign keys off (see "Migrations"), which migration 12 uses to rebuild `decision`; it makes the two `decision.option_count` triggers again. The store binds integers, so only another program can write a fraction; the row readers read one as `Corrupt`.
- **Ticket colour (migration 7, M22a):** `ticket.colour` is a nullable integer with a CHECK that it is one of 0 to 5 (`IN`, not `BETWEEN`, so a fraction is refused too), the six colours in `board.Colour`'s order; null is none. A level read and a ticket read give it.
- **The search index (migrations 9 and 10, M22a):** `ticket_search` is an FTS5 table with the trigram tokenizer, contentless, over text folded to simple lower case by `search_fold`. It has one row per ticket (its name, ID and description; rowid the ticket's number) and one per comment (rowid the ticket's number × 2^27 plus the comment's number), so reading rowids highest first gives the newest ticket first, and its newest comment first. Migration 10's five triggers keep it in the same transaction as each create, rename, description, removal and comment add or remove. `search_fold` is the server's own SQL function, so a ticket created, renamed or described, or a comment added, by another program (the `sqlite3` tool, a script) fails with "no such function: search_fold".
- **The search read (`store.search`, M22a.7):** one read transaction. It runs an exact pass, then a fuzzy pass, over the name, ID, description and comment columns in that order, newest first, until it has 50 tickets. The index proposes candidates by trigrams (for the fuzzy pass, either half of a word of 5 or more); the search rules then check each candidate's text and give its marks and snippet.
  - **The cap (M22a.27, rule 9):** a search reads at most `board.limits.search_row_count_max` (100,000) rows of the index over both passes, each row the index gives counted, a row of a ticket already found too. When the index has a row past the cap, the search stops and answers with what it has, with `capped: true`. Why: a common half of a word ("comme" of "commentary") or a short word beside a common one ("comment q") let the index propose most of the full board's 11 million rows, 28 to 63 s a search at the gate, each holding a request thread. The newest rows come first, so a capped search misses only older matches. Measured on a clone of the full board (M22a.27, load average 13 to 24): "commentary" 72 s before, 11 to 14 s with the cap; "comment q" 132 s before, 17 to 21 s with it. With a cap of 1 row they still took 10 s and 17 s, and "TL-100000" 2.7 s: the cap bounds the rows read, not FTS5's own work inside a step, which merges the lists of common trigrams before it gives a row. It does not bound a search to under a second. `--search-rows <1 to 100,000>` sets a smaller cap, for tests only (the web contract suite reaches the cap on a small board with it).
  - **The time limit (M22a.28, rule 10):** a search also stops once it has run `board.limits.search_ms_max` (5,000 ms), with the results it has and the same `capped: true`. A client waits 10 s (the bench's, and the server's socket timeout), so a stopped search still answers within it. `search` sets a progress handler on its reader for its read (`sqlite.Database.progress_handler_set`, every 1,000 steps of SQLite's virtual machine), which looks at the clock and stops the statement running once the deadline has passed. FTS5's reads of its own tables are statements on the same connection, so the handler stops FTS5's work inside a step too (measured for item 28: about 250 looks a second, so a search stops a few ms after its limit on average). The statement fails with `error.Interrupt`; the search keeps the results it had and clears the handler before the read commits. SQLite counts each statement's steps over all its runs, so a look can come inside any statement of the search, a ticket's read too; the search handles an interrupt anywhere in its read. Which results a stopped search gives depends on the machine's load, and on how many segments the index holds. `--search-milliseconds <0 to 5,000>` sets a shorter limit, for tests only; 0 stops a search at the handler's first look, so a search that reads many rows is always stopped, though where depends on the reader's earlier work.
- **Search index merges (migration 11, M22.14):** the search index (`ticket_search`, an FTS5 table, migration 9) gets a new segment at each commit that writes searchable text (migration 10's triggers). By default FTS5 merges segments inside that commit: about 22 to 25 ms a merge on the full board (probe E, section 4). Migration 11 sets the index's `automerge` to 0, in the index's own config table, which every connection reads. FTS5 still merges a level inside the commit that brings it to 16 segments (its crisis merge). The checkpoint thread's merge steps (above) are expected to keep level 0 under that. A crisis merge runs inside a commit, so the slow-merge log never shows it: the gate's runs can show it only as a slow change send. The segment count at the run's end is a by-hand gate step, read after the server stops with `store.search.segment_count`'s query (section 3, merge steps).
- **Rolled-up comments:**
  - Adding a comment writes one `comment_rollup` row for each ticket from the commented one up to the top: at most 32 rows, and adds 1 to each of those tickets' `comment_total`. A level's `parentCommentCount` and each card's `commentCount` read that total, so no read counts a subtree.
  - A ticket's sidebar then reads its newest 50 comments from one index range, whatever the size of its subtree.
  - Cost: the table has about (comments × average depth) rows. The bench in M21 records the file size.

### Position keys

The operator asked that a move changes one row, not every ticket next to it. So the order inside each (parent, stage) comes from `rank`, a sortable text key:

- **What a key is:** a short string over the 62 characters `0-9A-Za-z`, compared byte by byte. This is fractional indexing, as Figma and Linear use it.
  - A new ticket at the end of Backlog gets a key after the last one.
  - A ticket moved between two tickets gets a key between their two keys.
  - Only the moved ticket's row changes.
- **`board.rank.key_between`** is a pure function. Between two keys it gives the shortest key strictly between them. At either end of a column (one key missing) it counts up or down on 4 characters instead (`V001`, `V002`, …), because a run of shortest keys at an end would grow one character every five or so tickets and force a re-key every few hundred new tickets. The counts last for over 7 million tickets at each end before they fall back to the shortest key. Keys never end in `0`, the smallest character, so there is always room between two keys. (Changed on 23/11/2026 in M14.9; the first design had the shortest key everywhere.)
- **Keys get longer** when many moves land in the same gap: about one character for every five moves into one spot, so over 300 moves into one spot before a re-key.
  - Keys are limited to 64 bytes.
  - When a new key would be longer than that, the server gives that whole (parent, stage) new, evenly spaced keys, in the same transaction. The keys are 4-character counts over the middle half of the counts (`board.rank.key_even`), so a quarter stays free at each end: about 3.6 million appends and prepends after a re-key still get 4-character keys.
  - This is rare, but it is slow on a huge column: the bench's re-key of a column of 999,999 tickets took 4.05 s (section 4, "Measured (M21, 26/11/2026)").
- **The API still takes `(column, index)`** for `moveTicket`, as today. The server turns the index into a key:
  - It reads the keys at `index - 1` and `index` in that (parent, stage), leaving out the moved ticket, then calls `key_between`.
  - At index 0 and at the end, it reads the first or the last key through the index, which is quick at any size.
  - At other indexes, SQLite steps past `index` entries of the index (`LIMIT 2 OFFSET index - 1`). The time grows with the index, not with the size of the column. In practice the page only drops cards where it has loaded them, so the index is at most a few hundred.
  - `stage_count` gives the column length, so the check for `bad_position` is quick.

### Migrations

- **The page-size rebuild (M22.6).** A file with another page size than the store's 1 KiB is rebuilt once when it opens. It is a step after the open, not a numbered migration: `VACUUM` and a journal-mode change cannot run in a migration's transaction. It runs after the writer's settings and before the WAL hook, which the writer's settings would remove. It leaves WAL mode first; another connection to the file stops it there (`Busy`, with words, before anything is copied). It then copies the board to `<file>.before-pages` (the rows, at the new page size, as `VACUUM INTO` writes them), rebuilds the file (`VACUUM`, in a temporary file in SQLite's temp directory) and puts WAL mode back. A copy already there stops the open, as for a migration. A rebuild refused after it has left WAL mode (a copy in the way) or a failed one leaves the file in rollback-journal mode, with its old pages, until the next open; one refused for another connection (`Busy`) stays in WAL mode. It logs `<path>: rebuilding its N-byte pages as M-byte pages` and `<path>: rebuilt as M-byte pages`.
- Migrations are numbered SQL files: `server/src/store/migrations/0001_initial.sql`, then `0002_….sql`, and so on. They are embedded in the binary (`@embedFile`), so the binary carries its own schema.
- At start-up the server:
  1. reads `PRAGMA user_version` (0 for a new file);
  2. runs each migration with a higher number, in order, each in one transaction that also sets `user_version` to its number;
  3. refuses to start if `user_version` is higher than its last migration, because an old binary must not write to a newer schema.
  4. refuses a file at `user_version` 0 that already has a schema (another program made it, or its version was reset), and changes nothing in it (decided 23/11/2026).
  5. checks the migration history before it copies or migrates anything (TL-113, approved 25/11/2026). The migrator owns `schema_migrations`; it is not a numbered migration, and no migration may change it:
     ```sql
     CREATE TABLE IF NOT EXISTS schema_migrations (
       number     INTEGER PRIMARY KEY CHECK (number >= 1),
       checksum   TEXT NOT NULL CHECK (length(checksum) = 64),  -- SHA-256 of the file's SQL, lower-case hex
       applied_at TEXT NOT NULL                                  -- UTC, as Date.toISOString writes it
     );
     ```
     Each migration adds its row in its own transaction. At start, under the write lock, the server fills any missing rows up to `user_version` from the current files: this gives a board migrated before the table its history (a warning is logged when a table that was there already lacked rows). It then refuses to start if a migration's SQL has changed since it ran (`MigrationChanged`, exit 1, one log line naming the file), and refuses a history it did not write (`SchemaUnknown`, with words): an object named `schema_migrations` in any letter case that is not exactly this table (a view, or a table with other text), a trigger on it, a row past `user_version`, a missing row, a checksum that is not SHA-256 hex, or a wrong row count (rows written with the CHECKs off). A migration whose history row is refused fails with it. A refusal changes nothing in the file's schema or rows. `applied_at` comes from SQLite's clock, as the migrator takes no clock (decided 25/11/2026). Also decided 25/11/2026: the check takes the write lock on every start, as a board has one server; and the fill is kept even when a later step refuses the start (for example `CopyExists`), as it only adds rows that are true.
- Before it migrates a file that already has data (`user_version` > 0), the server copies the file with `VACUUM INTO '<file>.before-<n>'`. A failed migration then loses nothing.
- Migrations only go forward. To undo one, a new migration reverses it.
- **A migration with foreign keys off (TL-299):** `foreign_keys = .off` is for a migration that rebuilds a table other tables reference, the way SQLite's ALTER TABLE page gives. With foreign keys on, dropping the old table would delete its rows first, and the cascades would take the rows that reference them. The migrator turns them off before the migration's transaction (SQLite cannot change them inside one), runs `PRAGMA foreign_key_check` before the commit, and puts the connection's setting back after, on a failure too. A row that points at a missing row refuses the migration as `ForeignKeyBroken` (exit 1, words that name the two tables), and the migration is undone. Migration 12 is the first; it also carries `sqlite_sequence` over, so a decision number is never given twice.
- **Going back after migration 12:** an older server refuses the migrated file (`SchemaNewer`). To go back, stop the server, move `board.db` and its `-wal` and `-shm` files aside, put `board.db.before-12` in its place, and start the older binary. Every change made since the migration is lost. The kanban plugin loads from the main checkout and asks on `POST /api/decisions`, so it goes back with the server.
- Tests run the migrations on an empty file and on a file at each earlier version. They check the schema that all the migrations make against a snapshot (`vendor/snapshot`). The snapshot runs the SQL files directly, so it leaves out `schema_migrations`.

### First data

A new file starts as an empty board. The seed in `web/src/lib/seed.ts` stays only for the tests and the fake `Api`.

## 4. Speed and scale

### Targets

These targets assume one machine (the operator's laptop or a small server) and one SQLite file. The bench's clients run on that same machine, so the load mix is measured at 10 clients on one 10-core machine: 50 client threads there measure contention for the cores, not the server (decided by the operator, 26/11/2026, decision D-2 on TL-73).

Since M20, `types.ts` holds the targets' limits; the last column gives the limits before then.

| What | Target | Before M20 (`types.ts`) |
|---|---|---|
| Tickets on the board, at every level | 1,000,000 | 1,024 |
| Tickets in one level (the top level, or under one ticket) | 1,000,000 (the board total; no limit of its own) | 64 under one ticket |
| Nesting depth | 32 (unchanged) | 32 |
| Comments on the board | 10,000,000 | 10,000 |
| Comments on one ticket itself | 10,000 | no limit of its own |
| Decisions on the board (M21b) | 1,000,000 | n/a |
| Generated numbers | 99,999,999 (unchanged, 8 digits) | same |
| Text limits (name 32, description 4000, comment 2000) | unchanged | same |
| Decision texts (M21b): question 500, option label 100, cost 200, "Other" answer and note 2,000; 2 to 6 options | new | n/a |
| Position key | 64 bytes | n/a |
| Request body | 64 KiB | n/a |
| Read of one level (first page of each column), server time, 99th percentile | ≤ 10 ms | n/a |
| Next page of one column, 99th percentile | ≤ 10 ms | n/a |
| One change (a move to index 0, an index up to 1,000 or the end; any other edit), 99th percentile | ≤ 5 ms | n/a |
| Load mix: 10 clients, 400 reads/s and 40 changes/s, on one 10-core machine (until 26/11/2026: 50 clients, 2,000 reads/s and 200 changes/s) | the 99th percentiles above still met; no errors | n/a |
| A change reaches another open page (SSE) | ≤ 200 ms at the 99th percentile | n/a |
| Start-up on a full-size file | ≤ 1 s | n/a |
| Memory of the server process | ≤ 256 MiB at full size | n/a |

The read targets are for warm reads: the bench warms the one-level case before it times it (M22.17), and the load warms the board's reads. A cold first read is a known start-up cost ("The cold first read", under "Measured" below).

Changes to `types.ts` (made in M20, items 1 and 4 to 6, when the page switched to level reads):
- `ticketsMax` changed from 1,024 to 1,000,000.
- `subTicketsMax` was removed, and so was the error code `sub_ticket_limit`. A level holds up to the board total.
- `commentsMax` changed from 10,000 to 10,000,000.
- `ticketCommentsMax` (10,000) is new; a comment past it is `comment_limit`, as on the server. `rankBytesMax` (64) waits for the event kinds, as the page does not use ranks before then; they are outside M23.
- `depthMax`, `generatedNumberMax` and the text limits stay.
- The page sizes are in `types.ts` too: `levelPageCards` (50), `columnPageCards` (100) and `commentPageComments` (50). A decision page holds 20 (M21b): a decision with its fixed buffers is about 25 KB, and a page lives in a request thread's fixed memory.

The server enforces the new limits from M14.

### Level reads and paging

The whole board at 1,000,000 tickets would be over 100 MB of JSON. So reads are scoped to one view and paged:

- **`getLevel(parent: string | null)`** returns:
  - `trail`: the tickets from the top down to `parent`;
  - `parent`: the parent ticket itself, with its description (null at the top);
  - `parentCommentCount`: the number of comments on the parent and on every ticket below it, from `ticket.comment_total` (null at the top);
  - `parentProgress`: the tickets below the parent at any depth, by stage, from `stage_total` (null at the top);
  - `columns`: for each of the four stages, its total `count`, its first **50** tickets in board order, and `next`, a cursor for more (null when there are no more).
- **`listColumn(parent, column, after)`** returns the next **100** tickets of one column after the cursor, plus a new `next`.
- **`listColumnFirst(parent, column, count)`** (TL-272) returns the first `count` tickets of one column, **1 to 2,000** (`column_first_card_count_max`, `columnFirstCardsMax`), or all of them when it holds fewer, with the cursor after the last one given (null at the column's end). It needs no cursor, so the page sends it beside `getLevel` when it reads a deep column again (section 5).
  - The server reads it a page (100) at a time, each page in its own read transaction, and writes each page into the answer as it goes, from the request thread's one `ColumnPage` slot: no memory grows with `count`. The store's page reads take a limit (`card_count_limit`, 1 to a page), so the last page stops at `count` with a true cursor. The cursor rules above cover the joins between pages, as they do for the page's own reads one after another.
  - The first page is read before the answer begins, so a refusal is answered as one. Once the answer has begun, a later page cannot change the status: when its parent was removed meanwhile, the answer ends with the cards given and the cursor past them; any other failure is logged and the answer is cut off before its JSON closes, so the client takes it as a fault.
  - 2,000 cards is about 400 KB and, on the one-level file, about 10 to 20 ms of a request thread. A column shown further goes on with `listColumn`.
- **Card data:** each ticket in a column is a `TicketCard`:
  - the `Ticket` without its description;
  - `progress`: the tickets below it at any depth, by stage, from `stage_total`;
  - `commentCount`: the comments on it and on every ticket below it, from `ticket.comment_total`, as `parentCommentCount` counts them. It is a column of the card's own row, so it costs no lookup. A card past the board's limit is `Corrupt`, and so, on a `getLevel` page, are cards that together count more than the level's parent (two cards' tickets do not overlap);
  - `rank`, the position key. Clients may only compare it. The page does not use it: placing a ticket by `rank` among loaded cards comes with the event kinds, which are outside M23 (section 5).
- **The cursor** holds the number and the `rank` of the last ticket returned, and the column's re-key count (`stage_count.rekey_count`, migration 2) when the page was read.
  - While the count is the same, every key the page saw is still in place, so the next page starts after the cursor's key. Paging never skips or repeats a ticket that did not move, even when the cursor's own ticket moves.
  - After a re-key, the next page starts after the cursor ticket's new key while that ticket is still in the column, and after the cursor's key once it has moved away.
  - The one gap: a re-key between two pages after the cursor's ticket moved at all: within its column, to another, or removed. The next page then starts at the ticket's new place, or at an arbitrary place among the new keys, so tickets that did not move can be skipped or repeated. A re-key needs about 300 moves into one spot. The operator chose this on 23/11/2026, after the first rule (the ticket's current key, without the count) missed a drag of the cursor's own ticket.
- **`listComments(ticketId, before)`** returns the comments on the ticket and on every ticket under it, newest first, **50** at a time, from `comment_rollup`, each with the name of the ticket it is on (`ticketName`).
- **Changes stay as they are:** each returns the whole updated `Ticket`.

Why 50 and 100:
- 50 cards fill a column on a large screen about three times over, so the first read shows a full board.
- 4 × 50 cards is about 40 KB of JSON, well inside 10 ms.
- 100 per further page keeps scrolling smooth, with the same per-row cost.

**What the page does:**
- Each column shows its total count in the header.
- When the operator scrolls within 10 cards of a column's last loaded card, the page loads that column's next page and adds it at the end.
- A drop between two loaded cards sends their index, as today. Loaded cards are always one unbroken run from the top, so the index is right.
- The comments sidebar loads 50 more comments when the operator scrolls near its end.

### How tests check each target

- **Limits:** each limit gets an API test at the limit and one past it, and the one past it must get the right error code. These tests seed the file with SQL directly, not through a million API calls, so they stay fast.
- **Speed:** a `bench` executable (`zig build bench`):
  1. builds a full-size file: 31,240 tickets on each of the 32 levels (999,680 tickets) and 10 comments on each (9,996,800 comments). The 320 tickets and 3,200 comments under the limits leave room for the load mix's creates and comment adds (decided 25/11/2026);
  2. starts the server on that file;
  3. runs the load mix from `--clients` threads (10 unless given, the count the targets are measured at; see Targets) for `--seconds` (60 unless given);
  4. reports p50, p99 and the largest time for each operation, and exits 1 when any target is missed: a 99th percentile over its target, a failed send, an operation with a target and no times, or start-up or memory over its target.
- **The one-level case:** the bench also builds a second file with one level holding the rest of the board: 999,999 sub-tickets under one ticket, as the board's limit of 1,000,000 tickets counts the parent. On it, the bench measures and records:
  - the level read and the next-page read;
  - a move to index 0, 1,000, the middle (index 499,999, half of the 999,998 other tickets) and the end;
  - one full re-key of that column.
  The targets apply to the level read, the next page, and the moves to 0, 1,000 and the end. The move to the middle and the re-key are recorded only, because their time grows with the index or the column (section 3).
  Before it times anything, the case first reads, untimed, the level and the 100 next pages it then times (M22.17). So its timed reads find the file in the system's file cache, as the load warms the board's reads (the cold first read, "Measured" below).
- **Other measurements:** start-up time, memory, the SSE delivery with two listening clients, the re-read of a page after a change, and the two files' sizes.
- **The search case (M22a.11):** after the load run, on the full board's server, one client sends 600 searches one after another, with no other load. They take turns: a ticket by its name's words, by its ID, a comment by its number, "ticket" with a character missing, with one wrong, and a word found nowhere. It first sends the same 600 untimed, to warm their pages. Each send is timed from when it is sent, its connect left out. The report records `search_found` and `search_fuzzy`, 300 each, with no target (section 4 has none for search). A failed search is counted, and misses the run, as any failure does; the case goes on, so the load run's results are kept.
- **Probe G (M22a.11, `bench/search_probe.zig`)** (since M22a.27 its searches are capped as the server's are, and since M22a.28 stopped at 5 s; it says how many runs of each were stopped, and a run stopped by the time limit takes about the limit's time, not the whole search's) is a diagnostic run by hand on two clones of the full board (`KANBAN_PROBE_SEARCH_DIR`), not a check of a target. On one clone it drops the index's five triggers, so its changes write no index (the board before M22a). The two clones take turns, 1,000 rounds of a rename, a description, a comment add and remove, a ticket create and remove, and a move (the control), the same changes on both. Each runs a merge step every 4 changes, as the checkpointer does, and folds its log after each step, more often than the server. It prints each kind's p50 and p99 with the index and without, and the difference. Then it times the slowest searches on the clone with the index, through the store. Each is a word whose first half is in every name, or every comment, but which matches nothing. The fuzzy rule looks up each half of a word, so such a search reads every row that half finds. Last, it gives the index's size from `dbstat`. The results go on the M22a ticket when the operator runs it.
- **Query plans:** a test runs `EXPLAIN QUERY PLAN` on every statement and fails on any full table scan except of `sqlite_sequence` and `totals` (a row or two each), and on any automatic index. Until M20 the two temporary whole-board reads (`all_tickets`, `all_comments`) were the only statements allowed a full scan; M20.17 removed them, so no statement may scan `ticket` or `comment`. A missing index fails at once, not only in the bench.
- The bench runs at every milestone gate from M21 onwards, and its report goes on the ticket.

### Measured (M21, 26/11/2026; M22's findings in the bullets marked M22)

The measurement is the 60 s run at 10 clients (`--clients 10 --seconds 60`, the bench's defaults). It ran on the operator's Mac (10 cores), with the clients on the same machine. The server code is that of main 2535782: the checkpoint off the commit path (M21.17c) and the store closed on stop (M21.17d). The bench code is that of main 4918bfa, run with `--clients 10` before M21.17e made 10 the default. The bench writes each run's report to `report.txt` in its `--dir`, `~/wrk/devex/kanban-bench/`; each was then copied there under its own name: `report-run3-c10-60s.txt` and the others named below. The load has 3 read kinds and 10 change kinds.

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
| Re-read of a page after a change, p99 (for M23) | 5.81 ms | recorded only |
| Start-up: full board, one level | 0.009 s, 0.019 s | 1 s: met |
| Memory: full board, one level | 38.3 MiB, 218.7 MiB | 256 MiB: met |
| File size: full board, one level | 5,496.4 MiB, 119.7 MiB (5,763,428,352 and 125,587,456 bytes; the report rounds down) | recorded only |

- **The one miss.** `schedule` writes the same one row as `rename` (p99 0.94 ms): no roll-ups, and no index holds the dates. Its p99 is its third-slowest send of 267; its three slowest sends took 9.11 to 17.95 ms. Most kinds show such stalls in their largest time: 9 of the 13 load kinds reach 10 ms or more, reads up to 57.6 ms and `ticket_create` 38.0 ms. The kind that misses differs from run to run. The 20 s run at 10 clients missed `move_first` (5.5 ms), `schedule` (6.4 ms) and `move_last` (10.6 ms), each by its one slowest of about 80 sends.
- **The stalls (M22.3, TL-166).** The likely cause is outside the server. Every bench request opens a new TCP connection, as the server closes each one after its answer. At the bench's 440 new connections a second, macOS delays a new connect by about 13 ms once a second. This is inferred from timing, not traced:
  - The stalls come in clusters every 1.013 s, on most clients at once (77 to 93% of slow sends had two or more other clients slow).
  - They stay when the checkpoints move to every 3 s, or skip their sync.
  - A process that only sleeps is rarely late in them (2 of 39 clusters); a process that reads from the server is slow in about half, as its reads are 22 ms apart.
  - A Python test with no kanban code, at the same rate of new connections, shows them. They grow over the first 30 s, the time a closed socket stays in TIME_WAIT (twice `net.inet.tcp.msl`, 15 s).
  - 13 ms in each second is 1.3% of sends, more than the 1% a p99 allows, so the kind that misses differs from run to run.

  From M22.4 the bench connects untimed and times each send from when it sends; the server does not change. In the gate's three bench runs (30/11/2026), 107 to 205 connects a run took over 5 ms; none of that time is in a send's time now. In runs 2 and 3 no board send took over 20 ms. Run 1's sends over 20 ms were a `description` change, a `comment_add` and the reads held behind them; their inferred cause is the search index ("The gate's misses", below). The largest stalls before the search index (up to 58 ms in M21's run, and one 73 ms pause on all clients in M22.3) are not yet explained. The web page never opens connections at that rate: it sends a few requests for each change the operator makes.
- **Held-up sends.** A send is held up when its client is still waiting for its own previous answer at the send's due time; it is then timed from that due time (M21.17a). The 60 s run held up 24 of the 26,400 sends, so the load stayed at the decided 400 reads and 40 changes a second.
- **More clients on the same machine.** The load kinds' 50th percentiles (3 reads, 10 changes) stay at 0.4 to 1.6 ms at every count, and only the tail grows with the client threads.
- **Bytes a change writes (M22.5, M22.6).** The write probe counts the WAL frames each kind of change writes, by table or index. A frame is one SQLite page plus 24 bytes, and a change writes one for each page it changes. Each ancestor's row sits on a page of its own:
  - `comment_add` and `comment_remove` change about 32 pages (one `comment_rollup` and one `ticket` page for each of about 16 ancestors), plus about 5 others.
  - `ticket_create` and `ticket_remove` change 31 `stage_total` pages (one for each ancestor: the probe's parent is at depth 31), plus about 6 others.
  - A move changes about 3.

  Averaged over the probe's five change kinds, at SQLite's default 4 KiB pages (4,120-byte frames), a change writes 122.5 KB. At the store's 1 KiB pages (1,048-byte frames, M22.6) it writes 36.9 KB, against the 61 KB target (half of M21's 122 KB); 2 KiB pages gave 70.7 KB. At 1 KiB, `comment_add` changes more pages (59.5 frames, 62.4 KB) as its new rows split pages. That is likely more than on a used file, as the probe's copy was made with `VACUUM INTO`, which packs each page full (inferred). These figures are on the M21 schema, before the search index. With the index (schema 10, before migration 11), probe D on a clone of a new full board seeded at 1 KiB gave 37.4 KB a change on average; `comment_add` wrote 51.3 KB, of which 7.6 frames were the index's tables.
- **The gate's misses (M22.11 to M22.17).** The gate's first three bench runs (30/11/2026, schema 10, 1 KiB pages) missed in two ways. In run 1, a `description` change took 69 ms and a `comment_add` 57 ms (`comment_add` p99 5.34 ms). In all three, `one_level_page` missed (p99 15.35 to 17.81 ms, target 10 ms). Probes E and F (below) looked at each cause with no server and no other load:
  - **Slow `description` changes:** FTS5 merges the search index's segments inside the commit. Established in isolation by probe E: 10 of the 11 slowest of 1,000 finished a merge, the slowest 22.2 ms (280 frames); in a later run, such a change's COMMIT took 25 ms. Migration 11 and the checkpoint thread's merge steps move the merges off the write (section 3).
  - **Slow `comment_add`s:** FTS5's work at COMMIT (its flush of pending rows), not the WAL write. None of probe E's slowest `comment_add`s was due a merge or finished one. Established by a control run of probe E on a clone with the five search triggers dropped: each COMMIT then took at most 3 ms, against 5 to 66 ms with them, and the slowest `description` change 1.3 ms. They are not cold reads either: by `getrusage`'s count no change sent a read to the disk (not checked against a cleared file cache), and the slowest made 11 cache misses. Not established: which part of FTS5's work takes the time, as SQLite times a statement only to the millisecond. Without the triggers, `comment_add`'s p99 was 4.3 ms, but its slowest still took 18.6 ms, spread over its 90 statements. Migration 11 and the merge steps move only the merges: FTS5's flush stays in the commit. So the gate's next runs show whether `comment_add` still misses.
  - **Slow one-level pages:** cold reads from the disk. Established in isolation by probe F: on a cold clone of the one-level file, 4 of 1,000 next pages took over 10 ms, the longest 20.5 ms. A second walk took at most 1.1 ms. With all its files in the system's file cache, every walk took at most 1.0 ms, at 1 and 4 KiB pages, on the clone and on a packed copy alike. So neither the page size nor the file's wear makes the miss. Inferred, not established: the one-level case runs right after the full board's run (a file of 8,736 MiB), which pushes the one-level file out of the system's file cache.
  - Inferred, not established: run 1's 69 and 57 ms sends were such FTS5 work. The `description` change was slower than alone (69 ms against 22 to 25 ms), likely under the load and its checkpoints; the `comment_add`'s 57 ms is within the 5 to 66 ms seen alone.
  - Inferred, not established: run 2's one `one_level_read` send of 87 ms (its p99 met) was a cold read, as the `one_level_page` misses are.
- **The gate's runs after the fixes (M22, 01/12/2026).** On the migrated v11 board, optimized to one search segment, four of six default runs passed: every p99 met, no board send over 20 ms, `description` and `comment_add` p99 at most 4.6 ms, `one_level_page` p99 at most 0.4 ms, no merge step over 5 ms, and 4 search segments after each set of three. The two misses (one in each set) were short bursts in which several clients' reads, on their own connections, were slow at the same moment (up to 102 ms and 24 ms), with no slow checkpoint or merge step lined up with them. Inferred, not established: stalls of the machine, as other work ran on it and nothing was paused. The operator accepted the gate on this evidence (01/12/2026).
- **The cold first read (M22.12, M22.17).** A next page read cold from the disk takes up to about 20.5 ms (probe F). The operator decided on 30/11/2026 to record it as a known start-up cost: after a start, or after the system has pushed the file out of its cache, the first read of each page pays it. Since M22.17 the one-level case reads its pages once, untimed, before it times them (above). Its moves and its re-key can still read a cold page on their first sample.
- **Probes E and F (M22.11 to M22.13b)** are diagnostics in the write probe, run by hand on clones, not checks of a target (`server/BRIEF.md`):
  - E times 1,000 `description` changes and 1,000 `comment_add`s on the full board. For each it records the WAL frames, the writer's cache misses, the reads sent to the disk, its four longest statements (SQLite's profile hook) and the search index's segments before and after. It prints the 11 slowest of each kind; the last is the p99. At schema 11, as the server's checkpointer does, it runs one merge step (`store.search.merge_step`, 64 pages) after every 4 changes (`settings.search_merge_commit_count`), on a second connection set up as the checkpointer's, untimed and outside each change's readings.
  - F walks the one-level column through the store's own reader, 1,000 next pages a walk, twice on each file: the clone, then two packed copies (`VACUUM INTO`) at 1 and 4 KiB pages. It prints p50, p99, the longest, the pages over 10 ms and the next-page query's plan.
- **The store alone.** It shows the change times with no server and no other load (`write_probe`, M21.17b, with SQLite's auto-checkpoint off and no checkpoint at all). The p99s were 0.36 to 0.61 ms for `ticket_create`, `move_first`, `comment_remove` and `ticket_remove`, and 3.95 ms for `comment_add`. `comment_add` writes a roll-up row and a `comment_total` update for its ticket and each ancestor: 16.5 of each on average over the probe's random tickets, up to 32.

The table compares the 60 s run with the 10-client 20 s run, the 25-client run and the 50-client run, all on the server code of main 2535782.

| Clients, run | Reads p99 (target 10 ms) | Changes p99 (target 5 ms) | Sends held up |
|---|---|---|---|
| 10, 60 s | 1.95 to 2.79 ms: met | 0.85 to 3.34 ms for 9 kinds: met; `schedule` 9.11 ms: missed | 24 |
| 10, 20 s (`report-run3-c10-20s.txt`) | 1.4 to 3.1 ms: met | 0.8 to 4.8 ms for 7 kinds: met; 5.5, 6.4 and 10.6 ms for 3: missed | 0 |
| 25, 20 s (`report-run3-c25-20s.txt`) | 12.2 to 13.1 ms: missed | 1.0 to 22.8 ms: missed for 9 of 10 | 92 |
| 50, 60 s (`report-run3-50clients-60s.txt`) | 18.6 to 19.6 ms: missed | 14.1 to 21.4 ms: missed for all 10 | 1,199 |

- **The re-key** rewrites 999,999 keys in one write transaction, which every other change waits for. It runs only when a column runs out of key space.

## 5. Live updates

**Server-sent events:**
- The page opens `GET /api/events` with the browser's `EventSource`.
- After each committed change, the server sends one event to every open stream. This includes changes from MCP and from another browser.

**M19: one event, `changed` (live reload, added 24/11/2026):**
- M19 builds the stream with one event only, so the page re-reads what it shows after any change. The plan is on the M19 ticket ("Server: live reload", S1 to S14; the page's side is R1 to R5).
- After each committed change (a refused one sends nothing), every open stream gets `id: <n>`, `event: changed`, `data: {}` and a blank line. The data is not empty, as `EventSource` drops an event with empty data. It carries no board data.
- The ID counts up from 1 at each start-up. A burst of changes may come out as fewer events, each with the newest ID. `Last-Event-ID` is ignored: the page re-reads on each reconnect.
- From M20 (item 12a), the page re-reads its open level and the pages it has loaded.
  - It calls `getLevel`, then reads each column's further pages as far as it had loaded them. A column loaded to its end is read to its end again.
  - Since TL-272, a column loaded past its first page is read again with one `listColumnFirst`, sent beside `getLevel`, for as many cards as it had loaded (up to 2,000; a column loaded to its end asks for 2,000). So a re-read is one round trip for any column within 2,000 cards; one loaded further goes on a page at a time from that read's cursor. When the level read gives another level (the open ticket was removed), the column reads are dropped with their refusal.
  - Then it re-reads the open sidebar's comment pages the same way.
  - From M21b it also re-reads the open decisions pane's loaded tabs.
  - This happens within the page's one-under-way, one-queued rule. So a change elsewhere never shortens a column the operator scrolled. The cost was one request per loaded page per change until TL-272, and is now one per column loaded past its first page (and a page at a time past 2,000 cards); event kinds could replace it, but they are outside M23.
  - Since TL-272, each card row has `content-visibility: auto`, so the browser lays out and paints only the rows in sight when the re-read replaces a deep column. A row not yet drawn takes 64 px, a one-line card's height in Chromium (66 px in Zen), until it is first drawn.
- The stream answers `200` with `Content-Type: text/event-stream`, `Cache-Control: no-store`, `X-Content-Type-Options: nosniff` and no length. Its first field is `retry: 1000` (`limits.stream_retry_ms`), so a browser reconnects 1 s after the stream drops, as at a server restart, not after its own default (15 s in Zen; a fix of 25/11/2026). Host and Origin are checked as on every route; a query is `400`; another method is `400`, as on every `/api` route.
- The limits, the heartbeat and the hand-off below apply from M19. The event kinds, `rank`, the event buffer and `reload` are outside M23 (its lean scope, decided 26/11/2026; see "M23" below).
- Built in M19 (`api.Streams`, S1 to S13): a change counts when it commits (`Changes.end_committed`; a refused change ends with `end_refused` and counts nothing), from an HTTP route and from MCP alike, as both go through `api.operations`. The pool lives in the `Server`. Its thread starts first in `start`, as it is easy to end if a later spawn fails. It stops after the accept thread and before the request threads in `stop`, so a request that hands over a stream late gets `503`, not a slot that nobody writes.
- Known limits, accepted by the operator for M19 (24/11/2026):
  - A browser opens about 6 connections to one host, shared by its tabs, and each open board tab holds one stream. With about 6 board tabs open in one browser, the page's requests can stall.
  - Past 64 streams the 65th page gets `503`, and `EventSource` does not try again after a `503`. In M19 that page showed no change until a slot was free and its next new stream, tried every 3 s, opened. From M23 it also reads again every 10 s until a stream opens ("M23" below).

**M23: live updates, lean (built 26/11/2026 to 01/12/2026; `.scratch/server/issues/13-m23-live-updates.md`):**
- M21 measured SSE delivery at p99 0.06 ms and the re-read of a page after a change at p99 5.81 ms, under the load mix (section 4). So a change reached another page in about 6 ms plus the page's render, against the 200 ms target. On those numbers the operator chose the lean scope (26/11/2026): M19's `changed` and the re-read stay, and M23 builds only what the operator would see. It changes no server code.
- Built: the polling fallback, in `watch` (`http-api.ts`). This is the one place that states it; the other docs point here.
  - The browser gives a stream up for good after a `503` from a full pool, or a proxy's `502` while the server restarts. From the first give-up, `watch` calls back every 10 s (`pollIntervalMilliseconds`) until a stream opens or watching stops.
  - Each call runs the same re-read as a `changed` event (the M20 bullet above; the `watch` callback in `+page.svelte`). There is no second read path.
  - While the browser reconnects by itself after a lost connection, there is no call back: that stream is not given up.
  - The new stream every 3 s stays as it was.
  - During a proxy's `502` each of those reads fails, and the page shows its "Could not refresh the board; it may be out of date." message until a read works. Before M23 the board went out of date with no message. The operator chose to keep it (01/12/2026). In the `503` case the reads work and no message shows.
  - Checked live: with all 64 slots held, a ticket made through the HTTP API showed on the 65th page after 5.6 s in Chromium and 6.6 s in Zen, within the 10 s interval.
- Built: a test that a change through `/mcp` makes `watch` call back (`events.test.ts`), and the 200 ms check in real browsers (`.scratch/web/checks/live-real.mjs`). The check times a rename by the HTTP API and by MCP, from just before its request to the paint after the new name shows. It runs on a copy of the bench's one-level file, with no load. Worst times in Chromium and Zen: 24 ms at the top level, 26 ms on a ticket's own level, and 169 ms with a column scrolled 20 pages.
  - The scrolled case is mostly the 20 page reads one after another: a plain client took 59 to 92 ms for them, about 3 to 4 ms a page that deep in the column. Its margin to 200 ms is 31 ms. A column scrolled further, or a change under the bench's load, could miss the target. One request for a column's loaded pages was new scope (decided 26/11/2026). Under load the case did miss (206 to 848 ms in Chromium and 207 to 783 ms in Zen, in the M23 gate), and TL-272 built that request: see "TL-272" below.
- Left out, as each buys nothing the operator would see: every case measured showed within 200 ms in M23's own check.
  - The event kinds (`ticket`, `moved`, `ticketRemoved`, `comment`, `commentRemoved`), applied in the page. They would save the re-read's requests (see the M20 bullet above for their count), but the bench meets every read target with that load in it. They would cost:
    - a JSON writer for each kind, and kinds for decisions (M21b) and colours (M22a);
    - events for up to 32 ancestors, as progress and comment totals roll up;
    - texts over the pool's 512-byte rule (a comment is up to 2,000 characters);
    - a copy of the roll-up rules in the page, which can drift from the server's.
  - `rank` placement, the event buffer (the last 1,024 events, up to about 8 MiB) with `Last-Event-ID`, and `reload` after a gap or a restart (a start-up number in each ID). Each is needed only with the event kinds: with `changed`, the page re-reads after each reconnect, so it misses no change and takes new cursors after a re-key.
  - Their full design was in this section up to commit 474391b, under "Events", "How the page uses them" and "Gaps". A later milestone can start from it if the numbers ever ask for it.

**TL-272: faster re-read of deep columns (built 01/12/2026; `.scratch/server/issues/16-tl272-deep-reread.md`):**
- After `changed`, a column scrolled 20 pages (1,950 cards) took the level read and 19 page reads one after another, then a render of every card. Under load each request in Chromium cost 30 to 100 ms, so the reads were most of the miss.
- Built: `GET /api/levels/{top or id}/columns/{column}?first=<n>` (sections 4 and 6), `listColumnFirst` in the `Api`, the fake and `http-api.ts`, the page's re-read with one such read per deep column beside the level read (the M20 bullet above), and `content-visibility: auto` on each card row.
- The 200 ms check (`live-real.mjs`, deep case, a rename by the HTTP API and by MCP, 3 runs in each browser, 6 for Zen after during the bench run) on a copy of the one-level file, before (main at ce4251a) and after (93e5ac0). Other work on the machine kept the load average high through all runs, so each is given with its load (10 cores):

  | Case | Chromium before | Chromium after | Zen before | Zen after |
  |---|---|---|---|---|
  | No bench (load 32 to 36 before, 23 to 31 after) | 165 to 688 ms, 5 of 6 over | 70 to 94 ms, all pass | 176 to 407 ms, 2 of 6 over | 87 to 219 ms, 2 of 6 over (205, 219) |
  | During a bench run (load 22 to 29 before, 50 to 63 after) | 296 to 619 ms, all 6 over | 82 to 194 ms, all pass | 111 to 235 ms, 3 of 6 over | 101 to 206 ms in runs 1 to 3 (one over, 206); 101 to 478 ms in 6 runs, 2 of 12 over (206, 478) |

  - In both browsers the other lines (the top level, a ticket's own level) still pass.
  - With 12 extra busy processes, recorded but not required (load 40 to 138 before, 100 to 184 after): Chromium's deep case went from 2.6 s to over 3 s (some renames had not shown after 3 s) to 310 to 1,047 ms; Zen's passed in the runs that started (127 to 191 ms before, 86 to 92 ms after). At these loads even the top level and a ticket's own level missed in both builds (up to about 2 s), and 4 of 12 runs could not start their browser, so these runs measure the machine more than the page.
  - Zen after, split by its own resource timings during the bench run (load 54): the two reads took 15 to 22 ms when quick and 166 to 259 ms in 3 of 6 renames, and the render 71 to 143 ms. Chromium at the same time: reads 15 to 43 ms, render 58 to 82 ms.

**Why SSE:**
- Updates only go one way, from the server to the page. Changes already go through the normal routes.
- `EventSource` comes with the browser and reconnects by itself.
- Polling would cost a request per page every few seconds, and the page would see changes late. So polling is only the fallback (from M23).
- WebSocket would add a protocol, for no gain here.

**Limits:**
- 64 open streams (`limits.stream_count_max`). The 65th gets `503` (see "Known limits" and "M23" above).
- The server sends a comment line (`:`) every 15 seconds (`limits.stream_heartbeat_ms`), so proxies keep the stream open.
- Event streams have their own thread, so they cannot use up the request threads.
- **How a stream leaves the request threads (the hand-off):**
  - A request thread reads the head of `GET /api/events` and runs the usual Host and Origin checks, as for any request.
  - It then hands the socket to the stream pool (`api.Streams`) and goes back to the queue at once. It never writes the stream itself.
  - The stream pool has one slot for each of the 64 streams. One stream thread waits on the pool's condition for a joining slot, a change, the heartbeat or the stop. It writes each joining slot's head, each event and each 15-second `:` line, outside the pool's lock, with a write timeout of 1 s (`stream_write_timeout_ms`), set on the socket when it joins. Each text is at most 512 bytes and goes out in one send. Any socket buffer takes 512 bytes whole, so only a stuck client takes less: a short send, a timed-out one or a client that has gone closes the stream, and that page reconnects. So a client that reads a byte at a time holds the thread for one timeout, not one for each byte.
  - A stream gets only the changes after it joined: its slot keeps the change count it joined at. A burst of changes made while the thread writes comes out as one more event, with the newest ID.
  - At each heartbeat, the stream thread peeks at each socket without waiting, and frees the slot of a client that left (a closed tab), so a slot is free again within one heartbeat (about 15 s) when no stream is stuck. A client that sent bytes before it closed is found by a later write instead.
  - A change adds 1 to the pool's change count and wakes the stream thread. It never waits on a socket.
  - When the pool refuses the socket (every slot full, or the pool stopping), the request thread answers `503` itself (`StreamsFull`). A query on the route is `400`. `request.handle` gives `answered` or `handed_off`, and the request thread finishes and closes only an answered socket.
  - On stop, the pool refuses new streams and the stream thread closes every open stream as it ends. The pool stops before the request threads, so a request still running that hands over a stream gets `503`. A pass under way ends at its next stream (it checks the stop before each), so the stop waits for one stream's writes at most: three 1 s write timeouts.
  - A streamed answer from `/mcp` (M17), if one is ever needed, uses the same hand-off and pool. Its own requests stay on the request threads.
  - So the request threads (M16: one for each reader, `Connection: close`) only ever hold a request for its one read and one answer.

## 6. The HTTP API

Every API route takes and gives JSON (`Content-Type: application/json`), but for a `204` and an error with no body; the web build's files have their own types. IDs in the path are `TL-n`, `C-n` or `D-n`.

| Method and path | `Api` method | Body in, or query | Answer |
|---|---|---|---|
| `GET /api/levels/top`, `GET /api/levels/{id}` | `getLevel` | | `Level` |
| `GET /api/levels/{top or id}/columns/{column}?after=<cursor>` | `listColumn` | | `ColumnPage` |
| `GET /api/levels/{top or id}/columns/{column}?first=<n>` (TL-272) | `listColumnFirst` | `n`; see `ColumnPage` below | `ColumnPage`: the first `n` cards, `next` after the last |
| `GET /api/tickets/{id}` | none (the server's route; MCP's `get_ticket`) | | `Ticket` with trail |
| `POST /api/tickets` | `createTicket` | `{ name, schedule, parent }` | `201`, `Ticket` |
| `PUT /api/tickets/{id}/name` | `renameTicket` | `{ name }` | `Ticket` |
| `PUT /api/tickets/{id}/schedule` | `setSchedule` | `{ schedule }` | `Ticket` |
| `PUT /api/tickets/{id}/description` | `setDescription` | `{ description }` | `Ticket` |
| `PUT /api/tickets/{id}/place` | `moveTicket` | `{ column, index }` | `Ticket` |
| `PUT /api/tickets/{id}/colour` (M22a) | `setColour` | `{ colour }` (a colour's name, or null to clear it) | `Ticket` |
| `DELETE /api/tickets/{id}` | `removeTicket` | | `204` |
| `GET /api/tickets/{id}/comments?before=C-n` | `listComments` | | `CommentPage` |
| `POST /api/tickets/{id}/comments` | `addComment` | `{ text }` | `201`, `TicketComment` |
| `DELETE /api/comments/{id}` | `removeComment` | | `204` |
| `POST /api/tickets/{id}/decisions` | `askDecision` | `{ question, options, askedBy }` | `201`, `Decision` |
| `POST /api/tickets/{id}/decisions/recorded` | `recordDecision` | `{ question, options, agent, answer, note? }` | `201`, `Decision` |
| `POST /api/decisions` | `askDecision` with a null ticket (TL-299 web items) | `{ question, options, askedBy }` | `201`, `Decision` on the board (TL-299) |
| `POST /api/decisions/recorded` | `recordDecision` with a null ticket (TL-299 web items) | `{ question, options, agent, answer, note? }` | `201`, `Decision` on the board (TL-299) |
| `GET /api/levels/{top or id}/decisions/{open or decided}?after=D-n` | `listDecisions` | | `DecisionPage` |
| `GET /api/decisions/{id}` | none (MCP's `get_decision`) | | `Decision` |
| `PUT /api/decisions/{id}/answer` | `decide` | `{ answer }` | `Decision`, decided by the operator |
| `DELETE /api/decisions/{id}/answer` | `reopen` | | `Decision`, open again |
| `GET /api/search?q=<text>` (M22a) | `searchTickets` | | `SearchPage` |
| `GET /api/events` | (section 5: `changed` from M19; the event kinds are outside M23) | | SSE stream |
| `POST /mcp` | (section 7) | JSON-RPC | JSON-RPC |
| `GET /*` | the web build | | files |

- **The two whole-board routes (`GET /api/board`, `GET /api/comments`) were temporary.**
  - They let the page move to the server in M18 with its reads unchanged. They refused a board over 10,000 tickets or 10,000 comments with `503`.
  - M20 removed them (M20.16), once the page read levels. Both are now unknown routes, so they answer `400` with no body, as any unknown route under `/api` does.
- **`PUT` routes send the wanted state, not a step**, so a repeated request changes nothing. This is the same rule as `moveTicket` today.

**Answer shapes** (built in M16; M20 adds the level reads' shapes to `types.ts`):
- `Ticket` and `TicketComment` are as in `types.ts`.
- `TicketCard`: `{ id, name, column, schedule, parent, progress: { backlog, todo, in_progress, done }, commentCount, openDecisions, rank, colour }`. `progress` counts the tickets below it at any depth, by stage. `commentCount` counts the comments on it and on every ticket below it.
- A `Ticket` and a `TicketCard` give `colour` (M22a): `red`, `orange`, `yellow`, `green`, `blue`, `purple`, or `null` for none. A name that is not one of the six is `bad_colour`.
- `SearchPage` (M22a): `{ results, capped }`, at most 50, best first, one for each ticket. Each is `{ ticketId, ticketName, column, match }`. `match` is `{ in: "name" | "id", marks }`, marked in `ticketName` or `ticketId`; `{ in: "description", text, marks }`, marked in the snippet `text`; or `{ in: "comment", text, marks, commentId, at }`. `marks` are `[start, end]` pairs in code points, in order. `capped` (M22a.27) is true when the search stopped at its cap of 100,000 index rows with rows left, or at its time limit of 5 s (M22a.28; section 3, the search read), so older matches may be missing; the page then says "Showing the newest matches only" under the results. Once trimmed, a query over 100 characters is `too_long`. A query under 3 characters, or one with no word of 3 or more, gives no results, as the index finds text three characters at a time. The rules are in the M22a ticket's "The search rules".
- `Level`: `{ trail: [{ id, name }], parent: Ticket | null, parentCommentCount: number | null, parentProgress: { backlog, todo, in_progress, done } | null, columns: { backlog: { count, cards, next }, todo: …, in_progress: …, done: … } }`. The trail runs from the top down to the parent, and is empty at the top. `parentCommentCount` is the number of comments on the parent and on every ticket below it (its `comment_total`), and `null` at the top. `parentProgress` counts the tickets below the parent at any depth, by stage (its `stage_total`), and is `null` at the top.
- `ColumnPage`: `{ cards, next }`. `next` is the cursor text, or `null` at the column's end. The column route takes `after=` or `first=`. Both names, neither, a count of 0 or over 2,000, or a count not in plain digits (`01`, `1e3`, `+5`) is a malformed request (`400`). The cursor is `<number>.<rekey_count>.<key>`, in `0-9`, `A-Z`, `a-z` and `.` only; clients treat it as opaque and send it back as `after=`.
- The ticket route: the `Ticket` and `trail: [{ id, name }]`, from the top down to its parent.
- `CommentPage`: `{ comments, next }`. Each comment is `{ id, ticketId, ticketName, text, at }`: `ticketName` is the name of the ticket the comment is on, which can be one below the ticket asked for. `next` is the last comment's ID (`C-n`) for `before=`, or `null` at the end. A `POST` of a comment answers the `TicketComment` alone, with no `ticketName`: the comment is on the ticket posted to, whose name the client has.
- `Decision` (M21b): `{ id, ticketId, ticketName, question, options, askedBy, askedAt, state }`. On the board (TL-299) `ticketId` and `ticketName` are both `null`; on a ticket both are strings.
- A `PUT` answers `200` with the `Ticket`; a create `201`; a removal `204` with no body and no length.
- A JSON answer has no length: it ends when the connection closes.

**Errors** keep the shape in `types.ts`:
- A refused request gets `{ "code": "<ApiErrorCode>" }`:
  - `404` for `not_found`;
  - `409` for `has_sub_tickets`;
  - `422` for every other code.
- The server's order (`board.refusal`) is `api.ts`'s, with M21b's codes added: `bad_options` and `bad_answer` after `bad_position`, M22a's `bad_colour` after `bad_answer`, `already_decided` (`409`) after `has_sub_tickets`, and `decision_limit` last. `types.ts` has the M21b codes; it gets `bad_colour` with M22a's web half. A decision's answer shapes, `options` (at most 32 in a body, else `400`) and the paging are in the M21b ticket's "The shapes".
- A malformed request gets `400` with no body, before any rule. Examples: bad JSON, a missing, unknown or repeated field, a wrong type (a text field that is not a JSON string included, such as `{"name":[65]}`), an index that is not a safe whole number, an unknown route, method or query name, a bad cursor (`before=C-0` included), a `POST` or `PUT` without `Content-Type: application/json` or without a length, a request target over 2 KiB (M22a.9: a target holds a search of 100 characters of 4 bytes, percent-encoded; a longer search that fits is `too_long`; the 2 KiB limit counts the target as sent, before the query is trimmed, so spaces round a query count too), a search without `q`, a search's `q` that is not UTF-8 once decoded, a head over 16 KiB, a repeated Host or Origin, or an `Expect` other than `100-continue`.
- A body over 64 KiB gets `413`, from its `Content-Length` before a byte is read, or once a chunked body passes the limit.
- A refused Host or Origin gets `403` (section 8).
- A safe index that no column can hold (below 0, or very large) is `bad_position`, after `not_found`, as an index past the end is.
- `503` with no body: every request thread busy and the queue of 64 full, or every one of the 64 event streams open (section 5).
- A server fault gets `500` with no body, and the server logs the cause with `vendor/log`. A client fault (a cut head, a client that left) is not logged as one.
- Every answer closes the connection (`Connection: close`).
- The page treats `400`, `403`, `413`, `500` and `503` as faults, not as the user's input.

**The web build** (`--web <dir>`, read at run time, so a new web build needs no new binary):
- `GET /` is `index.html`; `GET /<path>` is that file, with a Content-Type from its extension (html, js, css, json, svg, png, ico, woff2, txt; any other is `application/octet-stream`). A query is ignored.
- A path with `..`, `\`, `%`, a NUL byte, an empty part or a part starting with `.`, a missing file, a name too long, or no `--web` at all gets `404` with no body. A symlink in the build may not lead out of it (refused by the kernel on macOS and FreeBSD).
- A file goes out a piece at a time, with its length, never read whole.

**How the server serves** (decided by the operator, M16):
- One thread accepts connections into a queue of 64. When the queue is full, it answers `503` itself, at once. It waits for a connection with `poll` for 100 ms at a time and checks for a stop after each wait (M22.8): closing the listener does not wake a waiting `accept` on macOS, and the stop's old wake connection to its own port could fail and leave the stop waiting (TL-164).
- One request thread for each store reader (`--readers`, default 8) takes each connection: one request, one answer, then it closes the connection. Each thread has its own reader and its own fixed memory (its worker, about 745 KB, most of it the space for a page of 20 decisions, made once at start-up) and a 1 MiB stack.
- Changes take turns at the one writer under one lock (`Store.writer_lock`, which the checkpoint thread's merge steps also take); reads run on the thread's own reader, so they never wait for a change.
- Each socket read and write times out after 10 s, but a new connection's first byte has 1 s (`first_byte_timeout_ms`): a browser's spare connection, which sends nothing, frees its thread after 1 s (a fix of 25/11/2026). A client that has begun holds a thread for 10 s at most for each read; a client that sends a little at a time can hold it longer, as each read gets its own 10 s (the server is local only, and the queue's `503` still answers others). A client whose write timed out is dropped at once. In the same way, a local program that reads a large answer (a comment page is up to about 400 KB) a few bytes at a time keeps that answer open (and its thread busy; a large web file is the same) for as long as it keeps reading; a browser reads the whole answer, and the server is local only.
- After an answer, the thread shuts down its sending side and drops what the client still sends (briefly), so an answer given before the body was read is not lost to a reset.
- The listening socket sets `SO_REUSEADDR` only, so a restart listens at once, but a second server on the same port fails to start.
- From M19, long-lived streams (`/api/events`, and any streamed `/mcp` answer) go to their own pool (section 5).
- The server runs until `SIGTERM` or `SIGINT` (a fix of 25/11/2026, M21.17d, reversing M16's "no signal handling"). It then stops the request threads, which takes up to 100 ms more for the accept thread's wait, and closes the store; the writer closes last, so SQLite folds the log into the file and removes it, and the next start has no log to fold before its first change (a 117 MB leftover log made the first change take 407 ms). The server logs `stopping on TERM` (or `INT`) when the signal comes, and `stopped cleanly` once the store is closed (D-1 on TL-162, TL-209), so the log shows whether a stop finished. The line says the close finished, not that the log was folded: when another program holds the file open, SQLite leaves its log for that program (decided 26/11/2026, from TL-209's review). The stop takes as long as the open requests (each at most its 10 s socket timeout), the stream stop (about 3 s) and that fold. The server first sets both signals to their default action, as a parent may start it with one ignored (a background job from a non-interactive `sh` ignores `SIGINT`), and an ignored signal never reaches `sigwait`. Every thread blocks both signals, and the main thread waits for one with `sigwait`, so neither ends the process before the store closes. A second signal during the stop stays pending and does nothing, so it cannot cut the fold short; `SIGKILL` ends a stop that hangs. A stop signal that comes during start-up (opening and migrating the file) waits until serving starts, and then stops the server at once; during `--check` it is dropped when the process exits. A migration is not cut short. A kill with no clean stop (`SIGKILL`, a crash) still leaves the file sound: SQLite folds the log at the next start. A restart waits for the old process to end, not only for its port, as the port is freed before the store closes. `--check` opens and migrates the file, then exits.

**Swapping the fake `Api` for an HTTP `Api` (M18):**
1. Add `web/src/lib/http-api.ts` with `createHttpApi(fetch): Api`. Each method is one `fetch` call:
   - a `2xx` answer gives the parsed body;
   - a `404`, `409` or `422` answer with a known code throws `ApiError(code)`;
   - every other answer throws a plain `Error`.
2. Change `+layout.svelte` to call `createHttpApi((path, options) => fetch(path, options))` instead of `createFakeApi(localStorage, …)`; the function keeps `fetch` called on `window`. No component changes, because `Api` is the only door to data (`WEB_STYLE.md` 1.3).
3. Keep `fake-api.ts` for the component tests, so they stay fast and need no server.
4. Turn `fake-api.test.ts` into a contract suite: one test body, run against `createFakeApi` and against `createHttpApi` on a server started on a fresh temporary file.
5. For `npm run dev` and `npm run preview`, Vite sends `/api` and `/mcp` to the local server (`server.proxy`, `preview.proxy`). `npm run build` still writes static files, and the server serves them.
   - The server's Host and Origin checks (section 8) refuse Vite's own `localhost:5173`. So the proxy sets `changeOrigin: true` (Host) and, in its `proxyReq` hook, rewrites `Origin` to the server's own only when it is the page's own (`http://` and the Host). Any other Origin goes through, and the server refuses it; rewriting every Origin would let any site in the browser reach the server through Vite (changed at M18.17). This is safe only because Vite refuses an unknown Host before the proxy runs, so the config never sets `allowedHosts`. The server stays strict, with no setting for a dev origin.
   - The page keeps the browser's default referrer policy. With `no-referrer`, a browser sends `Origin: null` on the page's own changes, and the server refuses them.
6. `localStorage` is then used only by the tests.

In M20, `getLevel`, `listColumn` and the paged `listComments` were added to `Api`, `http-api.ts` and `fake-api.ts` (items 4 to 6). `getTicket` was not needed: a ticket's own level gives the ticket whole as its parent, with its trail. `listTickets` and the full comment read, renamed `listAllComments` in M20.6, were removed in M20.15, after the page stopped using them; the two routes go after them (M20.16).

## 7. The MCP tools

Built in M17 (the `mcp` module). The decisions of 24/11/2026 are recorded on the M17 ticket.

**Transport (MCP 2026-07-28, pinned):**
- MCP Streamable HTTP at `POST /mcp`. The server answers each request with one JSON response and never streams, because no tool needs to. It keeps no MCP session.
- A request passes the API's checks first (section 8): Host and Origin (`403`), `Content-Type: application/json` (`400`), a body up to 64 KiB (`413`). A query on `/mcp` is `400`, as on every API route.
- The body is one JSON-RPC request or notification. A notification (no `id`) gets `202` and no body.
- Methods: `server/discover`, `tools/list` and `tools/call`. Any other method is `-32601` (`404`). The revision has no `initialize`, `notifications/initialized` or `ping`, so they get `-32601` too. A client that speaks only an older revision cannot connect.
- Any method but `POST` on `/mcp` gets `405` with `Allow: POST`.
- **Headers:** `MCP-Protocol-Version` must be `2026-07-28` and equal `params._meta["io.modelcontextprotocol/protocolVersion"]`; `Mcp-Method` must equal `method`; for `tools/call`, `Mcp-Name` must equal `params.name`. A missing or unequal header is `-32020`. Another version, in the header and the body alike, is `-32022` with `data: { supported, requested }`. Header names ignore case; values are compared exactly. An `Mcp-Name` in the spec's encoded form is not decoded: every tool's name is plain ASCII, so it gets `-32020`. A repeated MCP header, or one over 128 bytes, is `400`.
- **`params._meta`** must hold the version and `clientCapabilities` (an object), or the request is `-32602`. Other keys are skipped.
- **Results** have `resultType: "complete"` and `_meta["io.modelcontextprotocol/serverInfo"]: { name: "kanban", version }`, with the version from `build.zig.zon`. `server/discover` and `tools/list` also give `ttlMs: 0` and `cacheScope: "public"`.
- **Errors**, with the `id` given back when it was read, else `null`:
  - `400`: `-32700` (bad JSON); `-32600` (not one request: a batch, a missing or mistyped `jsonrpc`, `id` or `method`, a repeated member); `-32602` (a missing or bad `_meta` key, an unknown tool or none); `-32020` and `-32022`;
  - `404`: `-32601`;
  - `500`: `-32603`, a store fault, which is logged.

**Tools:** one per operation but `decide` and `reopen`, which only the operator does, from the page, and `listColumnFirst` (TL-272), which only the page's re-read uses (agents read 100 cards at a time with `list_column`); in this order in `tools/list`. Each calls the same operation as its route (`api.operations`), in the route's error order. Each input schema is JSON Schema 2020-12, an object that takes no other member. IDs (`TL-n`, `C-n`, `D-n`), dates and the index are plain JSON types. So what the route refuses, the tool refuses the same way. No tool has an `outputSchema`.

| Tool | Input | `structuredContent` (the route's JSON) |
|---|---|---|
| `get_level` | `parent?` (leave it out for the top level) | The level: the trail, the parent and its comment count (null at the top), and each column's count, first 50 cards and `next` cursor. |
| `list_column` | `parent?`, `column`, `after` (a `next` cursor) | The next 100 cards and the next cursor. |
| `get_ticket` | `id` | The ticket with its trail. |
| `search_tickets` (M22a) | `query` | The route's `SearchPage`: at most 50 tickets, best first, each with where it matched, and `capped` when it stopped at its cap of 100,000 index rows or its time limit of 5 s. |
| `create_ticket` | `name`, `parent?`, `start?`, `due?` (both or neither) | The new ticket, at the bottom of Backlog. |
| `rename_ticket` | `id`, `name` | The ticket. |
| `set_schedule` | `id`, `start`, `due` (both dates, or both null to clear them) | The ticket. |
| `set_description` | `id`, `description` | The ticket. |
| `move_ticket` | `id`, `column` (`backlog`, `todo`, `in_progress` or `done`), `index?` (the bottom when left out) | The ticket. |
| `set_ticket_colour` (M22a) | `id`, `colour` (one of the six names, or null to clear it; never left out) | The ticket. |
| `remove_ticket` | `id` | None; the text is "Removed TL-n." |
| `list_comments` | `ticket_id`, `before?` (a `next`) | 50 comments, newest first, rolled up, each with its ticket's name, and the next cursor. |
| `add_comment` | `ticket_id`, `text` | The comment. |
| `remove_comment` | `id` | None; the text is "Removed C-n." |
| `ask_decision` | `ticket_id?`, `question`, `options`, `asked_by` | The new open decision; on the board when `ticket_id` is left out (TL-299). |
| `record_decision` | `ticket_id?`, `question`, `options`, `agent`, `answer`, `note?` | The decision, decided by the agent; on the board when `ticket_id` is left out (TL-299). |
| `list_decisions` | `parent?`, `state` (`open` or `decided`), `after?` | 20 decisions and the next cursor, with the scope's counts. A decision on the board (null `ticketId` and `ticketName`) is listed only when `parent` is left out (TL-299). |
| `get_decision` | `id` | The decision; `ticketId` and `ticketName` are null for one on the board (TL-299). |

- **Text:** a result's text block is its `structuredContent` as JSON, written a second time through an escaping writer, so no buffer holds a whole answer. The agent works out "overdue" and progress from the dates and counts itself.
- **Hints:** every tool sets all four. Only the reads are read-only; only the two removals are destructive; the reads (`list_decisions`, `get_decision` and `search_tickets` included), renames, `set_schedule`, `set_description`, `set_ticket_colour`, moves and removals are idempotent; `create_ticket`, `add_comment`, `ask_decision` and `record_decision` are not; `openWorldHint` is false for all.
- **Refusals:** a refused call returns `isError: true`, with `{ code }` (the `ApiErrorCode`) in `structuredContent`, and two text blocks: one plain sentence that names the ID, for example "TL-7 has sub-tickets, so it can't be removed.", then the code's JSON, `{"code":"has_sub_tickets"}`. A client may show the agent the text alone (Claude Code does), so the code is in the text too.
- **Bad arguments** (what the route finds malformed: a missing, unknown or mistyped member, a bad cursor or `before`, one date without the other) return `isError: true` with a sentence that names the tool's arguments, so the agent can correct itself.
- **Same operations:** contract tests run one success and one refusal per tool through `/mcp` and compare them with the route's answer on a board made the same way.
- **Live updates:** from M19, a change made through MCP sends the same `changed` event as a change from the page (section 5). The event kinds are outside M23.
- **The tool contract:** agents read the tool names and descriptions, so these are part of the contract. New tools can be added at any time. A rename or a removal is a breaking change and goes to the operator.

**Connecting Claude Code** (the server on its default port):
- `claude mcp add --transport http kanban http://127.0.0.1:4180/mcp`;
- or a project `.mcp.json`: `{ "mcpServers": { "kanban": { "type": "http", "url": "http://127.0.0.1:4180/mcp" } } }`.

## 8. Access (decided: local only now)

- The server listens on `127.0.0.1` only. The port is given at start-up (`--port`, 1,024 to 65,535, default `4180`). A browser leaves port 80 out of its Host header, and the ports below 1,024 are the system's.
- There is no login and no token.
- Any web page open in the same browser can still send requests to `127.0.0.1`, so the server checks every request:
  - **Host:** a request whose `Host` is not `127.0.0.1:<port>` or `localhost:<port>` gets `403`. This blocks DNS rebinding, and the MCP spec asks for it for local servers. A missing Host is `403`, and a repeated one `400`.
  - **Origin:** a request with an `Origin` header that is not the server's own (`http://127.0.0.1:<port>` or `http://localhost:<port>`) gets `403`; `null` is refused too. A repeated Origin is `400`.
  - **No framing, no sniffing:** a web file says no other site may frame it (`X-Frame-Options: DENY`, `Content-Security-Policy: frame-ancestors 'none'`), so a click meant for another site cannot change the board (clickjacking); every answer says `X-Content-Type-Options: nosniff`.
  - **JSON only:** a `POST` or `PUT` must have `Content-Type: application/json` (with `charset=utf-8` at most), else `400`. A plain HTML form cannot send that without a preflight request, and the server does not allow preflight requests (`OPTIONS` is `400`). A `DELETE` needs none: a form cannot send one.

**Later, when another machine must reach the board:**
- A bearer token in `Authorization`, read at start-up from a file with mode `0600`.
- A session cookie for the page (`HttpOnly`, `SameSite=Strict`).
- TLS, or a TLS proxy in front.

Users and roles stay with the later release that the module plan names.

## 9. Room to grow

A new feature takes the same five steps each time. No step changes code that already works:

1. **A migration:** `server/src/store/migrations/000N_<feature>.sql`.
2. **An operation:** the rule goes in `board`, as one function. Its SQL goes in `store`, in one transaction. The operation is written once.
3. **A route:** one row in the `api` route table. It reads the input, calls the operation, and writes the output.
4. **An MCP tool:** one row in `mcp.tools` (the name, title, description, input schema, `effect`, `idempotent` and a call to the same operation); its arguments' struct in `mcp.arguments`; its call in `mcp.calls`; and a success case and a refusal case in the contract tests, which fail when a tool in the table has none.
5. **The `Api`:** one method each in `api.ts`, `http-api.ts` and `fake-api.ts`, and one contract test that runs against both `Api`s and through MCP.

Example, search:
- the migration adds an FTS5 table, `ticket_search`, kept up to date by triggers;
- the operation is `searchTickets(text)`;
- the route is `GET /api/search?q=`;
- the tool is `search_tickets`;
- the `Api` gets `searchTickets`.

The page and the server are built and shipped together from one repo, so the HTTP API needs no version number. MCP tools are only added, never changed in place.

## 10. Milestones

Each milestone has its own ticket in `.scratch/server/issues/`, its own plan for the operator to approve, and the gate in `CLAUDE.md`. Zig milestones get three reviews: `mr-review`, `STYLE.md` and `TIGER_STYLE.md`. Web milestones get two: `mr-review` and `WEB_STYLE.md`.

| # | Goal | Done when |
|---|---|---|
| M13 | **Skeleton and SQLite.** `server/build.zig` with the modules; SQLite vendored; the `sqlite` wrapper; the settings; migration 1 (section 3); the migration runner with the `VACUUM INTO` copy and the refusal of a newer file; a `server` executable that opens a file and migrates it. | `zig build test` passes. The tests cover: a new file migrated to version 1; a second start that changes nothing; a newer file refused; an older file copied before it is migrated; the settings read back; a schema snapshot. `server --db <file>` migrates a file and exits cleanly. Gate passed. |
| M14 | **Tickets in the store.** `board.rank.key_between` and re-keying; create, rename, set dates, set description, move and remove, each in one transaction with the rules, the error order and the new limits; the counts kept; the level reads `getLevel`, `listColumn` and `getTicket` with the trail. | Zig tests pass. They cover every ticket case in `fake-api.test.ts`, each limit at its edge and one past it, the order after moves (including re-keying), paging through a column while tickets move, and the counts after each change. The query-plan test finds no full scans. Gate passed. |
| M15 | **Comments in the store.** Add and remove comments; `comment_rollup` rows; removal with the ticket (taking the ticket's comments from `totals.comments`, with `comment_rollup` rows deleted without a full scan, through an index on `comment_rollup (comment)` in migration 3); the comment limits; the counts check covering `totals.comments`, each ticket's `comment_count` and the roll-up rows; paged, rolled-up `listComments`; the temporary whole-board reads. | Zig tests pass. They cover every comment case in `fake-api.test.ts`, the roll-up at depth 1 and 32, and paging. The query-plan test passes. Gate passed. |
| M16 | **HTTP API.** All the routes in section 6 except `/api/events` and `/mcp`; the error shape; the 64 KiB body limit; the Host, Origin and JSON checks; the `--port` flag; serving `web/build`; the cursor check (`board.rank.is_key` on its key) before `list_column`; `before=C-0` refused before `list_comments`; a page of 50 comments (about 400 KB) kept off small thread stacks; the whole-board routes start their `200` on the first row (or after none), close the connection on a failure after rows are sent, and have a write timeout, as a slow client holds a reader. | API tests start the server on a temporary file. They cover each route, each error code, each refused request, and cursors across pages. Gate passed. |
| M17 | **MCP.** `/mcp` with the transport and the tools in section 7, at the pinned revision 2026-07-28 (`server/discover`, `tools/list`, `tools/call`); the `mcp` module, reached through a hook in `api.Site`; each tool through its route's operation (`api.operations`). | Every tool passes a contract test through `/mcp` that matches its route, for a success and a refusal. The transport tests cover each JSON-RPC error, each header check, notifications, `GET /mcp` and the Host and Origin checks. Claude Code connects with `claude mcp add --transport http` (or a `.mcp.json`), and an agent reads a level, pages a column and makes each change. Gate passed. |
| M18 | **The web page on the server.** `http-api.ts`; the contract suite against both `Api`s; the layout switched to HTTP; the Vite proxy. The page keeps its whole-board reads. | `npm run check` and `npm test` pass, with the suite green against both `Api`s. The page works in Chromium and Zen against the real server, starting from an empty board, and changes survive a server restart. Gate passed. |
| M19 | **UI pass.** The page as in the approved mockup (24/11/2026): a header with the trail by name; on a ticket, a details panel beside its board; the description folded, with Markdown shown; cards with the ID beside the name, progress as text and a comment count; "No tickets"; the comments sidebar over the board; on a phone, stage tabs with one column at a time. Live reload (added 24/11/2026): `GET /api/events` sends `changed` after each committed change, and the page re-reads (section 5). Plan: `.scratch/server/issues/08-m19-ui.md`. | `npm run check` and `npm test` pass; the page matches the mockup in Chromium and Zen at 1440×900 and 390×844, side by side; the server items S1 to S14 pass `zig build test`, the TCP tests of `/api/events` included, with the three Zig reviews in the gate; gate passed. |
| M20 | **The page reads one level at a time.** `getLevel`, `listColumn` and paged comments in `Api`, the fake and the page (`getTicket` was not needed); columns that load more when scrolled near the end; the sidebar that loads more comments; the `types.ts` limits from section 4; the whole-board routes and the store's whole-board reads removed. | Both test suites pass. In Chromium and Zen, a level with 5,000 tickets in one column scrolls and loads in pages, and a drop among loaded cards lands where it was dropped. Gate passed. |
| M21 | **Proof of scale.** The `bench` executable, both full-size files, the load mix and the one-level case; the WAL checkpoint off the commit path (M21.17c); the store closed on stop (M21.17d). | The bench measures every target in section 4, with the load mix at 10 clients on one 10-core machine (decision D-2 on TL-73, 26/11/2026). One change kind, `schedule`, missed its 5 ms target (p99 9.11 ms; section 4, "Measured (M21, 26/11/2026)"). The bench report records the move to the middle (index 499,999), the re-key time and the file sizes. The report and any fixes it needed are on the ticket. Gate passed. |
| M22 | **Steady tail, smaller writes, a stop that ends.** The cause of the rare 10 to 58 ms stalls looked for, and the likely one (macOS delaying new connects at the bench's rate) kept out of the bench's times; 1 KiB pages, with a one-off rebuild of a file at another page size, so a change writes about a third of the bytes; `Server.stop` with no wake connection; after the gate's first bench runs, the search index's merges off the write (migration 11 and the checkpoint thread's merge steps) and the one-level case warmed before it is timed. | The stalls' cause named with its evidence; three default bench runs in a row meet every p99 target with no send over 20 ms; the write probe gives a change's bytes by table, before and after, and a change writes at most 61 KB on average on the full board, on the schema before M22a's search index; a stop ends within 1 s with no client; gate passed. |
| M22a | **Search and ticket colours.** Server half: FTS5; migrations 7 (the colour), 9 (the search index) and 10 (its triggers); `store.search`; `PUT /api/tickets/{id}/colour` and `GET /api/search?q=`; `set_ticket_colour` and `search_tickets`; the bench's search case and probe G. Web half: see `web/MILESTONES.md`. | `zig build test` passes with the item tests; search reads its index with no full scan; the bench records search at full size, and probe G the write time the index adds to each change kind (results on the ticket); `npm run check` and `npm test` pass, the contract suite against the fake and the real binary; the browser check passes in Zen and Chromium; gate passed. |
| M23 | **Live updates, lean (web only).** The polling fallback (a page whose stream the browser gave up reads again every 10 s until a stream opens; section 5) and the proof of the 200 ms target in Chromium and Zen, a column scrolled deep included. The event kinds, `rank`, the event buffer and `reload` are outside it: M21's numbers and M23's browser check show a change reaches another page within 200 ms (decided 26/11/2026; `.scratch/server/issues/13-m23-live-updates.md`). | Tests cover each case in its ticket's table of events and gaps. In Chromium and Zen, a change from the HTTP API and from MCP shows on an open page within 200 ms at the top level, on a ticket's own level and with a column scrolled 20 pages (`live-real.mjs`; times in section 5). `npm run check`, `npm test` and `zig build test` pass. Gate passed. |

Order:
- **M13 to M17:** the server, the HTTP API and MCP come first, with level reads from the start. This answers the operator's main ask first: agents on the board.
- **M18 to M20:** the page moves to the server, gets the UI pass from the operator's audit (M19, added 24/11/2026, which moved level reads and the later milestones up by one), and then moves to level reads.
- **M21:** the targets measured on what the page and MCP both use.
- **M22:** the tail, the write size and the stop (TL-164), from M21's bench and its review.
- **M23:** live updates, lean: the polling fallback and the 200 ms proof in browsers (its ticket), after the page reads one level at a time.

## 11. Decisions (answered by the operator, 23/11/2026)

1. **Server language: Zig.** The module plan, the guides, the gate and `vendor/` fit it. The contract suite (M18) keeps the two copies of the rules the same.
2. **Milestone order: MCP straight after the HTTP API.** The page moves to the server after MCP.
   - Level reads are built into the store from M14 and into the API from M16, so nothing is rewritten.
   - Only the page's switch to level reads is a later milestone (M20).
3. **Access: local only now.** The server listens on `127.0.0.1`, with Host, Origin and JSON-only checks. A bearer token comes later.
4. **First data: an empty board.** The seed stays for the tests and the fake `Api`.
5. **Scale: the targets in section 4, with one change.** Sub-tickets work like any ticket.
   - Any one level, the top level included, holds up to the board total of 1,000,000 tickets.
   - The 1,000 sub-tickets limit is removed.
   - Order uses position keys, so a move changes one row.
   - `moveTicket` keeps its `(column, index)` input, and the server turns the index into a key.
   - Each column of a level is paged: 50 tickets first, then 100 at a time, with a cursor.
   - The bench has a case with 1,000,000 sub-tickets in one level (999,999 as built, as the board's limit of 1,000,000 tickets counts the parent; section 4).
   - On the page, a column loads more tickets when the operator scrolls near its end.
6. **MCP position: inside the server** (Option A, section 1).
