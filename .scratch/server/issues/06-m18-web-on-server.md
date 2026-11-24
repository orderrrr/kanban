# M18: the web page on the server

Type: task
Labels: wayfinder:task
Mode: HITL
Status: resolved
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: 05 (M17)

## Goal

The page reads and changes the board through the kanban server, not through `localStorage`. A new `web/src/lib/http-api.ts` implements `Api` over the HTTP API in design section 6, with the same error codes as the fake `Api`. `+layout.svelte` uses it. The fake `Api` stays for the component tests. One contract suite runs against both `Api`s, so a difference between them fails a test. The page keeps its whole-board reads (`GET /api/board`, `GET /api/comments`); level reads are M19.

Also in M18, a server fix: the route bodies take a JSON array of numbers as a string, so `{"name":[65]}` renames a ticket to "A". The server refuses it with `400`, as the MCP tools already do.

Done when (design section 10):
- `npm run check` and `npm test` pass in `web/`, with the contract suite green against both `Api`s.
- `zig build test` passes in `server/`.
- The built server with `--web web/build` serves a page that works in Chromium and in Zen, from an empty board: create, edit, move, comment, remove. The changes stay after a page reload and after a server restart. The run is recorded on this ticket.
- The gate is passed: `mr-review` and `WEB_STYLE.md` for the web code; `mr-review`, `STYLE.md` and `TIGER_STYLE.md` for the server fix; each in a separate subagent. M18 is resolved only after the operator signs it off.

## Test seams (to approve)

- **`http-api.ts` with a stub `fetch`** (Node, no server). The stub records each request and gives a set answer. It covers each method's verb, path, headers and body, and how each answer is read: `2xx`, `204`, an error code with `404`, `409` or `422`, an unknown code, other statuses, a bad body, a rejected `fetch`. It is cheap and exact. It cannot catch a path or body the server reads differently.
- **The contract suite** (`api-contract.test.ts`): one set of test bodies, run with `describe.each` against two targets.
  - The fake target: `createFakeApi` on an empty saved board in memory, with the real clock.
  - The server target: the built server binary on a new temporary file and a free port, one process per test, reached through `createHttpApi` with a `fetch` that adds the base URL. A "reload" restarts the process on the same file.
  - Each test builds its board through `Api` calls, so both targets start from the same empty board and give the same IDs.
  - It catches every difference in behaviour, codes and error order between the fake and the server. It cannot catch a bug that both share.
- **Fake-only tests** stay in `fake-api.test.ts`: loading and saving, saved-board shapes, the seed, copies and proxies, and the limits (decision 1).
- **Component tests** keep the fake `Api` through `PageWithApi`. The layout test stubs the global `fetch`.
- **Server fix:** `api.body` unit tests and route tests through `api.request.handle`, the M16 seam.
- **Vite proxy and browsers:** checked by hand in the last item (a `curl` through the proxy, and both browsers). Not in `npm test`.

## Plan

Server fix (server gate reviews: `mr-review`, `STYLE.md`, `TIGER_STYLE.md`):
- [x] 1. **`api.body.Text`.** Move `Text` (a string argument only as a JSON string) from `mcp.arguments` to `api.body`; `mcp.arguments` uses `api.body.Text`. Tests in `api.body`: a string, an escaped string, and an array of numbers refused.
- [x] 2. **Route bodies take `Text`.** `Create.name`, `Create.parent`, `Name.name`, `Description.description`, `Comment.text`, and the schedule's `start` and `due` (an `api.body.Dates` of `Text`, given to the store as `board.Schedule.DateTexts`). Tests through `api.request.handle`: `[65]` in each of these fields gets `400` and changes nothing.

`http-api.ts`:
- [x] 3a. **One check for tickets and comments.** (Added 24/11/2026: `http-api.ts` must check the server's JSON answers without `any` or `as`, Web 2.3, with the same checks as the fake, Web 2.1.) Move `isTicket` and `isComment`, with `trimText` and their helpers, from `fake-api.ts` to `types.ts`. No change in behaviour; the fake's tests cover them.
- [x] 3. **`createHttpApi` and its answer reader.** `createHttpApi(fetch): Api`, with one private `send` that reads an answer: `2xx` gives the parsed body; `204` gives nothing; `404`, `409` or `422` with a known `ApiErrorCode` throws `ApiError(code)`; anything else throws a plain `Error` with the method, path and status. Tests with a stub `fetch`: each case above, an unknown code, a body that is not JSON, and a rejected `fetch`.
- [x] 4. **The ticket methods.** `listTickets` (`GET /api/board`), `createTicket`, `renameTicket`, `setSchedule`, `setDescription`, `moveTicket` and `removeTicket`, each one `fetch` with the route, `Content-Type: application/json` and the body in section 6. IDs go into the path through `encodeURIComponent`. A schedule is sent as only its two dates. Tests: each method's request and its result.
- [x] 5. **The comment methods.** `listComments` (`GET /api/comments`), `addComment` and `removeComment`. Tests: each method's request and its result.

Contract suite:
- [x] 6. **The two targets.** A test helper with `start(): Promise<{ api, reload }>` for each target. The server target spawns `server/zig-out/bin/server --db <temp file> --port <free port>`, waits for its start-up line, and kills it after the test. A Vitest `globalSetup` runs `zig build` in `server/` once. Test: on each target, a new board lists no tickets and no comments.
- [x] 7. **Contract: `createTicket`.** The rules from `fake-api.test.ts` that are not limits: trimmed name, next ID, end of Backlog, sub-tickets, numbers never reused after removal and reload, ASCII-only trim, `textCharsMax` and one past it, blank, bad schedule, the error order.
- [x] 8. **Contract: `renameTicket` and `setSchedule`.** At any level, `textCharsMax` and one past it, the error order, and a schedule's extra fields dropped. (Changed 24/11/2026 at the M18.4 review: both `Api`s keep only the two dates, so extra fields are not malformed; item 13 no longer lists them.)
- [x] 9. **Contract: `moveTicket`.** Top of another column, the bottom, reorder within a column, among siblings only, a repeated move, `bad_position` (including below 0 and a very large safe index), the error order, the order after a reload.
- [x] 10. **Contract: `removeTicket`.** Removal kept after a reload, `has_sub_tickets` until the sub-tickets are gone, the error order.
- [x] 11. **Contract: `setDescription`.** Line breaks kept, ends trimmed, cleared when blank, `descriptionCharsMax` and one past it, not found.
- [x] 12. **Contract: comments.** Oldest first; next ID; trimmed; stamped with a time between the call's start and end; kept after a reload; `commentCharsMax` and one past it; blank, missing ticket and malformed ID in order; removal; numbers never reused; removed with their ticket.
- [x] 13. **Contract: malformed requests.** Each request no typed page could send (a wrong type, an unknown column, an index that is not a safe whole number) rejects before any rule, with an error that is not an `ApiError`. The fake's `MalformedRequest` and the HTTP `Error` both pass.
- [x] 14. **`fake-api.test.ts` keeps only the fake.** Remove the cases now in the contract suite. Keep loading, saving, saved-board shapes, the seed, copies and proxies, and the limits. The ticket records where each removed case went.

The page:
- [x] 15. **Component tests use the fake through `PageWithApi`.** (Done 24/11/2026: the two layout storage-alert tests stay until item 16, as the layout keeps that behaviour until then.) The tests that render `LayoutWithPage` for the board (in `page.svelte.test.ts`, `editing.svelte.test.ts` and `ticket-view.svelte.test.ts`) render `PageWithApi` with a fake `Api` on `localStorage`. The layout's storage tests (unreadable board, failing storage) are removed; the fake's own tests keep those cases. No test changes what it proves about the page.
- [x] 16. **The layout uses `createHttpApi`.** `+layout.svelte` calls `setApi(createHttpApi(fetch))`. The storage failure alerts go, as nothing in the layout can fail now; a failed first load shows the page's "Something went wrong loading the board." Test: the layout with the page and a stubbed global `fetch` asks `/api/board` and `/api/comments` and shows the tickets they return.
- [x] 17. **The Vite proxy.** (Changed 24/11/2026: the hook rewrites `Origin` only when it is the page's own; see the review below.) In `vite.config.ts`, `server.proxy` and `preview.proxy` send `/api` and `/mcp` to `http://127.0.0.1:4180`, with `changeOrigin: true`, and the `proxyReq` hook rewrites `Origin` to `http://127.0.0.1:4180`. Checked by hand: a `POST /api/tickets` through `vite preview` gets `201`.
- [x] 18. **Docs.** `docs/WEB_STYLE.md` 4.4 (added at M18.16: only the page logs now), `web/BRIEF.md` ("How it is built": `api.ts` over HTTP, `localStorage` only in tests), `web/MILESTONES.md`, `web/README.md` (how to start the server and the page), and design section 6 and the M18 row if the work changed them.

Live check and gate:
- [x] 19. **The board in two browsers.** Build `web/` and `server/`. Start `server --db <temp file> --web web/build` on port 4180. In Chromium (CDP on 9333) and in a separate headless Zen (its own profile, `-no-remote`, BiDi on 9334), from an empty board: create a ticket and a sub-ticket; rename it; set its dates and description; move it to another column and within a column; add and remove a comment; remove a ticket. Reload the page, restart the server, reload again: every change is still there. Also open the page through `vite preview` (4173) and make one change through the proxy. Record the steps and results on this ticket.
- [x] 20. **The gate.** As above, until a round finds nothing new. Stop at "gate passed" for the operator's sign-off.

## Out of M18

- Level reads, paging and the `types.ts` limits from design section 4: M19.
- Live updates: M21.
- A dev origin setting in the server: the proxy rewrites `Origin` instead (design section 6).

## Decisions for the operator

1. **The limits in M18.** Recommended: the limit tests stay fake-only in M18, and `types.ts` keeps its limits until M19, as the design's M19 row says.
   - The server's limits already follow section 4: 1,000,000 tickets, no sub-ticket limit, 10,000 comments on one ticket. The fake has 1,024 tickets, 64 sub-tickets under one ticket, and 10,000 comments on the board.
   - So the limit cases cannot pass on both targets, and the contract suite leaves them out. The server's own Zig tests cover its limits.
   - The cost: until M19, a limit message names the fake's number (for example "up to 1024 tickets"), while the server refuses at its own limit. A board in M18 does not come near any server limit.
   - The other choice: change `types.ts`, the fake, the seed and the messages to the server's limits now. That moves M19 work into M18, and a fake limit test at 1,000,000 tickets is too slow for `npm test`.
2. **How `npm test` gets the server.** Recommended: a Vitest `globalSetup` runs `zig build` in `server/` once, and the server target uses `server/zig-out/bin/server`.
   - The design's done-when puts the suite inside `npm test`, and a stale binary would test old code.
   - The cost: `npm test` needs Zig on the machine, and its first run builds the server.
   - The other choice: a separate `npm run test:contract`. Then `npm test` stays Node-only, but the server half of the suite runs only when someone remembers it.

Decided here (the operator can change them):
- One server process for each contract test, on its own temporary file, so tests do not share a board and IDs start at `TL-1` and `C-1` on both targets.
- The fake target in the contract suite starts from an empty board, not the seed, because the server starts empty (design decision 4).
- `http-api.ts` sends a schedule as only `{ start, due }`, because the server refuses an unknown field and the fake keeps only the two dates.
- The layout's "saved board can't be read" and "storage failed" alerts go with `localStorage`; the fake's tests keep those cases.

Risks:
- (Checked 24/11/2026: did not happen. The server answers `GET /api/tickets/TL-1%2Fx` and `x%20y` with `422` and `invalid_id`, as the fake does.) A malformed ID in a path (for example `TL-1/x`) is encoded with `%`. If the server answers it with `400` and not `invalid_id`, the contract suite fails on it. Item 9 or 10 then brings a fix to the operator.
- The free port is found by binding port 0 in Node and closing it before the server starts, so another program can take it first. (Decided at M18.6: no retry. The test then fails with the server's log, which says the port is taken; this is rare, and a retry is code nobody needs yet.)
- `npm test` builds `server/` first, so while `server/` does not compile (another agent mid-change), the web tests fail too.

## Item reviews

- **M18.1** (mr-review, STYLE.md, TIGER_STYLE.md):
  - mr-review: pass; nit applied (the test's field is `text`, so it reads `plain.text.value`).
  - STYLE.md: no findings.
  - TIGER_STYLE.md: two applied. `Text.jsonParse` asserts `max_value_len <= body_bytes_max` (the old `Envelope.assert_options` call could not move into `api`); the test also refuses `true` and `{}` and reads an empty string.
- **M18.2** (mr-review, STYLE.md, TIGER_STYLE.md):
  - All three found a test comment left above the new test; moved back to its own test.
  - TIGER_STYLE.md (and mr-review): the alias `dates_given` removed, the pointer passed inline as `mcp.calls` does; `Dates.store_dates` asserts both lengths, as `mcp`'s `DatesGiven.of` does.
  - STYLE.md: the new test uses the existing `expect_refusals` helper, which also checks `nosniff`.
  - mr-review: the test asserts `200` on both reads of TL-1 and that the copy fits its buffer; `Dates.texts` renamed `store_dates`, as it gives the store's dates.
  - Not applied: `ticket_number` taking `?body.Text` (STYLE.md pass and mr-review, as a judgement call). The path routes also call it with a path ID, which is not `Text`.
  - mr-review checked every other `std.json` string field in `api` and `mcp`: none is left as `[]const u8`; queries do not go through `std.json`.
- **M18.3a** (mr-review, WEB_STYLE.md):
  - WEB_STYLE.md: no findings.
  - mr-review: pass. Applied: the import list back in order; item 3a written on this ticket; `isCleanText` renamed `isCleanName` (it checks names only); a comment on `isWellFormedSchedule`; `isComment` checks `ticketId` with `isTicketId`, since `http-api.ts` has no `hasComments` to check it.
  - Deferred (there before): `seed.test.ts` has its own `isCleanText` with `String.trim()`, stricter than the API, so the worst case is a false failure.
- **M18.3** (mr-review, WEB_STYLE.md):
  - WEB_STYLE.md: `init` renamed `options` (Web 6.1); the new comments are full sentences (Web 6.2).
  - mr-review: a 2xx answer that is not JSON fails naming the request and status (a cut-short whole-board read, or `index.html` from a server with no proxy); the shape errors name the method too; the fault tests check the message through one `expectFault`; `tickets` renamed `ticketsFrom`; the `types.ts` comment names `http-api.ts`.
  - Decided: `ApiErrorCode` comes from a runtime list, `apiErrorCodes`, so an answer's code is checked without `as` (Web 2.1, 2.3).
  - `listTickets` is real in this item, since the tests reach `send` through it; the other methods are stubs until items 4 and 5.
  - Deferred (there before): `ApiErrorBody` in `types.ts` is declared but nothing reads a body through it.
- **M18.4** (mr-review, WEB_STYLE.md):
  - WEB_STYLE.md: three comments made full sentences (Web 6.2).
  - mr-review: the five change methods are `async`, so a bad argument rejects, as in the fake, and does not throw; an ID with a lone surrogate half goes as U+FFFD (`toWellFormed`), so `encodeURIComponent` cannot throw and the server answers `invalid_id`; a test for `setSchedule` with dates and an extra field.
  - mr-review: item 13 listed extra schedule fields as malformed, but both `Api`s keep only the two dates; item 13 changed, and item 8 checks that they are dropped.
- **M18.5** (mr-review, WEB_STYLE.md):
  - Both: the reason for the path encoding moved to `pathPart`, which holds the code (Web 6.2).
  - Decided: the ticket-only answer checks became `answerOf` and `listOf`, each taking the guard, so tickets and comments share them.
  - Not applied (nit): the fault text says "not the shape asked for" without naming the type; the request in the text names it.
- **M18.6** (mr-review, WEB_STYLE.md):
  - Needed a new dev package, `@types/node` 26.6.6 (exact pin, lockfile committed), for `node:child_process`, `node:net`, `node:fs/promises` and `node:os` in the test helper. Decided by the communication agent on 24/11/2026: types only, nothing reaches the page, past `min-release-age`, and it keeps the helper checked under Web 2.3.
  - mr-review: cleanup is registered before the server starts, and the child is kept as soon as it is spawned, so a server that never logs its ready line is still stopped and its folder removed (reproduced by the reviewer before the fix: the process outlived `vitest run`); the wait has a 3 s limit that fails with the server's log; paths use `fileURLToPath`.
  - WEB_STYLE.md: `init` renamed `options` (Web 6.1); `serverBinary` not exported (Web 1.4); `reload` was unused (Web 1.4), so a test now uses it: a created ticket is still there after a reload, on both targets.
  - Decided: `--readers 1`, as one test needs one reader, and each process stays small.
  - Checked by the reviewer: 15 reload cycles on one port passed (`SO_REUSEADDR`).
- **M18.15** (mr-review, WEB_STYLE.md):
  - WEB_STYLE.md: the first version gave `PageWithApi` a default fake `Api`, so a second component made the `Api` (Web 1.3). Now `PageWithApi` still takes it, and a test helper, `renderBoard()`, makes the fake on `localStorage`.
  - mr-review: pass. Applied: the helper's comment says the layout still makes this fake until item 16; one test date, `testToday`, for the page and the fake's seed, as the layout gave both one date; the `./` imports after the `../` ones; an unused import removed.
  - mr-review, for item 16: no fake test covers a save that fails while `createFakeApi` seeds the board (the layout test does). Item 16 adds one before it removes the layout test.
- **M18.7** (mr-review, WEB_STYLE.md):
  - No difference between the fake and the server: 13 cases pass on both.
  - `depth_limit` is in the contract (32 on both); `sub_ticket_limit`, `ticket_limit` and the last number stay fake-only (decision 1).
  - WEB_STYLE.md: a helper's comment is a full sentence (Web 6.2); the case "a typed parent ID" renamed "a parent ID with another prefix" (Web 7.1).
  - mr-review: pass; the U+00A0 spaces are written as escapes, so the test does not look like an ASCII case.
- **M18.8** (mr-review, WEB_STYLE.md):
  - No difference between the fake and the server. The fake's "schedules passed in" cases (a copy, a proxy, only the two dates) are in too.
  - WEB_STYLE.md: the proxy case went through `createTicket` under the `setSchedule` heading; it now calls `setSchedule` (Web 7.1).
  - mr-review: the order test also shows `not_found` before `too_long` (trimming makes `blank` and `too_long` exclusive, so `too_long` was the text rule left unordered against the IDs).
- **M18.9** (mr-review, WEB_STYLE.md):
  - No difference between the fake and the server, including `bad_position` at `±Number.MAX_SAFE_INTEGER`.
  - WEB_STYLE.md: the helper `tops` renamed `topLevelTickets` (Web 6.1).
  - mr-review: pass; applied the nit: the refused moves leave the board unchanged.
- **M18.10** (mr-review, WEB_STYLE.md):
  - No difference between the fake and the server.
  - WEB_STYLE.md: a test name says what its last steps prove (Web 7.1).
  - mr-review: `removeTicket('TL-01')` is refused while TL-1 is on the board, so a target that read it as TL-1 would fail before it lost data.
- **M18.11** (mr-review, WEB_STYLE.md):
  - No difference between the fake and the server. 4,000 × "𝄞" is also exactly the server's byte cap for a description.
  - WEB_STYLE.md: a comment made a full sentence (Web 6.2); "clears it when only spaces are left" renamed "clears the description when only whitespace is left" (Web 7.1).
  - mr-review: pass; `TL-01` added to the order test, as in the other sections.
- **M18.12** (mr-review, WEB_STYLE.md):
  - No difference between the fake and the server. The time is checked to fall within the call, as UTC in `toISOString` form; `commentsMax` stays fake-only (decision 1).
  - WEB_STYLE.md: no findings.
  - mr-review: the lower time bound is the call's start, not rounded down to its second (the server keeps milliseconds); a case shows the limit counts the trimmed text. Three runs in a row passed.
- **M18.13** (mr-review, WEB_STYLE.md):
  - No difference between the fake and the server. The reviewer also sent each malformed body to a running server with curl: all 15 got `400`.
  - WEB_STYLE.md: no findings; one label reworded ("A comment text that is not a string").
  - mr-review: the ticket-calls test ends by reading the board, so it fails if a malformed request stops the server; a comment says why an ID that is not text never reaches the server (a path has no types, and the server would answer `invalid_id`), and the HTTP `Api` fails it first; a label says a non-object schedule goes with no dates.
  - Not applied: an explicit `typeof id` check in `http-api.ts`. The HTTP `Api` already fails such an ID before sending, and these tests catch a change to that.
- **M18.14** (mr-review, WEB_STYLE.md): 36 cases removed from `fake-api.test.ts`, with the helpers `expectMalformed` and `columnIds`. Where each went, in `api-contract.test.ts` (both targets):
  - `createTicket`: the trimmed top-level ticket, the sub-ticket, the ASCII-only trim, the name limit, the three bad parents, blank and bad schedule, depth, and the malformed cases: the cases of the same names, and "malformed requests".
  - "schedules passed in" (copy, proxy, two dates): the `renameTicket and setSchedule` section, through `setSchedule`.
  - `renameTicket and setSchedule`, `moveTicket`, `removeTicket`, `setDescription`: the sections of the same names (the move's malformed index and column are in "malformed requests").
  - "malformed requests": "malformed requests".
  - comments: the limit, the order of refusals, removal and numbers, removal with a ticket: the `comments` section.
  - Kept, fake-only: loading and saved-board shapes, failed saves, copies handed out, the seed count and the saved next number, the limits (tickets, sub-tickets, comments, the last number), the injected clock, the boards saved before descriptions and comments.
  - mr-review: two cases would have been lost. The seed's comments (oldest first) are checked again on the first visit; the contract's sibling case now shows that sub-tickets do not count toward a top-level move's index.
  - mr-review (nit): a comment says why the fake keeps its error-order case (the sub-ticket limit).
  - WEB_STYLE.md: no findings.
- **M18.16** (mr-review, WEB_STYLE.md):
  - The layout makes the `Api` with `(path, options) => fetch(path, options)`, not bare `fetch`, so `fetch` is never called apart from `window`; a comment says so.
  - The fake test for a save that fails while seeding (asked at M18.15) went in before the layout's storage tests went out.
  - WEB_STYLE.md: no findings.
  - mr-review: the layout test also keeps an old board in `localStorage` and checks it is not shown and not changed; the server-down test checks one log, as the others do; the helper comments no longer speak of the layout; two page tests named for the fake `Api`.
  - mr-review and WEB_STYLE.md: Web 4.4 says the layout logs because making the `Api` can fail; that is no longer true. Item 18 changes the wording to match (a wording fix, not a new rule).
  - Seen by the operator: the page now ignores a board kept in this browser's `localStorage`; it reads the server's board, which starts empty (design decision 4). Item 18 says so in the docs.
- **M18.17** (mr-review, WEB_STYLE.md):
  - Decided: the `proxyReq` hook rewrites `Origin` only when it equals the page's own (`http://` and the Host); any other Origin goes through, and the server refuses it. Rewriting every Origin would let any site open in the browser reach the server through the dev or preview server.
  - Checked by hand through `vite preview` (4173) with the server on 4180: `GET /` 200; `GET /api/board` 200; a `POST /api/tickets` with the page's Origin 201, with a foreign Origin 403, with `Origin: null` 403; `DELETE` 204; `GET /mcp` 405 from the server.
  - mr-review: the check is safe only because Vite refuses an unknown Host before the proxy runs (the reviewer saw Vite's own 403 for a rebinding Host); the comment says so and that `allowedHosts` must never be set. Design section 6 now says the same; it described a rewrite of every Origin.
  - mr-review checked: a page at `[::1]:4173` works (201); edge cases fail closed (no Host, or `https`).
  - WEB_STYLE.md: a comment made a full sentence (Web 6.2).
  - mr-review (deferred to item 18): `web/CHANGELOG.md` has no entry for the HTTP `Api` or the proxy.
- **M18.18** (mr-review, WEB_STYLE.md):
  - Changed: `web/README.md` (how to run the page against a server; `npm test` needs Zig), `web/BRIEF.md` (the page over HTTP; `localStorage` only for the fake in tests), `web/MILESTONES.md` (an M18 row; the old data note marked), `web/CHANGELOG.md`, `docs/WEB_STYLE.md` 4.4 ("Only the page logs"), design section 6 (the `400` list, the layout's `fetch` function, the proxy for dev and preview), `server/MILESTONES.md` (the M18 "done when", as in the design).
  - WEB_STYLE.md: no findings; the 4.4 wording keeps the rule and matches the code.
  - mr-review: the README steps build the page first (`web/build` is not in Git, and the server will not start without it) and say where to run `npm run dev`; the design shows the layout's `fetch` function and the proxy for preview too; the old data note in `MILESTONES.md` is marked; history notes taken out of the 4.4 rule and the `400` list; one name for the preview command; the server's M18 row matches the design's.
- **M18.19** (live check, 24/11/2026): the built server (`server --db <new file> --web web/build`, port 4180) and the web build of `54f1f12`, driven by a Node script in the agent's scratchpad (not in the repo) through each browser's own protocol. The script uses the page as a user does: the "+ New ticket" line, the pencil's form, Alt and the arrow keys, the name to open a ticket, the description box with Cmd and Enter, the comments sidebar, the trash buttons.
  - Steps, from an empty board: create TL-1, TL-2 and TL-3; rename TL-1; move TL-1 to To do (Alt+Right) and TL-3 above TL-2 (Alt+Up); open TL-1; create the sub-ticket TL-4; set TL-1's dates (24/11/2026 to 30/11/2026) and a two-line description; add two comments and remove one; remove TL-4.
  - After the steps, the server's `/api/board` and `/api/comments` held exactly that: TL-3 and TL-2 in Backlog, TL-1 in To do with its name, dates and description, and one comment, C-1. The page showed every change again after a reload. The server was stopped and started on the same file, and the page and the server's answers were the same again.
  - **Chromium** (headless shell 149, CDP on 9333, its own scratch profile): passed. A headless Chromium left on 9333 from the 20/11/2026 check (scratch profile, not the operator's) no longer answered on a new tab; the agent stopped it, and the script started its own.
  - **Zen** (headless, `-no-remote`, its own scratch profile, WebDriver BiDi on 9334; the operator's own Zen was not touched): passed. The headless Zen window has no focus, so `blur()` fires no event, and the description, which saves on blur, did not save. Only there, the script sent the `blur` event a focused window sends. Chromium had focus and needed none.
  - **Through `vite preview`** (4173, restarted on the new build): in Chromium, a ticket made on the page at `http://localhost:4173/` reached the server on 4180.

## M18 gate

**Round 1** (web: mr-review and WEB_STYLE.md of `998fddb..b3e87a3 -- web docs/WEB_STYLE.md`; server: mr-review, STYLE.md and TIGER_STYLE.md of `5ec4e45` and `fdecac8`; `npm run check`, `npm test` and `zig build test` pass):
- Server, STYLE.md 6.4: `Text.value` says it is borrowed (in the JSON or the parse buffer).
- Server, mr-review: an MCP test through `handle` for `[65]` in `rename_ticket` and `set_schedule`; one name for the type (`api.body.Text`; the alias in `mcp.arguments` is private); `DatesGiven.of` builds a `body.Dates` and uses `store_dates`, so the date check is in one place; `Envelope.assert_options` is private, as only `Envelope` uses it.
- Server, TIGER_STYLE.md: no findings; two comments on `Column` and `Index` now name both callers.
- Web, WEB_STYLE.md 1.4: the fake no longer upgrades boards saved by older pages (`withComments`, `withDescriptions`, the `ticket-board` note), as the page no longer reads a browser's save; their three tests go, and the test fixtures write whole boards. `ApiErrorBody` is now the shape the HTTP `Api` checks a refusal against.
- Web, mr-review: each contract target says how it fails a malformed request (the fake's `MalformedRequest`, the server's `400`), so a crash or a server fault no longer passes as "malformed" (checked: with the fake's type check made a `TypeError`, three cases fail). The HTTP `Api` refuses an ID that is not text by name, not by a side effect. The changelog's older lines speak of the fake, not the page, and the proxy and the contract suite are under Added.
- Decided (operator can change): Node's types reach the page's type check through the test helpers, so `process` or `Buffer` in a component would pass `npm run check`. Accepted as part of the `@types/node` approval; a separate test tsconfig is more setup than the risk needs now.
- Not applied (mr-review nit): the HTTP `Api` does not check that a refusal's status matches its code; design section 6 asks only for the code, and the page acts on the code.

**Round 2** (the same five reviews of the round 1 fixes, `ae75ece` and `5318688`):
- Server, STYLE.md and TIGER_STYLE.md: no findings. Server mr-review: pass (the reviewer checked both new MCP cases fail when `Text` takes any string); nits applied: the test comment covers `[50]` too, and the local value in `DatesGiven.of` is `dates`, not `both`.
- Web, WEB_STYLE.md 7.1 (and mr-review): with the upgrade gone, the table of refused saved boards was refused for missing comments, not for the rule each case names. The helper now writes whole boards, and a "no comments" case keeps that rule; checked by removing the duplicate-ID rule, whose case then fails. A test name lost its "still".
- Web, mr-review: the changelog line on the fake no longer says only the component tests use it (the contract suite does too); "refused" there is "rejected", as it is not an `ApiError`; the `pathPart` comment says it takes text; `isApiErrorBody` and the target's `isMalformed` comments say what they cover. The string for an ID that is not text is one constant, `idNotText`, used by the HTTP `Api` and the server target.

**Round 3** (the five reviews of `2be2ba1` and `70bb75f`):
- Server: mr-review, STYLE.md and TIGER_STYLE.md found nothing new. The server's part of the gate is done. (TIGER_STYLE.md noted that `DatesGiven.of` has no asserts of its own since round 1; round 2's Tiger pass judged it within the rule, as the checks are in `store_dates`, and Tiger counts an average.)
- Web, mr-review (each proved by removing one rule in a scratch copy): more saved-board cases were refused for a rule other than their own. "no comments" left out `commentNumberNext` too; "a generatedNumberNext that is not a whole number" used 1.5, which is also below the highest number; "a ticket with no parent field" had no description; two cases were not whole boards. Each case is now a whole board with one field changed (`changed`) or left out (`without`), and `902.5` replaces `1.5`. New cases: no `commentNumberNext`, and one that is a fraction or text (deferred by the reviewer as older; cheap, so done). Two HTTP `Api` cases: a server ticket with no `parent`, and one with `parent: "TL-0"`, as the HTTP `Api` checks answers with `isTicket`.
  - Checked by the agent: with each of these rules removed in turn, a case fails: comments, a whole `commentNumberNext`, a whole `generatedNumberNext`, a parent that is a ticket ID. (Round 4 found this list of survivors too short; see below.)
- Web, mr-review: the last changelog line also names the contract suite.
- Web, WEB_STYLE.md 6.2: three one-line comments made full sentences ("This is the fault…", "Tells whether…").

**Round 4** (web mr-review and WEB_STYLE.md of `c884813`; the server was done in round 3):
- Web, mr-review (56 single-rule removals across `isBoard`, `hasComments`, `isTicket` and `isComment`): some rules still had no failing case. An ID, a parent or a comment's ID or `ticketId` given as a list passes `RegExp.test` (the list turns into its text); a `null` ticket or comment crashed instead of being refused; a name or comment text that is a number crashed in `trimText`; a comment's `ticketId` was checked only by the fake's "on a ticket that is there" rule. New cases, on the saved board and in the HTTP `Api`'s answer checks: IDs, parents and `ticketId`s in lists, `null` tickets and comments, a name and a comment text that are numbers, a comment on `TL-0`.
- Web, mr-review: "a malformed parent ID" is also refused by the trail rule (no ticket is TL-0), which no single field can avoid; a comment says so and points to the HTTP `Api` cases, which prove the ID rule alone. The second half of an older test (a missing `commentNumberNext`) went, as the table has that case; both fractional cases use `changed`; a changelog line wrapped.
- Web, WEB_STYLE.md 6.2: the two new helper comments made sentences ("Gives a whole board…").
- Checked by the agent, rerunning the reviewer's 56 removals on a scratch copy: every rule has a failing case but these ten, which are expected. Each is a check that TypeScript needs to narrow the type, and the next check still refuses the value: `'generatedNumberNext' in value`, `typeof next !== 'number'` (both numbers; `Number.isSafeInteger` refuses what is not a number), `'commentNumberNext' in value`, and `'id'`, `'name'`, `'schedule'`, `'parent'` and `'description' in value` in `isTicket`, and `typeof value.at !== 'string'` in `isComment` (`new Date` of a non-text gives no matching `toISOString`).

**Round 5** (web mr-review and WEB_STYLE.md of `c324fb4`):
- WEB_STYLE.md: no findings. mr-review: pass. The reviewer reran the 56 removals on its own copy: the same ten expected survivors, and each new case fails only for its own rule.
- mr-review nit, applied: the case "with text that is not text" renamed "with text that is a number".

**Round 6** (web mr-review and WEB_STYLE.md of `ad0542f`): all reviews found nothing new. Gate passed (web in round 6, server in round 3). `npm run check`, `npm test` (392 tests) and `zig build test` pass. Waiting for the operator's sign-off before M18 is resolved.

## Comments

- 24/11/2026: M18 claimed. The plan is waiting for approval.
- 24/11/2026: the operator approved the plan and its test seams (through work-kanban). The communication agent took both decisions as recommended:
  1. The limit tests stay fake-only, and `types.ts` keeps its limits until M19.
  2. A Vitest `globalSetup` runs `zig build` in `server/` once, so `npm test` uses a fresh server.
  Run all 20 items, then the gate until a round finds nothing new; stop at "gate passed" for the sign-off.
- 24/11/2026: all 20 items done and the gate passed (6 rounds). Waiting for the operator's sign-off.
- 24/11/2026: the operator signed off M18 (through work-kanban) and kept the WEB_STYLE.md 4.4 wording. From now on, a change to any style guide goes to the operator first. M18 resolved.
