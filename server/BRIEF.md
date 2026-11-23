# server: brief

The board's server: one Zig program that owns the board's SQLite file. The web page and MCP clients reach the board only through it. The design, with the reasons and the targets, is [.scratch/server/design.md](../.scratch/server/design.md); the operator answered its decisions on 23/11/2026.

## What it does

- Opens one SQLite file (`--db`), makes it if it is missing, and brings it to the newest schema with numbered migrations embedded in the binary.
- Before it migrates a file at a schema version above 0, it copies the file to `<file>.before-<n>` (`n` is the first migration to run), so the operator can go back. It never overwrites an earlier copy: it stops and logs the copy's path for the operator to move. It refuses a file from a newer server, and a file at schema version 0 that already has a schema (another program made it, or its version was reset); it changes neither.
- One connection writes and a fixed set (`--readers`, 1 to 12, default 8) only read. The file is in WAL mode, so readers and the writer do not block each other. The writer keeps up to 64 MiB of cache and each reader 16 MiB, so even 12 readers keep the server within the design's 256 MiB.
- Today it opens the file, logs that it is ready and exits. The HTTP API (M16), MCP (M17) and live updates (M21) come later; see [MILESTONES.md](MILESTONES.md).

## How it is built

- **Zig 0.17**, one build in `server/` (`zig build`, `zig build test`). Each module has its own test step (`zig build test-sqlite`, `test-store`, `test-server`).
- **Modules:**
  - `sqlite`: a thin wrapper over SQLite's C API (connections, statements, errors, transactions);
  - `store`: the connection settings, the schema and its migrations, and the open store;
  - `server`: the executable.
  - Later: `board` (the rules and the position keys), `api` (HTTP) and `mcp`.
- **Dependencies** are vendored in `../vendor/` and nothing is fetched: SQLite 3.54.1 (the amalgamation); the operator's `log`, which carries `ztracy` (MIT; off unless `-Denable_ztracy`); and the operator's `snapshot` (tests only). Sources and commits are in `../vendor/README.md`.
- **Tests:** `zig build test` runs every module's tests and the built binary on a new file. `zig build test -Dsnapshot=true` rewrites the schema snapshot in `snapshots/`.
- **Style:** [`docs/STYLE.md`](../docs/STYLE.md) and [`docs/TIGER_STYLE.md`](../docs/TIGER_STYLE.md); functions and variables are `snake_case`, and a file that is a type is `PascalCase` (`STYLE.md` 1.1).

## Running it

```
cd server
zig build
./zig-out/bin/server --db board.db [--readers 8]
```

It exits 0 when the file is ready, and 1 with a logged reason when it is not.

## Rules

- The server listens on `127.0.0.1` only (from M16), with Host, Origin and JSON-only checks. A bearer token comes later.
- A new database starts as an empty board. The synthetic seed in `web/` is only for tests and the fake `Api`.
- No secrets or personal data in the code, the tests or the snapshots.
