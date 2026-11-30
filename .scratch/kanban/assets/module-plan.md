# Module plan

Agreed with the operator on 03/11/2026. Covers **MVP0**. Changed on 23/11/2026 by the [server design](../../server/design.md): SQLite in place of Postgres, the Zig code in `server/`, and MCP straight after the HTTP API (M17). Where this plan and the design differ, the design wins. One repository; every Zig module is exported on its own (`b.addModule`) with its own test step (`zig build test-<module>`) and a small example, following [`docs/STYLE.md`](../../../docs/STYLE.md) and [`docs/TIGER_STYLE.md`](../../../docs/TIGER_STYLE.md). Dependencies are vendored (`vendor/`); nothing is fetched at build time for the Zig code.

## MVP0

A kanban board of tickets, no users. A **ticket** has an ID, a name, a column (To do, In progress, Done), a start date and a due date, and a checklist of **tasks** (title, done or not). The whole ticket moves between columns; scheduling is the ticket's dates, not per task. Overdue tickets are marked. Prototype: [ticket board](../prototypes/ticket-board-PROTOTYPE.html) (the model, not the UI).

## How it is built

| Topic | Decision |
|---|---|
| Server | Zig |
| Database | SQLite, one file, owned by the server (changed 23/11/2026; was Postgres) |
| Interface | JSON API for the web page (from M18). The MCP tools (M17) call the same operations as the routes |
| Front end | SvelteKit 3 static site (Svelte 5, TypeScript) over the JSON API; see `web/BRIEF.md` |
| MCP | MCP over HTTP inside the main server, built straight after the HTTP API (M17) |
| Hosting | Local: the server and its SQLite file are on the developer's machine |
| Tests | `zig build test-<module>` per module, plus API tests that start the server on a throwaway SQLite file; `zig build test` runs them all and must pass before each commit |
| Delivery | Thin end-to-end slices (database, API, page), each usable when it lands, one MR with tests per slice, code kept in small modules |

## Modules (dependencies point downwards)

| Module | Owns | Depends on | I/O |
|---|---|---|---|
| `web` | The front end: SvelteKit 3 with `adapter-static`, Svelte 5, TypeScript, small composable components. All data goes through one `api.ts` whose types are the API contract. Until `api` exists, `api.ts` keeps data in memory, saved to localStorage and seeded with fake tickets | none at runtime (static files) | browser |
| `board` | Tickets, tasks, columns and dates, and their rules (for example start not after due) | std | none |
| `sqlite` | A thin wrapper over SQLite's C API: connections, statements, errors, transactions. The only module that calls SQLite (added 23/11/2026) | vendor/sqlite | database |
| `store` | The SQLite schema and its migrations, the connection settings, the open store (one writer, a set of readers); loads and saves board data | board (from M14), sqlite, vendor/log (vendor/snapshot in tests) | database |
| `api` | JSON endpoints matching `web`'s `api.ts` contract, on `std.http.Server` | board, store | HTTP |
| `mcp` | The MCP tools at `POST /mcp`, one per operation (added 23/11/2026) | board, store | HTTP |
| `server` | Executable: arguments, start-up (opening the store, migrations), wiring, serving `web`'s built files | all | process |

A later release adds users and login, and a done note (one line plus optional links or files) when a ticket moves to Done.

## Limits (placeholders, each settled in its module's M1)

Superseded: the limits now in force are in `web/MILESTONES.md`, and the server's targets are in the [server design](../../server/design.md), section 4. The table is kept as the first draft.

| Limit | Placeholder |
|---|---|
| Tickets on the board | 256 |
| Tasks per ticket | 64 |
| Ticket ID | 32 bytes |
| Ticket name, task title | 256 bytes |
| JSON request body | 64 KiB |
| Postgres pool | 4 connections |

## Build order

1. `web` first, complete, with no backend, to find quickly what needs to change.
2. Then the server milestones M13 to M23 in `server/MILESTONES.md`: `sqlite`, `store`, `board`, `api`, `mcp` and `server`, with SQLite vendored (changed 23/11/2026; was `board` with `pg`).


## pg

Not used: SQLite replaced Postgres on 23/11/2026. The research in [research/pg-zig.md](../research/pg-zig.md) is kept as a record.

## Versions (npm `latest`, checked 03/11/2026)

Svelte 5.57.3, SvelteKit 3.1.1, `@sveltejs/adapter-static` 4.0.1, Vite 8.3.5. Pinned exactly in `web/package.json` with a committed lockfile.
