# M13: Skeleton and SQLite

Type: task
Labels: wayfinder:task
Mode: HITL
Status: in progress
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: none

## Goal

Start the Zig server in `server/`. It opens one SQLite file with the settings in the design (section 3) and brings the file to the newest schema with numbered migrations. It does not answer HTTP yet (M16).

Done when:
- `zig build test` passes. The tests cover:
  - a new file migrated to version 1;
  - a second start that changes nothing;
  - a newer file refused;
  - an older file copied before it is migrated;
  - the settings read back;
  - a schema snapshot.
- `server --db <file>` migrates a file and exits cleanly.
- The gate is passed: `mr-review`, `STYLE.md` and `TIGER_STYLE.md`, each in a separate subagent.

Seams under test (approved by the operator on 23/11/2026):
- the `sqlite` module's public types: `Database` and `Statement`;
- `store.migrate` with a list of migrations given by the test;
- `store.Store.open` on a temporary file;
- the `server` executable's argument parser.

Out of scope: tickets and comments (M14 and M15), HTTP (M16), the reader pool's use by requests (M16), and the bench (M20).

## Plan

- [x] 1. **Build skeleton.**
  - Add `server/build.zig` and `server/build.zig.zon` (Zig 0.17).
  - Add the modules `sqlite` and `store` (`b.addModule`) and the executable `server`.
  - Add one test step per module (`zig build test-sqlite`, `test-store`, `test-server`) and `zig build test` to run them all.
  - Add one empty test per module, so each step runs.
  - Add `vendor/log` as a path dependency.
- [x] 2. **Vendor SQLite.**
  - Put the amalgamation of the latest SQLite release (`sqlite3.c`, `sqlite3.h`) in `vendor/sqlite/`, with its version and SHA3-256 hash from sqlite.org.
  - Add a row in `vendor/README.md` (public domain, no local changes).
  - `build.zig` compiles it with `SQLITE_THREADSAFE=2`, `SQLITE_DQS=0`, `SQLITE_DEFAULT_MEMSTATUS=0`, `SQLITE_OMIT_LOAD_EXTENSION` and `SQLITE_OMIT_DEPRECATED`.
  - Test: `sqlite3_libversion()` gives the vendored version.
- [x] 3. **`sqlite.Error` and the result-code mapping.** One function turns a SQLite result code into a Zig error (`Busy`, `Constraint`, `Corrupt`, `ReadOnly`, `Full`, `CantOpen`, `Misuse`, `Other`). The connection keeps SQLite's message for the log. Test: each mapped code, and an unknown code gives `Other`.
- [x] 4. **`sqlite.Database`: `open` and `close`.**
  - `open` takes a path and a mode (`read_write_create` or `read_only`) and always sets `SQLITE_OPEN_NOMUTEX` and `SQLITE_OPEN_EXRESCODE`. `close` is its pair.
  - Test: a temporary file opens and closes.
  - Test: opening a missing file read-only gives `CantOpen`.
- [x] 5. **`sqlite.Database.exec`.** Runs SQL text with one or more statements and no results (`sqlite3_exec`), for migrations and settings. Test: two `CREATE TABLE` statements in one call; bad SQL gives an error with a message.
- [x] 6. **`sqlite.Statement`: `prepare` and `finalize`.** `Database.prepare` compiles one statement, and `finalize` is its pair. Test: a good statement prepares; a statement with extra text after it is refused, so no SQL is silently ignored.
- [x] 7. **`Statement.bind`.** Binds `i64`, text and null by position. Test: insert one row with each kind, then read the row back with the `sqlite3` C calls.
- [x] 8. **`Statement.step` and the column readers.**
  - `step` returns `row` or `done`.
  - The column readers are `int`, `text` (valid until the next step) and `isNull`.
  - `reset` makes the statement ready to run again.
  - Test: read three rows in order, then `done`. Run the same statement again after `reset`.
- [x] 9. **`Database.transaction` helpers.** `beginImmediate`, `commit` and `rollback`.
  - Test: rolled-back rows are gone.
  - Test: committed rows stay after the file is reopened.
- [x] 10. **`store.settings`.** One function applies the settings table in design section 3 to a write connection. Read connections get `query_only` and the same `busy_timeout` and `cache_size`. Test: each setting reads back on a temporary file, and `journal_mode` reads `wal`.
- [x] 11. **Migration 1.**
  - `server/src/store/migrations/0001_initial.sql` holds the schema in design section 3: `ticket`, `stage_count`, `comment`, `comment_rollup` and `totals`, with their indexes.
  - `store.migrations` is the embedded list `{ number, sql }`.
  - Test: the schema after migration 1 matches a snapshot of `sqlite_schema` (`vendor/snapshot`).
- [x] 12. **`store.migrate`: apply newer migrations.**
  - It reads `user_version`, then runs each newer migration from the list it is given, in order.
  - Each migration runs in its own transaction, which also sets `user_version`.
  - Test: a new file ends at version 1.
  - Test: a second run changes nothing.
  - Test, with a list of two test migrations: a file at version 1 ends at 2.
  - Test: a migration that fails leaves the file at its old version.
- [x] 13. **`store.migrate`: refuse a newer file.** A file whose `user_version` is higher than the last migration in the list gives `error.SchemaNewer`, and nothing in the file changes. Test.
- [x] 14. **`store.migrate`: copy before migrating.**
  - A file at a version above 0 that needs a migration is first copied with `VACUUM INTO '<file>.before-<n>'`. If that copy already exists, `migrate` fails instead of overwriting it.
  - Test: the copy is at the old version, and the file is at the new one.
  - Test: a new file gets no copy.
  - Test: an existing copy stops the migration.
- [x] 15. **`store.Store`: `open` and `close`.**
  - `open(path, readers)` opens the write connection, applies the settings, migrates, then opens `readers` read-only connections.
  - `close` closes them in reverse order.
  - Allocation happens only in `open`, as TigerStyle asks.
  - Test: open a temporary file with 8 readers, read `user_version` through a reader, then close.
- [x] 16. **`server` arguments.**
  - A parser for `--db <path>` (required) and `--readers <n>` (default 8, from 1 to 64).
  - Test: good arguments are parsed.
  - Test: a missing `--db`, an unknown flag, or `--readers` outside 1 to 64 each gives a usage error.
- [ ] 17. **`server` main.**
  - It parses the arguments and opens the store.
  - It logs the file, its schema version and the SQLite version with `vendor/log`, then closes the store and exits 0.
  - On an error, it logs once and exits 1.
  - Test (build step): run the binary on a temporary file, then check the exit code and the file's version.
- [ ] 18. **Docs.**
  - `server/BRIEF.md` (what the server is, and its stack).
  - `server/MILESTONES.md` (the table from the design).
  - The `server` line in `kanban/CLAUDE.md`'s module list.
  - The module plan updated: SQLite in place of Postgres, the `server/` layout, and MCP from M17.

Each item gets the three reviews, its findings applied, and its own commit (`M13.1: build skeleton`, and so on). Nothing is pushed.

## Comments

- 23/11/2026: the plan is written from [the design](../design.md), after the operator's answers to its section 11.
- 23/11/2026: the operator approved the plan and its test seams.
- 23/11/2026, decided without asking: Zig function and variable names are `snake_case`, as `TIGER_STYLE.md` says. `STYLE.md` overrides Tiger Style only for file names (rule 1.1), so the plan's `keyBetween` and `beginImmediate` become `key_between` and `begin_immediate`. Calls into `std` keep std's names.
- 23/11/2026, decided without asking: the Zig code is one build in `server/`, next to `web/`. The executable's root file is `server/src/server/main.zig`, not a `root.zig`, because nothing imports it.
- 23/11/2026, item 1 reviews. `mr-review`: pass, three nits, all applied: the test runs are named after their module, so a failure says which module failed; the module comments in `root.zig` use `//!`; the comment in `main.zig` no longer claims what `main` does not do yet. `STYLE.md`: no findings. `TIGER_STYLE.md`: three findings, all applied: the `standard*Option` calls pass their options explicitly; the test-step comment says why; each `refAllDecls` test says what it is for.
- 23/11/2026, item 2 built test first: a test that the linked library is 3.54.1 failed to compile (red), then passed once `vendor/sqlite` was built and linked. SQLite 3.54.1 is the newest release on sqlite.org's download page (23/11/2026). The zip's SHA3-256 matched the page before the two files were copied in. Decided without asking: `vendor/sqlite` is its own Zig package (`build.zig` and `build.zig.zon`, like `vendor/log`), giving the module `sqlite3` (the translated header) linked to a static library; `server/build.zig` takes it as a path dependency.
- 23/11/2026, item 2 reviews. `mr-review`: changes needed for one finding, applied: the test compares against `version`, not a second copy of "3.54.1"; a nit, applied: `SQLITE_OMIT_DEPRECATED` says why. `STYLE.md`: rule 1.4, `library.zig` is a small file; deferred to item 4, where its contents fold into `Database.zig`. `linked_version` stays, because item 17 logs the SQLite version with it. `TIGER_STYLE.md`: six findings, all applied: two lines over 100 columns in `server/build.zig` (one from item 1) are split; `linked_version` asserts that the linked library is the version the header names, paired with the comptime check; the test uses `version`; the build comments say why and are sentences; `addTranslateC` and `addCSourceFile` pass `link_libc` and `language` explicitly.
- 23/11/2026, item 3 built test first: tests for each mapped code, an extended code and an unmapped code failed to compile (red), then passed. Decided without asking: "the connection keeps SQLite's message" moves to item 4, where the connection type is written.
- 23/11/2026, item 3 reviews. All three reviews said `SQLITE_MISUSE` is a fault in the code, not the environment (`STYLE.md` 4.5, TigerStyle on assertions), so it is approved in advance: `Misuse` is no longer in `Error`, and `error_from_code` asserts it never sees MISUSE. This changes the plan's list of errors. `mr-review` and `STYLE.md` 1.3: `root.zig` re-exports the type as `sqlite.Error`; the test count shows the file's tests still run. `mr-review` and TigerStyle: the comment on `Error` now says why each error has its own name. TigerStyle: the mask is named `primary_code_mask`, and a comptime block asserts that three extended codes keep their primary code in the low byte. `mr-review` nit: the last test is named for what it checks. `STYLE.md` 1.4 and `mr-review` suggested folding `errors.zig` into `Database.zig` in item 4. Decided without asking: it stays its own file, because `Database.zig` and `Statement.zig` both use it, which 1.4's "don't over-merge" note allows.
- 23/11/2026, item 4 built test first: tests for a new file opening and closing, and for a missing file opened read-only, failed to compile (red), then passed. Decided without asking: `library.zig` folds into `Database.zig` (item 2's deferral), so the version check and `linked_version` live beside the connection. `testing.zig` holds the temporary-file helpers, which the store's tests will use too. SQLite's message moves again, to item 5: `exec` is the first call that needs it, and a failed `open` gives only `CantOpen`, so the caller (item 17) logs the path.
- 23/11/2026, item 4 reviews. `mr-review`: three should-fix findings, all applied: the helper builds its path from `std.testing.TmpDir.parent_dir_path`, not a second copy of `.zig-cache/tmp`; it takes a buffer of `max_path_bytes` by type, with a limit on the name and a comptime check that the longest path fits, so its `catch unreachable` holds; this comment records where the message went. Two nits, applied: the postcondition is one that can fail (the path starts with the parent path); the file comment names the version check. `STYLE.md`: three findings, all applied: the same buffer finding (4.3); the close after a failed open asserts OK instead of throwing the code away (4.3, 4.5); the file comment. `TIGER_STYLE.md`: six findings, all applied: the same two findings; `temporary_directory` spells out the `tmpDir` options and the test spells out `access`'s options; the `null` VFS argument says why; two more tests (a file that exists opens read-only; a file in a missing directory cannot be made); blank lines after each `defer`.
- 23/11/2026, item 5 built test first: tests for two statements in one call and for bad SQL with SQLite's message failed to compile (red), then passed. Decided without asking: the connection does not copy SQLite's message; `message` reads it from SQLite when asked (`sqlite3_errmsg`), so nothing is allocated or freed.
- 23/11/2026, item 5 reviews. `mr-review`: one should-fix, applied: `message` describes the most recent call, not the latest failure, so the comments say to read it straight after the failed call; a nit, applied: `exec`'s comment says the statements before a failing one stay, so a caller that needs all or nothing uses a transaction. `STYLE.md`: no findings. `TIGER_STYLE.md`: two findings, applied: the three `null` arguments to `sqlite3_exec` say why; `exec` asserts that the connection holds the code it returns, and `message` asserts that there is a failure to describe (a paired assertion).
- 23/11/2026, item 6 built test first: tests for a good statement, white space after it, and a bad statement with SQLite's message failed to compile (red), then passed. Decided without asking (changes the plan's wording): SQL in the server is fixed text in the code, so text after the statement is a fault in the code and `prepare` asserts it never happens (`STYLE.md` 4.5, TigerStyle), as item 3 did for MISUSE. It is not a returned error, so it has no test: a test cannot check a panic. Any test that prepares such SQL fails in Debug.
- 23/11/2026, item 6 reviews. `mr-review`: pass; one should-fix, applied: `prepare`'s failure branch asserts that the connection holds the code it returns, as `exec` does. Three nits, applied: white space is `std.ascii.whitespace` (SQLite also skips vertical tab and form feed); the comment says a comment after the statement also counts as extra text; the MISUSE comment in `finalize` says "a wrong handle". `STYLE.md`: no findings. `TIGER_STYLE.md`: the same failure-branch finding, plus the assertion that a failed prepare leaves no statement; applied.
- 23/11/2026, item 7 built test first: a test that binds an integer, text and null and reads them back with SQLite's own calls failed to compile (red), then passed. Decided without asking: `bind` takes one tagged union, `Statement.Value` (`STYLE.md` 3.4), not one function per kind. Text is bound without a copy (`SQLITE_STATIC`).
- 23/11/2026, item 7 reviews. `mr-review` and `TIGER_STYLE.md`: the comment on `Value.text` was wrong, because a reset keeps the bindings; it now says the bytes must stay valid until the parameter is bound again or the statement is finalized. All three reviews: the test's insert statement is freed with `defer` in its own block, so a failed check cannot leave it open when the connection closes. `mr-review` nits, applied: `bind`'s failure branch asserts that the connection holds the returned code, as `exec` and `prepare` do; the test reads the text with SQLite's byte count. `TIGER_STYLE.md`: a second test binds the edges, the lowest and highest `i64` and empty text (stored as text, not null). `STYLE.md`: the same `defer` finding; no others.
- 23/11/2026, item 8 built test first: a test that reads three rows in order, then done, then runs again after a reset failed to compile (red), then passed. Decided without asking: the readers are `column_integer`, `column_text` and `column_is_null` (snake_case, with a `column_` prefix so each says what it reads; `int` becomes `integer`, as TigerStyle asks for no abbreviations). Reading a column of the wrong type is asserted, because the server's SQL and schema are fixed.
- 23/11/2026, item 8 reviews. `mr-review`: pass; one should-fix, applied: two more tests, a failed step (a `UNIQUE` insert gives `error.Constraint` and SQLite's message, then runs after a reset) and a reset in the middle of the rows. A nit, applied: `column_text` asserts SQLite gave text, with the reason (no conversion runs). `TIGER_STYLE.md`: the same two, plus lengths are `u32`, not `usize` (also in item 7's test). `STYLE.md`: no findings.
- 23/11/2026, item 9 built test first: tests that a rolled-back insert is gone and a committed one stays after the file is opened again failed to compile (red), then passed. Decided without asking: the helpers are three methods on `Database` (`begin_immediate`, `commit`, `rollback`) that run the SQL through `exec`.
- 23/11/2026, item 9 reviews. All three found the same real fault, applied: after some failures (a full disk, an I/O error, a busy file) SQLite rolls the whole transaction back itself, so `rollback` asserted on a state the environment can cause. It now returns when no transaction is open; a test fills a file capped at 4 pages until `error.Full`, then rolls back and finds no rows. `mr-review`: `commit`'s comment says a failed commit may leave the transaction open, so the caller calls `rollback`; the `begin_immediate` comment no longer says "board" in the generic `sqlite` module. `TIGER_STYLE.md`: a private `in_transaction` states the state positively instead of six raw `autocommit` checks; a failed BEGIN asserts that it opened nothing; two more tests (a second rollback returns cleanly; a second connection gets `error.Busy` while the first holds the write lock). `STYLE.md`: the same rollback finding; no others.
- 23/11/2026, item 10 built test first: tests that read back each setting on the writer and on a reader failed to compile (red), then passed. Decided without asking: `store.settings` has `apply_writer` and `apply_reader`. The writer checks the mode SQLite gives back for `journal_mode = WAL` and returns `error.WalUnavailable` if it is not `wal` (a file system that cannot share memory), because the design depends on WAL. Readers also get `temp_store = MEMORY`, like the writer.
- 23/11/2026, item 10 reviews. `mr-review`: a test for `error.WalUnavailable`, applied (a database in memory never uses WAL). Its design note, decided without asking: 64 MiB of cache on every connection would let 8 readers and the writer use 576 MiB, over the design's 256 MiB target; readers now get 16 MiB each (writer 64 MiB, 192 MiB in all), and the design's settings table says so. M20's bench checks the memory. `--readers 64` could still reach about 1 GiB; item 16 keeps the 1 to 64 range, and the default stays 8. Nit, applied: the reader's settings are a named constant with reasons, like the writer's. `TIGER_STYLE.md`: both functions assert that no transaction is open (`Database.in_transaction` is now public); the journal pragma asserts exactly one row; the test helpers check for `done`; the same `WalUnavailable` test. `STYLE.md`: no findings; it noted that `settings.zig` may fold into `Store.zig` at item 15 if that is its only user.
- 23/11/2026, item 11 built test first: a schema snapshot test failed to compile (red), then passed and wrote the snapshot. The agent checked that a changed snapshot file fails the test. Decided without asking: `vendor/snapshot` is a dependency of `store` (tests only), and `zig build test -Dsnapshot=true` rewrites the snapshots in `server/snapshots/`.
- 23/11/2026, item 11 reviews. `mr-review`: the library opens its folder from the test run's working directory, so a run started elsewhere wrote a new snapshot and never compared; applied: every test run's working directory is `server/` (`setCwd`), and the folder is passed explicitly. A test now checks the `totals` row (1, 0, 0). The SQL comments carry the design's facts (stage values, date and time formats, `comment_count`). The repeated check of migration 1's number is gone. Its design note, decided without asking: the library writes a missing snapshot and passes, so a renamed test or a deleted file is not caught; accepted, because the snapshot file is in every diff a review reads, and the library has no local changes. `TIGER_STYLE.md`: eight findings, applied: the schema loop has a limit (`schema_objects_max`) and ends on `done`; a test inserts a row that breaks each rule (depth 0 and 33, stage 4, a start date alone, a repeated place at the top level, a second `totals` row) and expects `error.Constraint`; comments on the depth limit, the stages, `parent`'s missing ON DELETE (a ticket with sub-tickets cannot be removed), `comment_count` and `ticket_parent`; a description at the top of the snapshot test; noun names for the statements and the snapshot; `Migration.number` is a `u31`, which fits SQLite's signed `user_version`. Waived, with reasons: the snapshot file name has spaces and a colon because the library makes it from the test name; the SQL uses 2-space indents, since TigerStyle's indent rule is for Zig. `STYLE.md`: no findings.
- 23/11/2026, item 12 built test first: tests for a new file, a second run, version 1 to 2 and a failed migration failed to compile (red), then passed. Decided without asking: `migrate` and `version` live in `migrations.zig` with the list; `migrate` takes the list, so tests pass their own.
- 23/11/2026, item 12 reviews. All three: `user_version` is read from the file, which another program can set, so a negative value is an error (`error.SchemaUnknown`), not an assertion; a test sets -1. `STYLE.md` 4.3: a rollback that fails after a failed migration is logged with `vendor/log` (the store now imports `log`), not dropped. `mr-review`: `apply` asserts that a migration did not end its own transaction; under the lock it checks that the file is still one version behind (another process could have migrated it first), else `error.SchemaUnknown`; the second-run test no longer inserts a row it never reads. `TIGER_STYLE.md`: `apply` asserts its arguments and that no transaction is open; the version statement's buffer size comes from the named prefix and digit count, with a comptime check; `apply` reads the version back after the commit; the statement and the version read first have plainer names. Its finding that a newer file passes silently is item 13.
- 23/11/2026, item 13 built test first: a test that migrates to version 2 and then runs with a one-migration list expected `error.SchemaNewer` and got success (red), then passed. The check comes before any write, so the file is not changed, and item 14's copy will come after it.
- 23/11/2026, item 13 reviews. `mr-review`: pass; a nit, applied: the comment on `SchemaNewer` says any version above the last migration, not only one a newer binary wrote. Its second nit, left as it is: a newer binary that migrates the file between the check and the lock gives `SchemaUnknown`, not `SchemaNewer`; the file is still refused and unchanged. `TIGER_STYLE.md`: `migrate` asserts that the file ends at exactly the last migration; applied. `STYLE.md`: no findings.
- 23/11/2026, item 14 built test first: tests for the copy, no copy for a new file, and an existing copy failed to compile once `migrate` took a path (red), then passed. Decided without asking: the copy is named for the first migration about to run (`board.db.before-2` before migration 2), and is made with `VACUUM INTO ?1`, the path bound as a parameter. An existing copy gives `error.CopyExists`.
- 23/11/2026, item 14 reviews. All three: the path given to `migrate` and the file the connection opened were two sources of truth; applied: `Database.filename` reads the path from SQLite, and `migrate` takes no path. `mr-review` and `STYLE.md`: the comment on the existence check says `VACUUM INTO` already refuses a non-empty file, and the check is there to name the failure (and to keep an empty file too). `TIGER_STYLE.md`: the compound condition is split, with the "nothing to run" case asserted; the existence check is its own function `copy_exists`, with no second name for one connection; helpers are `migrate_copy` and `migrate_apply`, named for their caller; `migration_next` for the number; `migrate_copy` asserts its postcondition. Tests: the existing copy is shown to be kept (its table is still there), and a second run shows no copy. Left as nits: an over-long copy path gives `CantOpen`, as the comment says; "a new file gets no copy" checks one name, and the `migration_next >= 2` assertion covers a wrong call. `mr-review`'s design note: after a failed migration the copy stays, so every later start fails with `CopyExists` until the operator moves it; item 17's log must name the copy's path and say to move it.
- 23/11/2026, item 15 built test first: tests that open a store with 8 readers and refuse a newer file failed to compile (red), then passed. Decided without asking: the readers are a fixed array of `reader_count_max` (64) with a count, so the store has no allocator at all. `settings.zig` stays its own file (reviewed: it has its own concern and tests).
- 23/11/2026, item 15 reviews. `mr-review`: pass; two nits, applied: `close` says why the writer closes last (the last connection moves the WAL into the file and removes the WAL files, which a reader cannot do; reasoned from SQLite's WAL rules, not tested), and the module comment names the store. `TIGER_STYLE.md`: seven findings, applied: `open` builds the store in place through a pointer (it holds 65 connections), so the writer is not held twice; `reader_count_max` (renamed from `readers_max`) has a comptime check that it fits the `u8` count, and a reason for 64 (memory); `open` asserts its path; blank lines before each resource; a test opens with 1 reader and with 64. Not tested, as recorded in the file: the error path after some readers have opened, since nothing cheap makes the n-th read-only open fail. `STYLE.md`: no findings; its note applied: `settings.Error` names the `WalUnavailable` set once, and `Store.Error` uses it.
- 23/11/2026, item 16 built test first: tests for good arguments, the default and each wrong case failed to compile (red), then passed. Decided without asking: `Arguments.zig` is a type with `path` and `reader_count` and a `parse` that returns `error.Usage`; the usage text lives beside it for item 17 to print.
- 23/11/2026, item 16 reviews. `mr-review`: the usage text is built from `Store.reader_count_max`, not a second "64"; applied. Two nits, applied: a count must be digits only (`parseInt` alone takes "+8" and "0_8"), and a value that starts with "--" is a usage error (so `--db --readers` does not make a file named "--readers"). `TIGER_STYLE.md`: five findings, applied: at most 4 arguments (`arguments_max`), checked before the loop; an odd count is refused up front, and the loop asserts the pair positively; more assertions; `index` is a `u8`; more wrong cases (a repeated `--readers`, "256"). `STYLE.md`: `path` says it borrows from the arguments; applied. While applying them, the agent found and fixed its own mistake: an assertion that a count has at most 3 digits would have stopped the server on "0008"; a test now reads "0008" as 8.
