# M16: The HTTP API

Type: task
Labels: wayfinder:task
Mode: HITL
Status: in progress
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: 03 (M15, signed off)

## Goal

The server answers HTTP on `127.0.0.1`. A new `api` module turns each request into one call to `store` and writes the answer as JSON. It covers every route in design section 6 except `/api/events` (M21) and `/mcp` (M17). The server also serves the web build at `/`. Every request passes the Host, Origin and JSON checks of design section 8, and no request body is over 64 KiB. The page itself does not move to the server yet (M18).

Done when (design section 10):
- Zig tests pass. API tests start the server on a temporary file. They cover:
  - each route;
  - each error code, in the order of `api.ts`;
  - each refused request (Host, Origin, Content-Type, body over 64 KiB, unknown route, malformed body or cursor);
  - cursors across pages, for columns and for comments.
- The binary starts, serves the API and the web build, and logs where it listens.
- The gate is passed (`mr-review`, `STYLE.md`, `TIGER_STYLE.md`, each in a separate subagent). M16 is resolved only after the operator signs it off.

The rules, from design sections 6 and 8 and `api.ts`:
- **Routes:** the table in design section 6, without `/api/events` and `/mcp`. IDs in the path are `TL-n` or `C-n`.
- **JSON:** every route takes and gives `application/json`. A `POST` or `PUT` without that Content-Type is malformed.
- **Answers:** `200` with the body, `201` for a created ticket or comment, `204` with no body for a removal.
- **Errors:**
  - a refusal gets `{ "code": "<ApiErrorCode>" }`: `404` for `not_found`, `409` for `has_sub_tickets`, `422` for every other code;
  - a malformed request gets `400` with no body: bad JSON, a missing or unknown field, a wrong type, an unknown column, an index that is not a safe whole number, an unknown route or query, or a bad cursor;
  - a body over 64 KiB gets `413`;
  - a refused Host or Origin gets `403`;
  - a whole-board read over 10,000 rows gets `503`;
  - a server fault gets `500` with no body, and the cause is logged with `vendor/log`.
- **Error order:** a malformed request fails before any rule. Then the order is `board.refusal.order`: `invalid_id`, `not_found`, `blank`, `too_long`, `bad_schedule`, `bad_position`, `has_sub_tickets`, `ticket_limit`, `depth_limit`, `comment_limit`. An ID in the path is parsed first, so `invalid_id` stays first.
- **Access:**
  - The server listens on `127.0.0.1` only, on `--port` (default 4180).
  - Host must be `127.0.0.1:<port>` or `localhost:<port>`.
  - An Origin, when the request has one, must be `http://127.0.0.1:<port>` or `http://localhost:<port>`.

Carried from M14 and M15 (recorded on their tickets and in the design's M16 row):
- Malformed requests are this layer's job. The store takes typed values, and IDs come in already parsed. The page's own cases are a malformed number body, an unknown column, and an index that is not a safe whole number (`Number.isSafeInteger`).
- **Cursors:**
  - A column cursor's key is checked with `board.rank.is_key` before `list_column`.
  - `before=C-0`, or any `before` that is not a comment ID, is refused before `list_comments`.
- **Memory:** a page of 50 comments (about 400 KB) is kept off small thread stacks.
- **The whole-board routes:**
  - Each starts its `200` on the first row, or after none, so a refusal before any row can still be `503`.
  - On a failure after rows are sent, the connection is closed.
  - Each has a write timeout, as a slow client holds a reader.

## Test seams (approved by the operator on 23/11/2026)

- **`api` pure parts**, with no socket and no store:
  - `Route.parse`: method and target to a route;
  - the column cursor's text, `format` and `parse`;
  - the request checks: Host, Origin and Content-Type;
  - the body parsers, one per body shape;
  - the status of each error.
- **`api.handle`** on a `Store` opened on a temporary file. A request goes in as raw HTTP bytes through `std.http.Server` on an in-memory reader, and the answer comes out on an in-memory writer. Tests check the status, the headers and the JSON body.
  - This covers each route, each error and refused request, and paging.
  - Tests see the store only through the API's own answers. As in M14 and M15, SQL is used only to set limits up and to write damaged rows.
- **The web files**, through `api.handle`, on a temporary directory.
- **`api.Server` over TCP** on `127.0.0.1`, on a free port. A few tests cover what only sockets show:
  - requests at the same time on every thread;
  - a full connection queue;
  - a slow client cut off by the timeouts;
  - a client that closes mid-answer.
- **`server.Arguments`**, for `--port` and `--web`.
- **The built binary**, run by `build.zig` as today.

## Plan

`api` module:
- [x] 1. **`api` module skeleton.** `src/api/root.zig`, wired in `build.zig` with `board`, `store` and `log`, with its own test step (`test-api`). Test: the step runs.
- [x] 2. **`api.limits`.**
  - Request body: 64 KiB. Request head: 16 KiB.
  - Socket read and write timeout: 10 s.
  - Connection queue: 64.
  - Default port: 4180.
  - Comptime checks, for example that the per-thread memory (item 11) times `reader_count_max` fits the design's 256 MiB with the store's cache.
- [x] 3. **`api.Route.parse`.** Method and path to a tagged union of the routes, with the IDs still as text, so the error order can parse them later. The query is split off. An unknown method or path is `Malformed`. Tests: each route; `top` and an ID for levels; each column name; a trailing slash; an unknown method; an unknown path.
- [x] 4. **`api.Query`.** Reads `after` (column routes) and `before` (comment route) from the query. A missing `after`, an unknown name, a repeated name or bad percent-encoding is `Malformed`. Tests: each case.
- [x] 5. **The column cursor's text.**
  - `format` and `parse` of `store.levels.Cursor` as `<number>.<rekey_count>.<key>`. It uses only `0-9`, `A-Z`, `a-z` and `.`, so it needs no encoding in a URL. Clients treat it as opaque.
  - `parse` checks the number's range and the key with `board.rank.is_key`. Anything else is `Malformed`.
  - Tests: round trip; each bad part; a key that is not a key.
- [x] 6. **`api.checks`.** Pure functions on header values:
  - Host is `127.0.0.1:<port>` or `localhost:<port>`;
  - Origin is absent or the server's own;
  - a `POST` or `PUT` has `Content-Type: application/json`, with an optional `charset=utf-8`.

  Tests: each accepted and refused value, including a missing Host, another port, `[::1]` and `null`.
- [x] 7. **Ticket bodies.**
  - `{ name, schedule, parent }`, `{ name }`, `{ schedule }` and `{ description }`, parsed with `std.json` into typed structs on a fixed buffer.
  - `schedule` is `null` or `{ start, due }` as strings. Whether the dates are real is the store's rule (`bad_schedule`).
  - A missing, unknown or wrongly typed field is `Malformed`.
  - Tests: each shape; each malformed case.
- [x] 8. **The place body.**
  - `{ column, index }`. The column is one of the four names, and `index` is a JSON integer with an absolute value of at most 2^53 − 1.
  - A safe index outside the store's range goes to the store as a position it refuses (`bad_position`). It is not malformed.
  - Tests: `1.5`, `1e3`, 2^53, a string, an unknown column, −1, and a large safe index.
  - The handler (item 15) refuses a safe index the store cannot hold (below 0, above `maxInt(u32)`) as `bad_position`, after `not_found`.
- [x] 9. **The comment body.** `{ text }`. Tests: a missing field, a number, an unknown field.
- [x] 10. **JSON answers.** Written straight to the answer's writer, so no answer needs a buffer of its own size:
  - `Ticket`: `{ id, name, column, schedule, parent, description }`, as `types.ts`;
  - `TicketComment`: `{ id, ticketId, text, at }`;
  - the ticket with its trail;
  - `Level`, `ColumnPage` and `CommentPage` (shapes under "Decisions for the operator").

  Tests: each against a known-good literal, with text that needs escaping (quotes, line breaks, control characters, emoji).
- [x] 11. **`api.Worker`.** The fixed memory of one request thread:
  - the head buffer and the body buffer;
  - the JSON parse buffer;
  - space for one `Level`, `ColumnPage` or `CommentPage`.

  The workers are made once at start-up, one for each reader, and are never on a thread's stack. Test: the comptime size check against the memory target.
- [x] 12. **`api.status`.** Maps each error to its answer:
  - each `board.refusal.Refusal` to `404`, `409` or `422` with its code;
  - `Malformed` to `400`;
  - a body over the limit to `413`;
  - Host or Origin to `403`;
  - `BoardTooLarge` to `503`;
  - everything else to `500`, logged.

  Test: every refusal in `board.refusal.order` has its status and code.
- [x] 13. **`api.handle`: the checks and the body.** It reads the head and copies the target (path and query) into the worker, as reading the body reuses the head's buffer; a target over `target_bytes_max` is `400`. Then it runs the Host and Origin checks (a repeated Host or Origin is `400`), the route, the Content-Type check and the body limit. A Content-Length over 64 KiB gets `413` before any read, and so does a longer body sent in chunks. Every answer says `Connection: close` (see "Decisions for the operator"). Tests on in-memory HTTP: each refused request, and a body of exactly 64 KiB.
- [x] 14. **`api.handle`: the level reads.** `GET /api/levels/top`, `GET /api/levels/{id}`, `GET /api/levels/{top or id}/columns/{column}?after=` and `GET /api/tickets/{id}`. Each runs on the worker's reader. Tests: each route; `invalid_id` and `not_found`; paging a column of 260 tickets to the end with its cursors; a bad cursor gives `400`.
- [x] 15. **`api.handle`: the ticket changes.**
  - `POST /api/tickets` gives `201`. The `PUT` routes for name, schedule, description and place give `200`, and `DELETE /api/tickets/{id}` gives `204`.
  - Each runs on the writer, which one mutex guards across the threads. Its result (a `Ticket`, a `Comment`) goes in the worker's `result`.
  - Tests: each route; each refusal with its status; the error order across a malformed body, `invalid_id` and `not_found`; a repeated `PUT` changes nothing.
- [x] 16. **`api.handle`: the comment routes.**
  - `GET /api/tickets/{id}/comments?before=C-n`, `POST /api/tickets/{id}/comments` (`201`) and `DELETE /api/comments/{id}` (`204`).
  - `before=C-0` and a `before` that is not a comment ID give `400`.
  - Tests: each route; paging 120 comments to the end; each refusal and its order.
- [x] 17. **`api.handle`: the whole-board routes.**
  - `GET /api/board` and `GET /api/comments` stream from inside the read transaction, through the store's visitor.
  - The `200` head and the `[` go out with the first row, or with `[]` when there is none.
  - `BoardTooLarge` before any row gives `503`. A failure after the first row is logged, and the connection is closed without the closing `]`.
  - Tests: empty, a few rows, 10,000 and one more (set by SQL); a damaged row after the first one ends the answer cut short.
- [x] 18. **The web files.**
  - `GET /` gives `index.html`, and `GET /<path>` gives that file under the `--web` directory, with its Content-Type from a short table: html, js, css, json, svg, png, ico, woff2 and txt.
  - A path with `..`, `\`, `%`, a NUL byte, or a part starting with `.` gets `404`, and so does a missing file.
  - Without `--web`, every web path gets `404`. Files go out in pieces through the worker's buffer, never read whole.
  - Tests on a temporary directory: each case, and a file larger than the buffer.

`api.Server`, over TCP:
- [x] 19. **The connection queue.** A bounded queue of accepted connections between the accept thread and the request threads. When it is full, the accept thread answers `503` and closes the connection. Tests: in order; full; a closed queue wakes every waiting thread.
- [x] 20. **`api.Server`.**
  - `start` listens on `127.0.0.1:<port>` and starts one request thread for each reader. Each thread owns its reader and its worker.
  - Each socket gets the read and write timeouts.
  - After an answer, the thread shuts down its sending side, then reads and drops what the client still sends (up to 64 KiB, within the read timeout) before it closes, so an answer given before the body was read is not lost to a reset.
  - `stop`, for tests and for a clean exit, closes the listener and the queue and joins the threads.
  - Test: start on a free port, one request, stop.
- [ ] 21. **TCP tests.**
  - As many requests at once as there are threads, reads and changes mixed: all are answered, and the counts check passes.
  - A full queue gives `503`.
  - A client that sends half a head, or reads no answer, is cut off within the timeout, and its thread serves the next request.
  - A client that never reads a whole-board answer large enough to fill the socket's send buffer (a few hundred KB) is cut off by the write timeout, so the reader's transaction is let go, and the thread serves the next request.
  - A client that closes during a whole-board answer does not stop the server (`MSG_NOSIGNAL`, or `SO_NOSIGPIPE` on macOS).

`server` module:
- [ ] 22. **`server.Arguments`: `--port` and `--web`.** `--port` takes 1,024 to 65,535 (default 4180), and `--web` takes a directory. `--check` opens and migrates the file, then exits, which keeps the binary test in `build.zig`. Tests: each flag, its default and its refusals.
- [ ] 23. **`server.main` serves.** It opens the store, checks that `--web` is a directory, starts `api.Server`, and logs `listening on http://127.0.0.1:<port>`. It runs until it is killed. SQLite's WAL keeps the file sound, and no signal handling is added. `build.zig`'s binary test runs `--check`. Test: the binary test, which now expects schema version 3.

Docs:
- [ ] 24. **Docs.**
  - `server/BRIEF.md`: the API, the flags and the threading.
  - The design, sections 6 and 8: the answer shapes and the decided points.
  - `server/MILESTONES.md`, if anything changed.

Each item gets the three reviews, its findings applied, and its own commit (`M16.1: api module skeleton`, and so on). Then the milestone gate. Nothing is pushed.

## Decisions for the operator

1. **The threading model.** Recommended:
   - **Threads:** a fixed pool of request threads, one for each reader (`--readers`, default 8). Each thread owns its read connection and its fixed memory.
   - **The writer:** one mutex guards it, and changes are short (target 5 ms).
   - **Accepting:** one thread accepts connections into a queue of 64, and a full queue gets `503`.
   - **One request per connection:** each answer says `Connection: close`.
   - **Timeouts:** 10 s for reads and for writes.

   This keeps memory fixed and bounds how long a slow or idle client holds a thread. Its cost is one new loopback connection per request, which takes microseconds.
   - The other choice keeps connections open (keep-alive). A browser keeps about 6 idle connections open, so it could hold most of the 8 threads, and MCP calls would wait.
   - Unbounded async tasks with `std.Io` would make memory grow with the number of clients.
   - SSE (M21) keeps its own pool, as the design says.
2. **Where the web build comes from.** Recommended: a `--web <dir>` flag, read at run time. `zig build` then does not depend on `npm run build`, and a new web build needs no new binary. Its cost is one more flag, and without it the page gets `404`. The other choice embeds `web/build` in the binary at build time. That gives one file to ship, but every page change needs a Zig rebuild, and the two builds become coupled.
3. **The JSON shapes of the level reads.** M19 adds them to `types.ts`, so they become the contract. Recommended:
   - `TicketCard`: `{ id, name, column, schedule, parent, progress: { backlog, todo, in_progress, done }, commentCount, rank }`.
   - `Level`: `{ trail: [{ id, name }], parent: Ticket | null, columns: { backlog: { count, cards, next }, todo: …, in_progress: …, done: … } }`.
   - `ColumnPage`: `{ cards, next }`. `next` is the cursor text or `null`.
   - The ticket route: the `Ticket` plus `trail: [{ id, name }]`, from the top down to its parent.
   - `CommentPage`: `{ comments: TicketComment[], next: "C-n" | null }`. `next` is the last comment's ID, for `before=`.

## Comments

- 23/11/2026: plan written from [the design](../design.md), sections 1, 4, 6, 8 and 10, from `api.ts` and `types.ts`, from what M14 and M15 carried, and from Zig 0.17's `std.http.Server` and `std.Io.net`. Decided without asking (each can change at approval):
  - The HTTP limits (body, head, timeouts, queue, port) live in a new `api.limits`, not `board.limits`. They are not board rules and the page does not share them.
  - A `POST` or `PUT` without `Content-Type: application/json` gets `400`, as a malformed request. The design lists `403` only for Host and Origin, and the page treats both as faults. A `DELETE` needs no Content-Type: a form cannot send one, and the server allows no preflight.
  - An unknown query name is `400`, as an unknown route is.
  - The column cursor is the text `<number>.<rekey_count>.<key>`. Clients treat it as opaque, and it needs no URL encoding.
  - `--check` keeps the binary test in `build.zig`, and it lets the operator migrate a file without serving it.
  - No signal handling: a kill leaves the WAL file sound.
  - Every answer streams to the socket after the store call, so no answer buffer is sized to the largest answer (a page of 50 comments with `\u` escapes could be 2.4 MB).
- 23/11/2026: the operator approved the plan and its test seams (through comms-3256), with the three decisions as recommended: the fixed thread pool with one writer mutex and `Connection: close`; `--web <dir>` read at run time; the JSON shapes as written. Condition: the design shows how M21's 64 event streams, and any streamed `/mcp` answer in M17, fit without holding the request threads. Done in design section 5 ("the hand-off"): a request thread checks the head, then hands the socket to the stream pool and goes back to the queue. Not built in M16. Run all 24 items, then the gate until a round finds nothing new; stop at "gate passed" for the sign-off.
- 23/11/2026, item 1 built test first: `zig build test-api` failed with "no such step" (red), then ran (green). Reviews: `STYLE.md` 1.3 (`root.zig` holds only imports, re-exports and the one `refAllDecls` block) and `TIGER_STYLE.md` and `mr-review` (a test pinned `board`'s limit value) are one fix: the wiring test goes, and `refAllDecls` shows the step runs. `mr-review` nits: `api` imports only `board`, `store` and `log`, as planned, and the executable imports `api` in item 23, when it first uses it. Not taken: `mr-review`'s "`server` never imports `sqlite`" (`main.zig` does).
- 23/11/2026, item 2 built test first: `api.limits` referenced before the file existed failed to compile (red), then the comptime checks passed. The item's memory check could not hold as the store stood: the writer's 64 MiB and 12 readers × 16 MiB already used all 256 MiB (280 MiB with the request threads). Decided, as the smallest change, recorded in the design's settings table and the BRIEF: each reader's cache is now 12 MiB (M13 set 16 MiB); each request thread gets `request_kib_max` (2 MiB: its stack, buffers and page space, checked in item 11); and `other_kib_reserve` (24 MiB) covers the rest of the process (accept thread, SQLite's own memory, the M21 streams, the binary). 64 + 12 × 12 + 12 × 2 + 24 = 256 MiB. The bench (M20) measures the real total and the read targets with the smaller cache. Reviews: `STYLE.md` no findings. `TIGER_STYLE.md`: compare in bytes, not by `/`; the cache total is `Store.cache_kib_max`, written once; the escape size is named and the description's body counts its JSON framing; the head check with a bare 1024 is dropped, and item 5 derives the longest target; the doc lists all a request thread holds. `mr-review`: the reserve (its option (a)), this record, and `reader_count_max`'s comment points to `api.limits`.
- 23/11/2026, item 3 built test first: the route tests failed against a stub that refused everything (red), then passed. Reviews: `STYLE.md` 1.3 and 2.3: `parse` is a method of `Route`, and `root.zig` re-exports `api.Route`, as the plan names it. `TIGER_STYLE.md`: asserts in every matcher and a postcondition on the query split; no compound conditions (the bare `/api` is refused on its own line, `board` and `comments` check the part count, then the method); the result type is `Route.Parsed`, apart from the raw `target`; `part_count_max: u8`; `match_comment` matches its siblings; `query_mark_index`; tests for an unknown resource, more methods and parts, and a web path with a query. `mr-review`: passed. Decided (its option (a)): the server takes origin-form targets only (`/api/board`); an absolute form (`http://host/api/board`) is `400`, as no planned client sends one to a local server.
- 23/11/2026, item 4 built test first: the query tests failed against stubs that refused everything (red), then passed. Reviews: `STYLE.md` 2.3: `api.Query` is a type (one field, the text after `?`) with `value`, `required` and `expect_empty` as methods, and `Route.Parsed` holds it; 4.3: the `catch unreachable` says why it cannot fail. `TIGER_STYLE.md`: more assertions (paired on the decoded length); a comptime check that the longest column cursor and comment ID fit `value_bytes_max`, which `mr-review` asked for too; the name is the enum `Query.Name` (`after`, `before`), so the query and the name cannot be swapped; the helper is `value_decode`, after the public methods; each test says what it covers; `expect_empty` is a verb. `mr-review`: passed; the encoding cases are in "each malformed query is refused". For the handlers (items 13 to 18), from `mr-review`: each route checks its query before it parses the ID in its path, so a malformed query is `400` before `invalid_id`; `POST` on the comments path calls `expect_empty`; a web file ignores its query (a cache-busting `?v=1` is normal).
- 23/11/2026, item 5 built test first: the round-trip and format tests failed against stubs (red), then passed. `api.column_cursor` gives `format`, `parse` and `text_bytes_max`, which `Query` now checks against, so the bound is written once (item 2's head check is not needed: `Query` bounds the cursor). Reviews: `TIGER_STYLE.md` and `mr-review`: `format` asserts the number is at most `generated_number_max`, the bound its `catch unreachable` relies on; `parse` asserts the same invariants on the way back (paired), and `parse_count` asserts its result; the leading-zero condition is split. `STYLE.md` 5.2: the length guard at the top of `parse` is gone, as every longer text fails on one of its parts (which also settles `TIGER_STYLE.md`'s untested-guard finding); the empty-text guard stays, now with its reason, as the split leading-zero check reads the first digit. Not taken: `mr-review`'s optional shared builder for `Cursor` in `parse` and the test helper.
- 23/11/2026, item 6 built test first: the check tests failed against stubs that refused everything (red), then passed. Reviews: `STYLE.md` no findings. `TIGER_STYLE.md`: the buffer is sized from the longest of `host_names` (computed at comptime), so the `catch unreachable` holds by construction (also `mr-review`); each header value is asserted within the head limit, and `is_own` asserts its port and result; the helper follows the public checks; the trim is inline; tests for a third Content-Type part, an empty parameter, and an origin in another case. `mr-review` passed, with decisions recorded: (1) a browser leaves out port 80, so on `--port 80` every request would be refused; item 22 now takes 1,024 to 65,535, which also keeps the server off the privileged ports. (2) M18's Vite proxy rewrites Host and Origin to the server's own, and the page keeps the default referrer policy (design section 6, step 5). (3) Item 13 refuses a repeated Host or Origin with `400` (RFC 9112), rather than take the first. Not changed: `content_type` takes only the exact forms (no quoted `"utf-8"`, no empty parameter), stricter than RFC 9110, as no planned client sends those; the doc says so.
- 23/11/2026, item 7 built test first: the body tests failed against a stub (red), then passed. `api.body` parses `Create`, `Name`, `Schedule` and `Description` with `std.json` on a fixed buffer. Reviews: `STYLE.md` 4.3/4.5, `TIGER_STYLE.md` and `mr-review`: `OutOfMemory` is `unreachable` with its reason (a string's copy grows in place to about 1.5 times its length, so twice the body holds it), not a `400` that would hide a sizing bug; the always-true end-index assert is gone; the size test is now the worst case (one escape, then plain text to the limit, so the whole string is copied), and shrinking the buffer to one body makes it fail (checked). `TIGER_STYLE.md`: the `std.json` options are passed explicitly, each with its reason; `parse_bytes_max` moved to `api.limits` and is counted in the request thread's memory check (also `mr-review`); the arena is `parse_arena`; tests for an unknown and a repeated field inside `schedule`, and `null` text. `mr-review`: the doc says every string is valid UTF-8, which `board.text` asserts, with tests for lone surrogate halves. Carried to item 8, from `mr-review`: `std.json` takes `1e3` and `1000.0` as the integer 1000, and an integer as an enum's tag, so the place body cannot parse `index` and `column` as plain `i64` and enum fields.
- 23/11/2026, item 8 built test first: the place tests failed against stub parsers (red), then passed. `Column` and `Index` parse themselves, so a column is only one of the four names as a JSON string, and an index only a JSON integer within ±(2^53 − 1). Reviews: `STYLE.md` 5.2: the integer-format check is gone, as `parseInt` already refuses fractions and exponents; it added only a refusal of `-0`, which `Number.isSafeInteger` takes, so `-0` is now index 0 (with a test; this settles `TIGER_STYLE.md`'s `-0` point). `TIGER_STYLE.md`: the range is asserted on the way out; both parsers take `allocate` from `parse`'s options, set in one place; `text`, not `digits`, before it is known to be one. `mr-review` passed: the `Index` doc says the handler, not the store, refuses an index the store's `u32` cannot hold, after `not_found` (item 15's plan says so too); a test for an escaped column name. Kept, as planned: `1e3` and `1000.0` are `400`, where the fake API's `JSON.parse` would take them; the page's `JSON.stringify` never writes them.
- 23/11/2026, item 9 built test first: the tests named `body.Comment` before it existed and failed to compile (red), then passed. Reviews: `STYLE.md` no findings. `TIGER_STYLE.md`: empty and blank text parse as sent, with a test, as refusing them (`blank`) is the store's call. `mr-review` passed; not taken: its optional nit to fold the comment tests into the shared one-field tests (they read clearly apart, as the place tests do).
- 23/11/2026, item 10 built test first: each answer's test failed against stubs that wrote nothing (red), then passed against known-good literals. `api.answer` writes `Ticket`, the ticket with its trail, `TicketComment`, `Level`, `ColumnPage` and `CommentPage` with `std.json.Stringify`. Reviews: `STYLE.md` no findings. `TIGER_STYLE.md`: paired asserts (an empty trail means a top-level ticket; a level's trail ends at its parent, or is empty at the top; a page with `next` is not empty, and a comment page with `next` is full; a schedule's start is not after its due date; IDs and keys valid); `api.answer.options` sets every `Stringify` option the shapes depend on, and the handlers use it too; the test text is `text_raw` and `text_json`. `mr-review` passed: all text goes through one `text` helper that asserts UTF-8, as `Stringify` would write other bytes as a number array; the module doc names the design, not a milestone. The comment page test now fills a page, as the new assert found its one-comment page with `next` could not come from the store.
- 23/11/2026, item 11 built test first: a size test named `Worker` before it existed and failed to compile (red); the worker's budget is now a comptime check, and a 2 MiB thread stack fails it (checked). Item 11 holds more than its plan named, from items 10, 13 and 15: an answer buffer (the socket writer's, `answer_buffer_bytes`, 16 KiB), a thread stack size (`thread_stack_bytes`, 512 KiB, macOS's default for a secondary thread; the store's stack values are at most one 16 KB `Ticket`), the ticket read with its trail, and a change's `Ticket` or `Comment`. A worker is about 626 KB; with its stack, about 1.1 MiB of the 2 MiB per thread. Reviews: `STYLE.md` no findings. `TIGER_STYLE.md`: the space is `result: Result`, as "read" already means a socket read here; `limits` drops its partial size check, as `Worker` checks the whole. `mr-review` passed, with rules now on the fields: the head buffer is the socket reader's, and reading the body reuses it, so the target is copied first into `target_buffer` (`target_bytes_max`, 1 KiB; item 13's plan says so); the answer buffer is the socket writer's, and a streamed answer uses `respondStreaming` with no buffer and no transfer encoding (`Connection: close`). Carried to item 21: the TCP tests run the threads with `thread_stack_bytes` through the deepest paths (a level at depth 32, the longest escaped description, a whole-board answer).
- 23/11/2026, item 12 built test first: the status tests failed against a stub that answered 500 for everything (red), then passed. `status.of` maps any error to its answer. Reviews: `STYLE.md` no findings. `mr-review`: `Known` (the refusals and the four request faults, `Fault`) is the one source: `of` finds the cause among `Known`'s names, and `of_known` switches over every member with no `else`, so a new member cannot go without a status; the refusal test lists the ten statuses and codes as literals from the design and `types.ts`, not the code's own switch, and checks it has a row for each refusal. `TIGER_STYLE.md`: `of_known` asserts a code goes with a refusal's status only, and with every one; a comptime check that no fault shares a refusal's name (Zig merges equal names); the error is `cause` and the answer `failure` throughout; no negated `continue`. For the handlers, from `mr-review`: `of` does not log, so the handler logs each 500 once with `vendor/log`; std's client faults (`HttpHeadersOversize`, `HttpHeadersInvalid`, `HttpRequestTruncated`, an over-long body) become `Malformed` or `BodyTooLarge` before `of`, so they are not logged as server faults (item 13); after a whole-board answer's first row, the handler logs and closes, and does not call `of` (item 17); item 18 decides whether a missing web file's 404 has a body.
- 23/11/2026, item 13 built test first: the request tests failed against an empty `handle` (red), then passed. `api.request.handle` reads the head, copies the target, checks Host and Origin (each at most once), parses the route, checks the Content-Type and reads the body under its limit. A request that passes every check ends in `error.RouteNotBuilt` (500) until items 14 to 18 add the routes. Reviews: `STYLE.md`: no `Context` struct with one field (2.4): `handle` takes `port`; the code's buffer is sized from the longest refusal code at comptime, so its `catch unreachable` holds by construction (also `TIGER_STYLE.md`); flat guards for the body's length. `TIGER_STYLE.md`: asserts in every helper (the copied target, the header values, the body, the answer's status and body); `respond`'s options are all passed, each with its reason; `cause` is the error and `failure` the answer throughout; `code_json_buffer` and `request_text`; the helpers named for `handle_route`; blank lines around each allocation; the test helpers are `test_http`, with their constants first. `mr-review`: a body shorter than its Content-Length is `400` (std ends that read early without an error); an `Expect` other than `100-continue` is `400`, not a logged 500; a request with neither a length nor chunks has no body (RFC 9112), so a `POST` or `PUT` without one is `400`; `parse_buffer`'s doc says it is the body reader's transfer buffer until the body is read. New tests: a short body, a broken and a cut chunk, a `GET` with chunks, a `POST` with no length, an unknown `Expect`, a `413` asked to continue gets no `100 Continue`, a request that continues gets it, the own Origin passes, and a target at its limit passes. Not tested here: an oversize head, as a fixed reader's buffer is the whole request; item 21 covers it over TCP. Decided (`mr-review`'s option (a)), for item 20: after an answer, the thread shuts down its sending side and drops what the client still sends, bounded, before it closes, so a `403` or `413` sent before the body is read is not lost to a TCP reset.
- 23/11/2026, item 14 built test first: the route tests failed against stub routes (red), then passed. `api.routes` serves `GET /api/levels/{top or id}`, the column pages and `GET /api/tickets/{id}`, each streamed as JSON through `respond_json` (no length or chunks, as the connection closes); `handle` takes the thread's reader. Reviews: `STYLE.md` no findings. `TIGER_STYLE.md`: asserts in each route that pair with the store's (the level's parent, a full page with `next`, the ticket read back); `ticket_get_write`; an `errdefer` so a failed test setup removes its directory; blank lines around each allocation; the test parse passes its `std.json` options; `next_copy` checks the cursor fits. `mr-review`: the ticket's error-order case uses a bad ID, so a wrong order would show; tests for `Expect` on a read (`100-continue` gets no `100 Continue`, an unknown one is `400`); a test checks the answer's `content-type: application/json` and that it has no length or chunks; the store exports its test helpers (`store.testing`), so `api` reuses them and no longer imports `sqlite` (item 1's imports hold again); the API's test helpers are their own file, `test_http.zig`, and `Error` lives in `routes.zig`, so `request.zig` and `routes.zig` no longer import each other; a column under a ticket is paged to its end too. Kept: `respond_json` takes a status, as item 15 answers `201`.
- 23/11/2026, item 15 built test first: the clock's test and the change route tests failed against stubs (red), then passed. `api.Changes` holds the store, one `std.Io.Mutex` on its writer, the io and a clock; each change route parses its query and body, then its ID, then takes its turn at the writer (`begin`/`end` around exactly one store call) and answers after the lock is released. Create is `201`, removal `204` with no length. A safe index the store cannot hold becomes `index_beyond` (`maxInt(u32)`, past every column), so the store refuses it as `bad_position` after `not_found`. `store.time` is exported. Reviews: `STYLE.md`: the clock (`clock_real`, `time_from_nanoseconds`) lives in `store/time.zig`, beside `Time`; the lock has its default; `clock_real` clamps a system clock before 1970 or after 9999 to what a `Time` can hold, so the asserts stay programmer checks. `TIGER_STYLE.md`: a change route takes its ID and body as one `Change`, so the two texts cannot be swapped; more asserts (a create lands in Backlog, a cleared schedule is `none`, the trimmed description is no longer than sent); no alias; blank lines after each `defer changes.end()`; `Changes` is set up in place, as its lock must not move; the error-order test is split by route, each under 70 lines, with a shared `expect_refusals` (item 13's long test is split too). `mr-review` passed: tests for `too_long` (name, description), `depth_limit` (a chain of 32) and `ticket_limit` (the count and last number set by SQL), and for `not_found` before `bad_schedule` and `invalid_id` before `bad_position`; the repeated-move test compares the level before and after, with two tickets in the column; a removal's `begin` says it stamps no time.
- 23/11/2026, item 16 built test first: the comment route tests failed against stubs (red), then passed. `routes.comment_list` (a `before` that is not a comment ID, `C-0` included, is `400`, before the ticket's ID is parsed), `comment_add` (`201`) and `comment_remove` (`204`) follow items 14 and 15. Reviews: `STYLE.md` no findings. `TIGER_STYLE.md`: the list asserts, paired with the answer's, that a page with `next` is full and ends at `next`, and that it is newest first, before the cursor; an added comment has a number and text. `TIGER_STYLE.md` and `mr-review`: a test that a query on the add route is `400` before `invalid_id`; the error-order test says what it covers for all three routes. `mr-review` passed; the paging test checks each page's size (50, 50, 20) and counts all three pages.
- 23/11/2026, item 17 built test first: the whole-board tests failed against stub routes (red), then passed. `GET /api/board` and `GET /api/comments` stream through `BoardStream`, the store's visitor, from inside its read transaction: the `200` and `[` go out with the first row (or `[]` with none), so `BoardTooLarge` before any row is `503`; a failure after the answer began is logged (not when the client left) and the answer stays cut short, with no second answer. `routes.Error` is now `RouteError`, as the visitor's own error set must be named `Error` for the store. Reviews: `STYLE.md` 3.1/3.6: the answer once begun is one optional (`begun: ?Begun`), not a `started` flag beside two undefined fields. `TIGER_STYLE.md`: the limit test builds its SQL from `whole_board_count_max`; the visitor counts its rows and asserts the count and the comments' order, paired with the store's; `fail` states its cases positively. `mr-review`: one helper writes a JSON answer's head (`respond_json_start`) for both `respond_json` and `BoardStream`; a test for a client that stops reading partway (the answer cut short, no second answer); `fail` asserts `BoardTooLarge` cannot come after the answer began; carried to item 21: a test that the write timeout lets go a reader held by a client that never reads a large whole-board answer (added to its plan). For item 20, from `mr-review`: decide whether the socket writer is flushed after an answer cut short.
- 23/11/2026, item 18 built test first: the web tests failed against a stub that found no file (red), then passed. `api.web.serve` serves the `--web` directory at `/` (`/` is `index.html`), with a Content-Type from a short table and the file's length, read and written a piece at a time through the worker's buffers. `api.Site` (the port, the web directory, the io) replaces `handle`'s `port`. A missing web file is `WebNotFound` (`404`, no body; item 12's question); one that is there but cannot be read is `WebFileUnreadable` (`500`, logged). Every route is now served, so `RouteNotBuilt` is gone. Reviews: `mr-review` found a blocker, fixed: `..` inside one part (`/a..b.js`) passed the part checks and failed the closing assert, so one `GET` could crash the server; `..` anywhere in the name is now refused first, with tests. `mr-review` and `TIGER_STYLE.md`: `openFile` passes every option, with `.resolve_beneath = true` (a symlink in the build may not lead out; macOS and FreeBSD refuse it, Linux ignores the flag) and `.allow_directory = false`; a test shows a link inside is served and one out is not (removing the flag fails it, checked). `mr-review`: a name too long for the file system (`NameTooLong`, `BadPathName`) is `404`, not a logged `500`; the buffer docs say a web file reads through the body buffer and writes through the parse buffer; a test that a NUL byte is refused. `TIGER_STYLE.md`: `serve_content_type`; more asserts; the status check splits into positive arms (`404` is a refusal only for `NotFound`); a test for every type in the table and for an unreadable file (`500`); blank lines around each allocation; the test helpers pass their options and take the web directory itself. `STYLE.md` 2.2/2.3: the test helpers create and destroy themselves as methods (`Build`, and `Board` in `routes.zig`, whose ticket helper is now `add_ticket`). Deferred, from `mr-review`: a FIFO put in the build would block a thread in `open`; only the operator can put one there.
- 23/11/2026, item 19 built test first: the queue tests failed against stubs (red), then passed. `api.Connections` is a thin type over `std.Io.Queue(Stream)` (reused, not written anew): `offer` never waits and gives false when full or closed (the caller then answers `503` and closes the stream), `take` waits and gives null once closed and empty, `close` wakes every waiting thread. It is set up in place, as the queue points into its own room. Reviews: `STYLE.md` no findings (the import order and one `catch` form fixed). `TIGER_STYLE.md`: paired asserts on the stream in and out, and `assert_in_place` (the queue still points at its own room, so a moved `Connections` is caught; also `mr-review`); the test thread's options are explicit; the waiter's loop is bounded; each test says what it does. `mr-review` and `TIGER_STYLE.md`: the close test now proves the wake: it waits until all three threads are in the queue's own list of waiting threads before it offers one connection and again before it closes (it read the list with std's `type_erased` fields, as no public call gives it); a close that woke only some threads now hangs the test instead of passing it. `mr-review`: `offer`'s doc says the caller keeps the stream on false.
- 23/11/2026, item 20 built test first: a TCP test (start on a free port, `GET /api/board`, stop) failed against a stub `start` (red), then passed. `api.Server` listens on `127.0.0.1`; one accept thread fills the `Connections` queue or answers `503` when it is full; one request thread for each reader serves each connection with its own reader and worker, through `api.Client`. `api.Client` reads and writes the socket directly with `SO_RCVTIMEO`/`SO_SNDTIMEO` (10 s), as `std.Io`'s net stream panics in Debug on a timed-out read (`errnoBug` on `EAGAIN`); writes ask for no `SIGPIPE` (`SO_NOSIGPIPE` on macOS, `MSG_NOSIGNAL` on Linux). `stop` wakes the accept thread by connecting to itself (closing the listener does not wake `accept` on macOS), then closes the queue, joins every thread, and closes the listener last; the plan's "closes the listener and the queue" is done in that order. Reviews: `mr-review` and `TIGER_STYLE.md`: the `503` path never waits on the client (`finish_refused`: send, shut down, drop only what has arrived), as it runs on the one accept thread; a failed write marks the client, and `finish` then tries nothing more, so a stuck client holds its thread one timeout, not three (this settles item 17's question: an answer cut by a store fault is still flushed, one cut by a failed write is not); `finish`'s drain is bounded (16 reads of 100 ms); a failing `accept` pauses 100 ms and logs, and a client that left first is not logged; `stop` asserts it runs once and wakes with a bounded retry; the test client has a read timeout. `TIGER_STYLE.md`: a zero-limit read returns 0, not the end; repeated bytes (a splat) are batched through the buffer; asserts paired on reads and writes; the ignored `shutdown` and `flush` say why; types before `@This()`, `port` after `stop`, `Options.web`'s null explained, `drain_send`, no aliases, braces on the multi-line `if`. `STYLE.md`: `Client.init` sets the socket's options, so a client cannot be half set up; `Server` keeps the store only in `Changes`; the refused path logs a failed setup. `mr-review`: the module doc names design section 5, not a milestone. Known limit, recorded: a client that sends its head one byte at a time, each within the timeout, holds its thread for that long; the server is local only, and the queue's `503` still answers others.
