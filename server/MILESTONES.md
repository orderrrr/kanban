# server: milestones

The server, its HTTP API, MCP and the web page's move to it. The design is [.scratch/server/design.md](../.scratch/server/design.md); tickets are in `.scratch/server/issues/`. Every milestone passes the gate in [`../CLAUDE.md`](../CLAUDE.md): three reviews for Zig (`mr-review`, `STYLE.md`, `TIGER_STYLE.md`), two for web (`mr-review`, `WEB_STYLE.md`).

## Decisions (with the operator, 23/11/2026)

- **Language:** Zig.
- **Order:** MCP straight after the HTTP API; the web page moves to the server after MCP. Level reads are in the store from M14 and in the API from M16.
- **Access:** local only (`127.0.0.1`, Host and Origin checks); a bearer token later.
- **First data:** an empty board.
- **Scale:** up to 1,000,000 tickets on the board, all of which may sit in one level, and 10,000,000 comments (design section 4); order by position keys; columns paged (50 first, then 100).
- **MCP:** inside the server, at `POST /mcp`.

## Milestones

This is a short form. The full "Done when" of each milestone is in the design, section 10, and the design wins.

| # | Milestone | Done when |
|---|---|---|
| M13 | **Skeleton and SQLite.** `server/build.zig`; SQLite vendored; the `sqlite` wrapper; the settings; migration 1; the migration runner with the copy and the refusal of a newer file; `server --db`. | `zig build test` passes; `server --db <file>` migrates a file and exits cleanly; gate passed. |
| M14 | **Tickets in the store.** Position keys; every ticket change in one transaction with the rules and the new limits; the kept counts; the level reads. | Zig tests cover every ticket case in `fake-api.test.ts`, the limits, moves and paging; no full scans; gate passed. |
| M15 | **Comments in the store.** Add and remove; the roll-up rows; paged, rolled-up comments; the temporary whole-board reads. | Zig tests cover every comment case, the roll-up at depth 1 and 32, and paging; gate passed. |
| M16 | **HTTP API.** The routes, the error shape, the 64 KiB body limit, the Host, Origin and JSON checks, `--port`, serving `web/build` (`--web`), `--check`. | API tests cover each route, error and refused request; gate passed. |
| M17 | **MCP.** `/mcp` at the pinned revision 2026-07-28 (`server/discover`, `tools/list`, `tools/call`), twelve tools through the routes' operations; the `mcp` module behind a hook in `api.Site`. | Each tool's contract test matches its route; the transport tests cover each error and header check; Claude Code connects and an agent makes each change; gate passed. |
| M18 | **The web page on the server.** `http-api.ts`; one contract suite against both `Api`s; the Vite proxy. | `npm run check` and `npm test` pass against both `Api`s; works in Chromium and Zen from an empty board; changes survive a server restart; gate passed. |
| M19 | **UI pass.** The page as in the approved mockup; see `web/MILESTONES.md`. On the server, live reload: `GET /api/events` sends `changed` after each committed change. | See `web/MILESTONES.md`; the server's items S1 to S14 on `.scratch/server/issues/08-m19-ui.md`. |
| M20 | **The page reads one level at a time.** Column and comment paging on scroll; the new limits; the whole-board routes and reads removed. | Both suites pass; a column of 5,000 scrolls in pages in both browsers; gate passed. |
| M21 | **Proof of scale.** The bench (`zig build bench`), both full-size files, the load mix and the one-level case; the WAL checkpoint off the commit path (a change checkpoints in its commit only past 10,000 pages); the store closed on stop. | The bench measures every target in the design, with the load mix at 10 clients on one 10-core machine (decision D-2 on TL-73, 26/11/2026). Its report also records the move to the middle (index 499,999), the re-key time and the file sizes. One change kind, `schedule`, missed its 5 ms target (p99 9.11 ms); the measured results are in the design's section 4. Gate passed. |
| M22 | **Steady tail, smaller writes, a stop that ends.** The cause of the rare 10 to 58 ms stalls looked for, and the likely one (macOS delaying new connects at the bench's rate) kept out of the bench's times; 1 KiB pages, with a one-off rebuild of a file at another page size; `Server.stop` with no wake connection; the search index's merges off the write (migration 11, merge steps on the checkpoint thread); the one-level case warmed before it is timed. | Three default bench runs in a row meet every p99 target with no send over 20 ms; a change writes at most 61 KB on average on the full board (on the schema before M22a's search index); a stop ends within 1 s; gate passed. |
| M22a | **Search and ticket colours (server half).** FTS5 in SQLite; migrations 7 (the colour), 9 (the search index of folded trigrams) and 10 (its triggers, in each change); `store.search` with the search rules (and, after the gate, rule 9's cap of 100,000 index rows, M22a.27, and rule 10's time limit of 5 s, M22a.28); `PUT /api/tickets/{id}/colour` and `GET /api/search?q=`; the MCP tools `set_ticket_colour` and `search_tickets`; the bench's search case and probe G of the index's write time, size and slowest searches. | `zig build test` passes with the item tests; search reads its index with no full scan; the bench records search at full size, and probe G the write time the index adds to each change kind (results on the ticket); gate passed. |
| M23 | **Live updates, lean (web only).** The polling fallback (a page whose stream the browser gave up reads again every 10 s until a stream opens; design section 5) and the proof of the 200 ms target in Chromium and Zen; the event kinds, `rank`, the buffer and `reload` are outside it (decided 26/11/2026; `.scratch/server/issues/13-m23-live-updates.md`). | A change from the HTTP API and from MCP shows within 200 ms in both browsers, a column scrolled 20 pages included (times in design section 5); gate passed. |
