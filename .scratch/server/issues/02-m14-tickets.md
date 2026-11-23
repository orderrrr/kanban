# M14: Tickets in the store

Type: task
Labels: wayfinder:task
Mode: HITL
Status: in progress
Assignee: nmcintosh
Parent: [server design](../design.md)
Blocked by: 01 (M13, resolved)

## Goal

The store keeps the board's tickets. A new `board` module holds the rules and the position keys. The store runs every ticket change in one transaction, with the rules and the error order of `web/src/lib/api.ts`. It keeps the counts beside the tickets, and it answers the level reads: `get_level`, `list_column` and `get_ticket`. There is no HTTP yet (M16), and comments come in M15.

Done when (design section 10):
- Zig tests pass. They cover:
  - every ticket case in `web/src/lib/fake-api.test.ts`;
  - each limit at its edge and one past it;
  - the order after moves, re-keying included;
  - paging through a column while tickets move;
  - the counts after each change.
- The query-plan test finds no full scan.
- The gate is passed (`mr-review`, `STYLE.md`, `TIGER_STYLE.md`, each in a separate subagent).

The rules, from `api.ts` and `types.ts`, as they change for the server (design section 4):
- **IDs:** `TL-` and a number from 1 to 99,999,999, never reused. A malformed ID is `invalid_id`, and one not on the board is `not_found`.
- **Names:** trimmed of ASCII space, tab, carriage return and line feed only. Blank gives `blank`, and over 32 characters (Unicode code points) gives `too_long`.
- **Descriptions:** trimmed the same way. They may be empty, and over 4,000 characters gives `too_long`.
- **Schedules:** both dates or neither, as real `YYYY-MM-DD` dates (2026-02-30 is refused), with start ≤ due. Anything else gives `bad_schedule`.
- **Moves:** take a stage and an index among the other tickets with the same parent in that stage. An index outside 0 to that count gives `bad_position`. A ticket with sub-tickets cannot be removed: `has_sub_tickets`.
- **Limits:** 1,000,000 tickets on the board and number 99,999,999 at most (`ticket_limit`), and nesting 32 deep (`depth_limit`). There is no limit per level any more, so `sub_ticket_limit` goes.
- **Error order:** when a request breaks several rules, the first in this order wins: `invalid_id`, `not_found`, `blank`, `too_long`, `bad_schedule`, `bad_position`, `has_sub_tickets`, `ticket_limit`, `depth_limit`.

Malformed requests (a wrong type, an unknown stage name, an index that is not a safe whole number) are the HTTP layer's job in M16. The store's functions take typed values. IDs come in already parsed: `invalid_id` is first in the order, so parsing an ID before anything else keeps the order.

## Test seams (approved by the operator on 23/11/2026)

- **`board`**, pure functions with no SQLite:
  - `ticket_id.parse` and `ticket_id.format`;
  - `text.clean_name` and `text.clean_description`;
  - `Schedule.parse`;
  - `rank.key_between` and `rank.keys_even`.
- **`store.tickets`**, the ticket changes on a `Store` opened on a temporary file: `create`, `rename`, `set_schedule`, `set_description`, `move` and `remove`. Tests see their results only through the reads below, not through SQL of their own.
- **`store.levels`**, the reads on the same store: `get_ticket`, `get_level` and `list_column`.
- **`store.statements`**, the list of every SQL statement the store prepares. The query-plan test runs `EXPLAIN QUERY PLAN` on each one.

## Plan

`board` module (rules, no SQLite):
- [x] 1. **`board` module.** Add it to `build.zig` with its own test step (`test-board`), make `store` import it, and add its `root.zig` with one empty test.
- [x] 2. **`board.limits`.** The constants: `ticket_count_max` (1,000,000), `depth_max` (32), `name_chars_max` (32), `description_chars_max` (4,000), `generated_number_max` (99,999,999), `rank_bytes_max` (64), and the page sizes (`level_page_count` 50, `column_page_count` 100). A comptime test checks them against migration 1's `CHECK`s (depth 1 to 32, stage 0 to 3).
- [x] 3. **`board.Refusal`.** The error set (`InvalidId`, `NotFound`, `Blank`, `TooLong`, `BadSchedule`, `BadPosition`, `HasSubTickets`, `TicketLimit`, `DepthLimit`), with the order above written down once, and each error's API code (`invalid_id` and so on). Test: each code matches `web/src/lib/types.ts`'s `ApiErrorCode`, minus `sub_ticket_limit` and the comment errors.
- [x] 4. **`board.Stage`.** An enum (`backlog`, `todo`, `in_progress`, `done`) with its number in the schema (0 to 3) and its API name. Test: both directions for every stage.
- [x] 5. **`board.ticket_id`.** `parse("TL-120")` gives 120, and `format(120, buffer)` gives "TL-120". A malformed ID gives `InvalidId`: no prefix, a leading zero, 0, over 99,999,999, extra text. Tests: the cases in `types.test.ts`.
- [x] 6. **`board.text.clean_name`.** Trims ASCII space, tab, CR and LF (never other Unicode spaces), then gives `Blank` or `TooLong` past 32 code points. Tests: exactly 32 two-byte characters pass and 33 fail; a no-break space is kept.
- [x] 7. **`board.text.clean_description`.** The same trim; it may be empty; `TooLong` past 4,000 code points. Tests: line breaks are kept, only spaces gives empty, 4,000 passes and 4,001 fails.
- [x] 8. **`board.Schedule`.** A tagged union, `none` or `dates` (start and due as `YYYY-MM-DD`). `parse(start, due)` checks both are real dates and start ≤ due, else `BadSchedule`. Tests: 2026-02-30 and month 13 fail, a one-day schedule passes, start after due fails.
- [x] 9. **`board.rank.key_between`.** Gives the shortest key strictly between `before` and `after` (each optional, meaning the start or the end), over `0-9A-Za-z` in byte order, written into a caller's buffer of `rank_bytes_max`. It returns `null` when the key would be longer than that, which is the signal to re-key. Tests: both ends open; next to the first and the last; adjacent characters; a long run of inserts at one spot until it gives `null`.
- [x] 10. **`board.rank` order test.** A bounded random test, seeded for repeatability: 10,000 inserts at random places in a list. Every key stays strictly between its neighbours, and the list stays in byte order.
- [x] 11. **`board.rank.keys_even`** (now `key_even`). The key for item `i` of `n`, spaced evenly and short, used by re-keying. Tests: strictly increasing for n = 1, 2 and 1,000,000 (sampled), and every key within `rank_bytes_max`.

`store` module (SQL, one transaction per change):
- [ ] 12. **`store.Ticket` and `store.TicketCard`.**
  - `Ticket` is what a change returns and `get_ticket` reads: number, parent, stage, name, schedule, description.
  - `TicketCard` is a ticket on a page: no description, but its `rank`, `comment_count` and its sub-tickets' counts by stage.
  - Both hold their text in fixed buffers sized from the limits (a name is at most 128 bytes, a description 16,000), so nothing is allocated.
  - Test: a row read back into each type.
- [ ] 13. **`store.statements`.** Every SQL statement the store uses, as named constants in one list, prepared once when the store opens (`SQLITE_PREPARE_PERSISTENT`) and finalized when it closes. Test: each one prepares on migration 1's schema.
- [ ] 14. **`store.tickets.create`.** Checks, in order: the parent exists (`NotFound`), the name, the schedule, the limits (`TicketLimit` from `totals` and from the next number, `DepthLimit` from the parent's depth). Then it inserts at the end of Backlog under the parent (`key_between(last, null)`), adds 1 to `stage_count` and `totals`, and returns the `Ticket`. The time comes from the caller (`now`), so tests can fix it. Tests: top level and sub-ticket; the next number after a removal is not reused; each refusal; the error order.
- [ ] 15. **`store.tickets.create` limit tests.** The 1,000,000th ticket passes and the next gives `TicketLimit`, with `totals` set directly by SQL for speed. Number 99,999,999 passes and the next gives `TicketLimit`. Depth 32 passes and 33 gives `DepthLimit`.
- [ ] 16. **`store.tickets.rename`.** `NotFound`, then the name rules. Sets `updated_at`. Tests: any level; 32 and 33 characters; the error order.
- [ ] 17. **`store.tickets.set_schedule`.** `NotFound`, then `BadSchedule`; `none` clears both dates. Tests: set, change, clear; the error order.
- [ ] 18. **`store.tickets.set_description`.** `NotFound`, then the description rules; empty clears it. Tests: line breaks kept, 4,000 and 4,001 characters, clearing.
- [ ] 19. **`store.tickets.move`: index to key.** Reads the keys at `index - 1` and `index` in the target (parent, stage) without the moved ticket (index 0 and the end through the index, others with `LIMIT 2 OFFSET`). Checks the index against `stage_count`, else `BadPosition`. Calls `key_between`, and moves the stage counts when the stage changes. Tests: to the top, to the bottom, within a column, a sub-ticket among its siblings only, a repeated move changes nothing, a bad index; the error order.
- [ ] 20. **`store.tickets.move`: re-keying.** When `key_between` gives `null`, the server re-keys that (parent, stage) with `keys_even`, in the same transaction, then places the ticket. The unique index means the new keys are written in two passes. Test: 500 moves into one spot force at least one re-key, and the order still matches a plain list that made the same moves.
- [ ] 21. **`store.tickets.remove`.** `NotFound`, then `HasSubTickets`. It deletes the ticket, takes 1 from `stage_count` and `totals`, and never frees its number. Tests: a leaf goes; a parent stays until its sub-tickets go; the number is not reused.
- [ ] 22. **`store.levels.get_ticket`.** The ticket with its description and its trail (at most 32 lookups by primary key). `NotFound` for a missing ticket. Test: a ticket at depth 3 gives a trail of 2.
- [ ] 23. **`store.levels.get_level`.** For a parent (or the top), gives:
  - the trail and the parent ticket;
  - for each stage: its count from `stage_count`, its first 50 cards in rank order, and a cursor (the last card's `rank`, or none).
  Each card's progress comes from `stage_count`. Test: a level with 120 tickets over the 4 stages gives the right counts, first pages and cursors.
- [ ] 24. **`store.levels.list_column`.** The next 100 cards after a cursor in one (parent, stage), and the next cursor. Tests: paging to the end gives every ticket once, in order; paging while other tickets move skips or repeats none of the tickets that did not move.
- [ ] 25. **Counts check.** A test helper that compares `stage_count` and `totals` with the real counts. Every change test above ends with it.
- [ ] 26. **Query-plan test.** Runs `EXPLAIN QUERY PLAN` on every statement in `store.statements` and fails if any plan has `SCAN ticket` or `SCAN comment` (a full table scan). Indexes added for it go in migration 2, if needed.
- [ ] 27. **Docs.** `server/BRIEF.md` (the `board` module, the ticket operations), `server/MILESTONES.md` if anything changed, and the design if the plan differed from it.

Each item gets the three reviews, its findings applied, and its own commit (`M14.1: board module`, and so on). Then the milestone gate. Nothing is pushed.

## Comments

- 23/11/2026: plan written from [the design](../design.md), sections 3 and 4. Decided without asking (from the design and `api.ts`):
  - the store's functions take typed values, and malformed requests are the HTTP layer's job (M16);
  - the time comes from the caller;
  - `sub_ticket_limit` goes (the operator's scale answer);
  - text lives in fixed buffers, so the store needs no allocator.
- 23/11/2026: the operator approved the plan and its test seams.
- 23/11/2026, item 1: the `board` module in `server/build.zig`, imported by `store`, with a `test-board` step that `zig build test` also runs. It imports nothing but std. Reviews: `mr-review` pass (its note on `BRIEF.md` goes to item 27); `STYLE.md` and `TIGER_STYLE.md` no findings.
- 23/11/2026, item 2 built test first: a store test that migration 1's depth CHECK is built from `board.limits.depth_max` failed to compile (red), then passed. Decided without asking: the check is a test in `store` (which sees both), not a comptime block in `board` (which must not import `store`); the stage range check comes with `board.Stage` in item 4. Item 2 also adds `name_bytes_max` and `description_bytes_max`, which item 12's buffers use.
- 23/11/2026, item 2 reviews. `mr-review`: the comment on the key-length check was wrong (a full-length key is the case that re-keys); applied: a named `rank_even_bytes` (4 digits of 62 cover 1,000,000 tickets), a comptime check of that, and `rank_bytes_max >= 2 * rank_even_bytes` with the true reason; the page-size comment gives the design's reason. `TIGER_STYLE.md`: every limit has an explicit type (`u32`, `u8`); the page sizes are `level_page_card_count` and `column_page_card_count` (renamed from the plan's `level_page_count` and `column_page_count`, which hid what they count); the test says how it works; the refusal test in migration 1 builds its depth rows from `depth_max` and now also accepts depth 32. `STYLE.md`: no findings.
- 23/11/2026, item 3 built test first: a test that each refusal has the page's code, in `api.ts`'s order, failed to compile (red), then passed. `code` is an exhaustive switch, so a new refusal without a code does not compile, and a comptime block checks that `order` holds each refusal once.
- 23/11/2026, item 3 reviews. `mr-review`: a milestone ID in a comment, applied ("`comment_limit`, which comes with comments"); nits applied: the `order` comment names the sub-ticket check; the always-true assertion in `code` is gone. Its design note, decided without asking: `order` stays the one written record, and the store's error-order tests (items 14 to 21) take their cases from it, so it cannot drift silently. `TIGER_STYLE.md`: the type had two public paths; now only `board.refusal` is exported (`board.refusal.Refusal`, `.order`, `.code`), and the value names are `refused`, not `refusal`; a comptime check that every code is non-empty and unique. `STYLE.md`: no findings; its tidy-up note is covered by the single export.
- 23/11/2026, item 4 built test first: tests that each stage reads back from its number and name, and that other names read as null, failed to compile (red), then passed. The store test for migration 1's stage CHECK (moved here from item 2) builds the CHECK from `Stage`'s numbers.
- 23/11/2026, item 4 reviews. `STYLE.md` 4.5: a stage number read from the file is environment input, so `from_number` gives null for anything but 0 to 3 instead of asserting; the store will report null as `Corrupt`. `mr-review` and `TIGER_STYLE.md`: the comment claimed a CHECK on `stage_count.stage`, which has none; it now says only `ticket.stage` has one and the store writes `stage_count` from a `Stage`; the pointless `@intCast` is gone; the null tests take names one change away from real ones, and the numbers 4 and 255. Decided without asking: migration 1 is not changed to add a CHECK on `stage_count.stage`, since migrations only go forward and the null from `from_number` already guards reads. Not applied, with reason: no assertions were added to `number`, `name` and `from_name`; the type makes them always true, and item 3's review removed exactly such assertions.
- 23/11/2026, item 5 built test first: tests for valid IDs, malformed ones and writing an ID failed to compile (red), then passed. `parse` checks the digits itself before `parseInt`, which would otherwise take "+" and "_".
- 23/11/2026, item 5 reviews. `TIGER_STYLE.md`: typed `digits_max` and `id_bytes_max`; a comptime check that any 8 digits fit a `u32` (so `parse`'s `catch unreachable` holds); comments on each comptime check; `parse` asserts its result's range and `format` its text; `parse` returns `error{InvalidId}`, not all of `Refusal` (also `mr-review`); a round-trip test. `mr-review`: the test comment says the cases are `types.test.ts`'s plus more, and `TL-109` and `TL-1234` are added. `STYLE.md` 4.3: the `catch unreachable` comment names both reasons it holds. All applied.
- 23/11/2026, item 6 built test first: tests for the trim, blank names and the 32/33 limit failed to compile (red), then passed. Zig 0.17 has no `**` operator, so tests build long text with a comptime helper, `repeated`.
- 23/11/2026, item 6 reviews. `mr-review`: no test showed the count comes after the trim; applied (32 characters inside white space pass); nits applied: the comment says the result is a slice of `text`; 32 four-byte characters (128 bytes, the most a name can have) pass and 33 fail. `TIGER_STYLE.md`: a byte check before the count bounds the work (more than 128 bytes is always more than 32 code points), and the count is a `u32`; the result is asserted non-empty and trimmed at both ends; the test comment names the three things it checks; the `repeated` helper fills a fixed array with a raised branch quota, so item 7's 4,001 characters build quickly. `STYLE.md` 4.3: the `catch unreachable` comment names both reasons. All applied.
- 23/11/2026, item 7 built test first: tests for kept line breaks, white space only and the 4,000/4,001 limit failed to compile (red), then passed. Decided without asking: `clean_name` and `clean_description` share one private `trim_within`, so the trim and the limit check are written once.
- 23/11/2026, item 7 reviews. `TIGER_STYLE.md` and `STYLE.md`: `trim_within` took the byte limit as a second integer that only repeated `chars_max * 4`; it now works it out itself. `STYLE.md` 3.5: the comment no longer calls an empty description "no description" (empty text is a valid description, as on the page). `mr-review` (pass): the comment names the three terms it shares with `clean_name`. All applied.
- 23/11/2026, item 8 built test first: tests for real dates, dates that are not real or not `YYYY-MM-DD`, and a start after the due date failed to compile (red), then passed. Decided without asking: the plan's `Schedule.parse` is `Schedule.parse_dates`, which takes both dates; the caller chooses `none` itself, and one missing date is a malformed request for the HTTP layer (M16). Dates are kept as their 10 bytes of text (`Schedule.IsoDate`), which sort in date order, as on the page. Leap years follow the Gregorian rule, as JavaScript's `Date` does.
- 23/11/2026, item 8 reviews. `mr-review`: no test reached the check of the second dash; applied ("2026-01/01" and "2026-01-+1" added). `mr-review` and `STYLE.md` 1.3: `IsoDate` was public but not exported; it is now `Schedule.IsoDate`, one path. `TIGER_STYLE.md`: the two date arguments could be swapped, so `parse_dates` takes a struct with named `start` and `due`; postcondition assertions in `parse_dates`, `parse_date`, `parse_digits` and `is_leap_year`; a comptime check that the dash positions and the `u16` year match "YYYY-MM-DD"; the test of bad dates names its groups. All applied.
- 23/11/2026, item 9 built test first: tests for the first key, the ends, keys between two keys and repeated inserts at one spot failed to compile (red), then passed. Decided without asking (changes the plan and the design, both updated): at either end of a column the key counts up or down on 4 characters instead of taking the shortest key. Shortest keys at an end grow one character every five or so appends, so a column of a million tickets would be re-keyed every few hundred creates; counts stay at 4 characters for over 7 million tickets at each end (mr-review checked: 7,269,304 appends and 7,269,364 prepends). Keys never end in "0", so a key always fits between two keys.
- 23/11/2026, item 9 reviews. `mr-review`: found no wrong results (it checked every pair of keys up to 2 characters, 2,000,000 random pairs, and long runs at both ends in a separate harness); applied: tests for the fallbacks past the counts and the null at the full length; the design and `rank_even_bytes`'s comment describe the counts; the one-spot test asserts over 300 inserts (315), as its comment says. Its design note goes to item 11: re-keyed keys must leave room at the ends, or the counts run out at once. `STYLE.md`: the separate `middle` was a special case `midpoint` already covers, so it is gone; a dead branch in the count before is now an assertion; an empty string no longer stands for "no low key" (5.2, 3.5). `TIGER_STYLE.md`: `key_between` and `midpoint` take `Bounds` with named `low` and `high`, which cannot be swapped; the choice of path is a tree of `if`s with no unwraps; `midpoint` copies the shared prefix once, outside its loop, so two dead checks are gone; assertions on each helper's result; the helpers are named for their caller (`key_between_after`, `key_between_before`); lengths are `u8`; division states its intent (`@divFloor`, rounding up on purpose); the count check is positive; `count_bytes` is gone in favour of `limits.rank_even_bytes`, whose comment now covers both of its uses.
- 23/11/2026, item 10: a seeded test of 10,000 inserts at random places in one column. It passed at once, as it checks item 9's code; there was no red step. `mr-review` checked what it catches by mutating `key_between` in a copy: wrong midpoints and counts fail it.
- 23/11/2026, item 10 reviews. `mr-review`: one branch of `midpoint` (the first differing characters next to each other, with the high key going on) was reached by no test, and a wrong key there passed; applied: a case in item 9's test ("Uzzz" and "V001" give "V", the pair left when the key between a prepend and an append moves away). Nits applied: the seed is 1, so it cannot read as a milestone number. `STYLE.md` (no findings) and `TIGER_STYLE.md`: the comment claimed a check after each insert that only `key_between`'s assertions made; the test now checks each insert itself. `TIGER_STYLE.md`: the column is a list of slices into the pool, so the parallel array of lengths and its helper are gone; `insert_count` is a `u16`, so the positions are known to fit; blank lines after each `defer`.
- 23/11/2026, item 11 built test first: a test that evenly spaced keys increase and leave room at both ends failed to compile (red), then passed. Decided without asking: the keys are 4-character counts over the middle half of the counts, a quarter free at each end, which answers item 9's design note (a re-keyed column must go on counting at its ends). The design says so.
- 23/11/2026, item 11 reviews. All three: renamed to `key_even` (it gives one key; the plan's `keys_even` read as all of them); items 11 and 20 mean this function. `STYLE.md` and `mr-review`: the `@max(2, ...)` clamp could never fire; it is now an assertion backed by the comptime check. `STYLE.md` 3.5 and `TIGER_STYLE.md`: the test keeps the previous key as an optional, not a length of 0. `mr-review` (pass; it checked every count from 1 to 1,000,000 in a harness): the test also shows a prepend and an append after a re-key are 4-character keys; the design records the free quarter at each end. `TIGER_STYLE.md`: the field is `ticket_count`, so `count` keeps its one meaning (a key's value); the middle half is one constant, `count_middle`; the result is asserted; the test helper takes `EvenKey`; `room_count_min` is a typed `u32`; `ticket_counts`, not `sizes`. All applied.
