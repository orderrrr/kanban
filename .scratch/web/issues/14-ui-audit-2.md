# UI audit 2 fixes

Type: task
Labels: wayfinder:task
Mode: HITL
Status: resolved. Plan approved by the operator on 01/12/2026, with all eight recommended choices under "Real decisions for the operator". All items done and the closing check passed; the operator signed it off on 01/12/2026, keeping four full-width columns with a sideways scroll at 750 px.
Assignee: nmcintosh
Parent: [web](../map.md)
Board: TL-217 (under TL-2), with the findings V2 to V11 as TL-218 to TL-227 in To do. V1 (one-press remove) is TL-216 in Backlog, not in this plan.
Blocked by: none for items 1 to 6. Items 7 to 9 wait for M22a's web branch (`m22a-web`) on main. Item 10 waits for M22a on main and for M23.1. See "Clashes with M22a and M23".

## Goal

Fix the ten findings of UI audit 2 (TL-208) that the operator approved on 26/11/2026. The audit is `.scratch/web/ui-audit-2.md`, with its screenshots in `.scratch/web/ui-audit-2/`. Both are on branch `ui-audit-2` (commit 322b8d3), not on main.

Each finding keeps the owner its ticket names:

| Item | Finding | Ticket | Owner | Size |
|---|---|---|---|---|
| 1 | V3 One-line header trail | TL-219 | work-web | S |
| 2 | V5 Auto-scroll while dragging | TL-221 | work-fixes | M |
| 3 | V6 Say when a ticket is missing | TL-222 | work-fixes | S |
| 4 | V7 Editor hint while editing | TL-223 | work-fixes | S |
| 5 | V10 Phone: add a ticket on any tab | TL-226 | work-audit | S |
| 6 | V11 Wrap long lines in code blocks | TL-227 | work-audit | S |
| 7 | V4 Stack details below 1000 px | TL-220 | work-web | M |
| 8 | V8 Error banner: name, no shift | TL-224 | work-live | S |
| 9 | V9 Say what each count counts | TL-225 | work-audit | S |
| 10 | V2 Show when the board is not live | TL-218 | work-live | S |

The items are in the order they can start: items 1 to 6 can go now, the rest wait (see the clash table).

## Done when

- Each finding is fixed as its ticket says, with the operator's answers to the decisions below.
- Each item's tests were written first and seen to fail (the `tdd` skill). Where jsdom cannot see the fix (layout, CSS), the item's browser check is its test, and the item says so.
- `npm run check` and `npm test` pass on each commit.
- Each item is checked in Chromium and Zen at 1440, 750 and 390 px on a copy of the board (`guard.mjs`), never on the operator's board. The audit's screenshot for the finding is taken again and shows the fix.
- Each item got three reviews in separate subagents (`mr-review`, `code-style`, `docs/WEB_STYLE.md`) until a round finds nothing new, as TL-217 asks. Results go on the item's ticket.
- Each item is rebased on main and main is fast-forwarded to it. No deploy.
- TL-217 is resolved only after the operator signs it off.

## Clashes with M22a and M23

Measured on 01/12/2026 against `m22a-web` (675f207, not on main) and the M23 plan (`.scratch/server/issues/13-m23-live-updates.md`; M23.1 not built yet).

| Item | Files it touches | M22a web changes | M23 changes | Can go |
|---|---|---|---|---|
| 1 V3 | `PageHeader.svelte`, new `trail.ts` | none of them (M22a.21 adds Search to the `actions` slot, not the trail) | none | now; check again at 390 px once Search is on main |
| 2 V5 | `lift.ts`, `Board.svelte` | one line of `Board.svelte` (`clearOnEscape`), far from the drag code | none | now |
| 3 V6 | `+page.svelte` (`readLevel`, `readPage`) | `+page.svelte`, other hunks (search, comments) | M23.1 does not touch `readLevel` | now; rebase over M22a |
| 4 V7 | `Description.svelte` | none | none | now |
| 5 V10 | `Board.svelte` (stage tabs), `Column.svelte` | one line of `Board.svelte`, far away | none | now |
| 6 V11 | `Markdown.svelte` (styles) | none (M22a adds `MarkedText.svelte`) | none | now |
| 7 V4 | `layout.ts`, `TicketView.svelte` | `TicketView.svelte`: the colour row goes into the details panel, Search into the header | none | after M22a is on main |
| 8 V8 | `edits.ts` (`failureMessage`), `+page.svelte` (the banner) | `edits.ts`: `failureMessage(error, otherwise)` and `bad_colour`, the same lines | none | after M22a is on main |
| 9 V9 | `ProgressBar.svelte`, `TicketView.svelte` (header bar) | `TicketView.svelte`: `{@render search()}` goes in beside the header bar | none | after M22a is on main |
| 10 V2 | `api.ts`, `http-api.ts` (`watch`), `fake-api.ts`, `+page.svelte`, `PageHeader.svelte`, `TicketView.svelte` | `http-api.ts` (`setColour`), `fake-api.ts`, `+page.svelte`, `TicketView.svelte` | M23.1 changes `watch` itself | after M22a and M23.1 are on main, and after item 1 (same header) and item 8 (same banner) |

Between the items: items 3, 8 and 10 all use the page's message banner. Item 8 moves the banner, so item 10 starts after it. Items 1 and 10 both change `PageHeader.svelte`, so item 10 starts after item 1.

## Plan

Each item is one finding and one commit (`TL-219: one-line header trail`), as TL-217 asks. The steps inside an item are small and test first. Files are under `web/src/` unless named otherwise.

- [x] 1. **V3 One-line header trail (TL-219).** Files: `lib/board/trail.ts` (new), `lib/board/trail.test.ts` (new), `lib/board/PageHeader.svelte`, `lib/board/PageHeader.svelte.test.ts`.
  1. Test, then `trailParts(steps, phone)` in `trail.ts`: gives the steps hidden behind "…" and the steps shown. Desktop: "All tickets", then "…" for every step above the parent, then the parent. Phone: "…" for every step above the parent, "All" included, then the parent. A trail with no steps above the parent hides nothing and shows no "…".
  2. Test, then the "…" button in `PageHeader`: `aria-expanded`, and a list of the hidden steps as links under it. Escape, a press outside or a chosen link closes it; Escape puts focus back on "…". It reuses the sidebars' Escape and focus helpers (`escapeIsFree`, `closeKeepingFocus` in `sidebar-keys.ts`). If the outside-press rule in `Sidebar.svelte` fits, it moves to `sidebar-keys.ts` and both use it, not a copy.
  3. Styles: the trail does not wrap (`flex-wrap: nowrap`); a long name is cut with an ellipsis, the open ticket's last. Browser check: at depth 10 the header is one line at 1440, 750 and 390 px (the audit's `desktop-deep`, `mid-deep`, `phone-deep`).
- [ ] 2. **V5 Auto-scroll while dragging (TL-221).** Files: `lib/board/lift.ts`, `lib/board/lift.test.ts`, `lib/board/Board.svelte`, `lib/board/Board.svelte.test.ts`, a check in `.scratch/web/checks/` (`drag-clipping.mjs` extended, or `drag-scroll.mjs`).
  1. Test, then `edgeSpeed(pointer, start, end)` in `lift.ts`: 0 when the pointer is more than 40 px from both edges; it grows to its most (20 px a frame) at the edge; negative near the start, positive near the end.
  2. Test, then the scroll in `Board.svelte`: while a card is carried, each animation frame scrolls the column list under the pointer by `edgeSpeed` of its top and bottom, and the board by `edgeSpeed` of its left and right. After a scroll the landing place is found again, as after a move. The loop stops at drop, cancel and unmount. The test stubs the boxes and `requestAnimationFrame` and checks that `scrollTop` grows while the card is held at the bottom edge.
  3. Browser check: a card held at the To do column's bottom edge scrolls the column, and drops lower than the first screen (the audit's `desktop-drag-todo-edge`). Phone: the page scrolls, as the page is the scroller there.
- [x] 3. **V6 Say when a ticket is missing (TL-222).** Files: `routes/+page.svelte`, `routes/live-reload.svelte.test.ts` (or `routes/page.svelte.test.ts`).
  1. Test, then: an address that names no ticket on the board (`#TL-99999`), on the first read or after the address changes, shows "TL-99999 is not on the board." in the message banner and replaces the address with the top level (`location.replace('#')`, so the back button never returns to it). `readLevel` gives whether it fell back to the top level, so `readPage` knows; no second read.
  2. Test: an address that is not a ticket ID (`#foo`) says the same, in the words decided below.
  3. The second half of the finding (the open ticket removed by another client) already works: since M19 the page says "TL-17 was removed elsewhere." (`live-reload.svelte.test.ts`, "says so, and goes to all tickets, when the open ticket is removed elsewhere"). The item checks it again in the browser and changes nothing there.
- [x] 4. **V7 Editor hint while editing (TL-223).** Files: `lib/board/Description.svelte`, a new `lib/board/Description.svelte.test.ts`.
  1. Test, then: the hint shows under the open box and is gone while the text is only shown. The box points to it with `aria-describedby`.
  2. The words: "Cmd+Enter saves · Esc cancels" with a pointer that can hover, "Tap outside to save" on a touch screen (`@media (hover: none)`), as two spans that the styles show one at a time. The test checks the hint is there; the browser check (Chromium mobile mode at 390 px) checks which words show.
- [ ] 5. **V10 Phone: add a ticket on any tab (TL-226).** Files: `lib/board/Board.svelte`, `lib/board/Column.svelte`, `lib/board/Board.svelte.test.ts`; `NewTicketLine.svelte` reused as it is.
  1. Test, then, in the shape the operator chooses (decision 5). Recommended shape: on a phone, one `NewTicketLine` under the stage tabs on every tab, which adds to Backlog as today; the Backlog column's own line does not show on a phone, so the page never has two. Desktop is unchanged.
  2. Browser check at 390 px: on the In progress tab, the line shows without a scroll, and a ticket added there shows in Backlog (the audit's `phone-fixture`, `phone-top`).
- [x] 6. **V11 Wrap long lines in code blocks (TL-227).** Files: `lib/board/Markdown.svelte` (styles only).
  1. Recommended: `white-space: pre-wrap` and `overflow-wrap: anywhere` on `pre`, and no sideways scroll. This is a style change, so jsdom cannot test it: the browser check is the test. It fails first on main: the code block's `scrollWidth` is more than its `clientWidth` at 1440 px; then it passes (the audit's `desktop-focus-8`).
- [x] 7. **V4 Stack details below 1000 px (TL-220).** Waits for M22a on main. Files: `lib/board/layout.ts`, `lib/board/TicketView.svelte`, `routes/ticket-view.svelte.test.ts`; `Description.svelte` only if decision 3 folds it.
  1. Test, then `stackedQuery = '(max-width: 999px)'` in `layout.ts`, beside `phoneQuery`. Its comment says which rules follow which query.
  2. Test, then `TicketView`: under 1000 px the details sit above the board, with no resizer and no chosen width; from 1000 px nothing changes. The styles repeat the query, as they repeat `phoneQuery` today. The board keeps its four columns from 700 to 999 px; the stage tabs stay a phone's.
  3. What else follows the stacked layout (decision 3): the description's fold, the page scroll, and where the progress bar goes.
  4. Browser check at 750 px: the board shows all four columns at full width and the header is one line (the audit's `mid-fixture`, `mid-decisions`), with the M22a colour row in the details.
  5. The drag auto-scroll (V5): where the page scrolls as a whole from 700 to 999 px, the column lists no longer scroll, so `scrollUnder` in `Board.svelte` must treat that width as it treats a phone (scroll the page, not the list under the pointer). Today it picks the page by `phoneQuery` alone. `drag-scroll.mjs` at 750 px checks it.
- [x] 8. **V8 Error banner: name, no shift (TL-224).** Waits for M22a on main. Files: `lib/board/edits.ts`, `lib/board/edits.test.ts`, `routes/+page.svelte`, a check in `.scratch/web/checks/` (`card-controls.mjs` extended).
  1. Test, then `editFailureMessage(error, edit)` in `edits.ts`: a refused `removeTicket` with `has_sub_tickets` says "TL-209 still has sub-tickets: remove or move them first."; every other case gives `failureMessage` as today. `edit` in `+page.svelte` calls it.
  2. The banner (both the message and "A new version of the board is ready") lies over the top of the board in one fixed layer, so nothing under it moves. Dismiss stays. A style change: the browser check is the test. It measures a card's top before and after a refused remove, and fails first on main (84 px) (the audit's `desktop-remove-parent`).
- [x] 9. **V9 Say what each count counts (TL-225).** Waits for M22a on main. Files: `lib/board/ProgressBar.svelte`, `lib/board/TicketView.svelte`, `routes/ticket-view.svelte.test.ts`.
  1. Test, then a prop on `ProgressBar` that says its counts are of all levels. The ticket's own bars (in the header, and under the name on a phone) use it and read "10/48 done, all levels"; the cards' bars do not change. "40 sub-tickets" stays. Where the words go is decision 6.
  2. The operator reversed the words on 01/12/2026 (TL-269): the bar reads "10/48 done" again, and its name and title end at the last stage.
- [x] 10. **V2 Show when the board is not live (TL-218).** Waits for M22a and M23.1 on main, and for items 1 and 8. Files: `lib/api.ts`, `lib/http-api.ts`, `lib/http-api.test.ts`, `lib/fake-api.ts`, `routes/+page.svelte`, `lib/board/PageHeader.svelte`, `lib/board/TicketView.svelte`, the page tests (`routes/live-reload.svelte.test.ts`).
  1. Test, then `watch(onChange, onNewVersion, onLive)`: `onLive(false)` on a stream error, whether the browser reconnects or gives up; `onLive(true)` when a stream opens. M23.1's polling does not change it: a poll is not a stream. The fake never calls it, so a test page is always live.
  2. Test, then a quiet line in the header, "Not live: reconnecting…", while the page is not live (`role="status"`). The page passes `live` to `PageHeader`, through `TicketView` on a ticket's level.
  3. Test, then: an edit that fails with no refusal while the page is not live says "Can't reach the server, and the change was not saved." It is its own kind of message (`MessageSource`), and `onLive(true)` takes it away.
  4. Browser check: stop the copy's server; the line shows; an edit gives the new words; start the server; both go (the audit's `desktop-server-down`, `desktop-server-back`).

## Decided (the operator may change any of them)

- **One commit per finding, with small test-first steps inside it.** TL-217 asks for one commit per finding, so each finding is one plan item.
- **V2 comes straight after M23.1, not inside M23.** M23's lean scope was approved as it stands; V2 as its own item keeps that approval.
- **V2 uses a third callback on `watch`.** `watch` is the one place that follows the stream, so the page learns the state there, not from a second listener.
- **V2 passes `live` as a prop**, not through a context: the header is the only reader.
- **V3's rule is fixed, not measured.** The trail always shows the parent and the open ticket, and hides the rest behind "…". Measuring what fits needs a `ResizeObserver` and gives a header that changes as the window changes.
- **V5's numbers:** a 40 px edge zone (the ticket's), up to 20 px a frame (about 1,200 px a second at 60 Hz). Each is one constant in `lift.ts`.
- **V5 on a phone** scrolls the page, as the page is what scrolls there.
- **V6 reads the level once.** `readLevel` reports the fall-back to the top level; the page does not read the level a second time to find out.
- **V7 shows the hint by a style rule (`hover: none`)**, not by a `MediaQuery` in the script. That keeps `test-setup.ts` out of the item, which M22a changes too.
- **V8 names the ticket only for `has_sub_tickets` on a remove.** That is the one refusal whose words say "that ticket" while the operator may not know which.
- **V8's layer holds both banners.** A new-version banner that pushed the board down would have the same fault.
- **V11 is tested in the browser.** jsdom has no layout, so no unit test can see a wrapped line.
- **The audit stays on its branch.** The items point to it there; moving it to main is not part of this plan.

## Real decisions for the operator

1. **V3: the trail on a phone.** The ticket says "only '…' and the parent". Recommended: "…", the parent, and the open ticket's ID, as today's phone trail ends with the ID. The ID is short, and without it the header does not say which ticket is open until the name below. Other option: "…" and the parent only, as the ticket says.
2. **V2: when the "Not live" line shows.** Recommended: after the stream has been down for 2 s. A browser reconnect after a short drop, or a server restart for a deploy, then shows nothing. Other option: at once on the first error, which flashes the line on every short drop.
3. **V4: what else follows the stacked layout from 700 to 999 px.** Recommended: as on a phone, the description folds to three lines with "Show all", and the page scrolls as a whole; the progress bar stays in the header, as there is room; the board keeps four columns, not tabs. Other option: the details keep a height limit and scroll on their own, with the board below in a fixed height. That keeps the board on screen, but gives two scroll areas one above the other.
4. **V6: the words, and the link.** The ticket says: "TL-99999 is not on the board", with a link to all tickets. The page goes to all tickets at once, so the link would open the view already shown. Recommended: "TL-99999 is not on the board." with Dismiss, as other messages have, and no link. For an address that is not a ticket ID: "That address names no ticket." Other option: keep the link, as the ticket says.
5. **V10: one line under the tabs, or one line per stage.** Recommended: one "+ New ticket" line under the stage tabs, adding to Backlog: one request, as today. A line at the end of each stage that adds to that stage needs two requests (create, then move), which can leave the ticket in Backlog if the move fails; or a server change to create a ticket in a stage (API, contract, MCP), which is larger than this finding. Cost of the recommended option: a ticket added on the In progress tab goes to Backlog, out of sight; the Backlog tab's count rises.
6. **V9: words on the bar, or in its tip.** Recommended: the words on the ticket's own bars, "10/48 done, all levels", as the confusion is between two numbers both in sight. Other option: only the tip (`title`) says "all levels", which keeps the header short but hidden from a touch screen.
7. **V11: wrap, or a fade at the right edge.** Recommended: wrap. It is two style rules, and all of each line shows in the narrow panel. A fade needs a scroll listener on each code block, and the line is still hidden. Cost: a wrapped line can break a column layout typed with spaces (a table in a code block).
8. **V7: the words under the shown text.** Today the line under a shown description says "Click the text to edit · Cmd+Enter saves · Esc cancels". Recommended: no line under the shown text, as the Edit button is there; the key hint shows only under the open box. Other option: keep "Click the text to edit" under the shown text.

## Risks

- **M22a lands late.** Items 7 to 10 then wait. Items 1 to 6 do not depend on it.
- **Rebase over M22a.** Items 2, 3 and 5 change files that M22a changes in other places (`Board.svelte`, `+page.svelte`). The hunks are apart today, but whichever lands second rebases and runs the tests again.
- **Header room at 390 px.** Item 1 is checked before M22a's Search button is on main. Search adds a button to the same header row, so the one-line check runs again once it lands.
- **V5 in Zen.** The audit did not check dragging in Zen. The item checks it; if Zen scrolls a held list by itself, the two scrolls add up, and the speed is checked there.
- **V2 and M23.1 together.** Both change `watch`. If M23.1 changes the stream states it reports, item 10's tests change with it.

## Item reviews

### 1. V3 One-line header trail (TL-219)

Commit "UI2.V3: one-line header trail". Tests first: the seven `trailParts` tests in `trail.test.ts` failed (no module), then passed; the new `PageHeader.svelte.test.ts` tests failed on main (seven of them), then passed. The new test that the list takes the Escape before a sidebar hears it was seen to fail with the `preventDefault` taken out. `npm run check` (0 errors, 0 warnings) and `npm test` (1103 tests, after the rebase on V6) pass.

What changed beyond the plan's words: the "…" button and its list are their own component, `HiddenSteps.svelte` (Web 1.2), and `sidebar-keys.ts` is renamed `overlay-keys.ts`, as it now holds the rules for the list too (Web 1.2). Step 1.2's outside-press rule fitted: it moved there as `closeOnPressOutside`, and the sidebars and the list both use it. A press on a sidebar's opener while the list is open closes the list and does nothing else, as for any press outside it (the sidebars leave those presses to the opener, as they toggle their own sidebar).

Browser check, on a fresh server of its own (port 4191, its own board file) with a chain of ten tickets, and a private copy of `browser.mjs` on its own debugging ports (9371, 9372). Chromium and Zen at 1440, 750 and 390 px: the trail is one row with no sideways scroll; the header keeps its height (52 px, 67 px on a phone, as with a short trail); the list opens over the page with the expected steps ("All tickets" first on a phone); a press outside closes it and changes nothing else; Escape with focus in the list closes it and puts focus on "…"; a chosen step opens that ticket and closes the list. At 750 px the parent is cut first and the open ticket's ID last. All pass in Chromium (27 of 27). In Zen, one case fails only when the 750 px pass runs after the 1440 px pass in the same browser: Tab from "…" goes to "All tickets", not into the list. Run on its own in a fresh Zen, the 750 px pass passes, twice; the Zen harness's Tab is not reliable here (it also failed to follow a link on Enter). Not checked: Search in the same header row at 390 px, as M22a's Search is not on main yet (see Risks); Safari.

Reviews, in separate subagents:

- Round 1, `mr-review`: (1) Web 7.2: a test found links by structure (`closest('ul')`). Fixed: the helper takes the trail's links while the list is closed. (2) No `CHANGELOG.md` line. Added under "Changed". (3) The keys module's comments spoke only of a sidebar. Fixed with the rename and "a sidebar or a list". (4) No test proved Escape closes the list before a sidebar. Added. (5) The list's width rested on an inherited `white-space`. Fixed: its own `white-space: nowrap` and `width: max-content`. (6) Keys by index. Fixed: keyed by place. (7) Web 6.2: some comments were phrases. Fixed.
- Round 1, `docs/WEB_STYLE.md`: (1) Web 7.2, as above. (2) Web 6.1: a one-letter name in `trail.test.ts`. Renamed. (3) Web 1.2: `sidebar-keys.ts` no longer named what it holds. Renamed `overlay-keys.ts`. Borderline, applied: Web 1.2 for `PageHeader`, so the "…" and its list moved to `HiddenSteps.svelte`.
- Round 1, `code-style`: (1) The open state could outlive the "…" button when a resize removed it, and then take an Escape from a sidebar. Fixed by the split: the state goes with `HiddenSteps`. (2) `kind: 'hidden'` read as a hidden place. Renamed `'more'`. (3) The comments, as above. (4) `phone` was checked twice in `trailParts`. Fixed.
- Round 2, `mr-review`: pass. Nits: (1) a ragged comment in `overlay-keys.ts`. Rewrapped. (2) The list stays open when Tab takes focus out of it. Not changed: Escape or a press closes it, the sidebars behave the same, and no rule asks for it.
- Round 2, `docs/WEB_STYLE.md`: (1) Web 2.1: the `'All' | 'All tickets'` label type was written twice. Now `AllLabel` in `trail.ts`. (2) Web 6.1: four test names put the qualifier first. Renamed (`linksShown`, `linksHidden`, `stepsDeep`, `currentDeep`).
- Round 2, `code-style`: (1) the key of a place was worked out in two places. Now `keyOf` in `trail.ts`. (2) `trailParts` added all tickets and took it off again. Simplified.

The round 2 fixes were a type, a function moved, a simpler body for `trailParts` with its tests unchanged, and renames, so no third round.

### 2. V5 Auto-scroll while dragging (TL-221)

Commit "UI2.V5: auto-scroll while dragging". `edgeSpeed(pointer, start, end)` in `lift.ts` gives the scroll for one frame: 0 at 40 px or more from both edges, up to 20 px at an edge, negative near the start; in a box too short for two zones the two pulls offset each other. `Board.svelte` runs one animation frame at a time from lift to drop or cancel, and stops on unmount: on a phone the page scrolls; otherwise the column list under the pointer scrolls up and down, and the board sideways. After a scroll the landing place is found again, and the carry changes only when that place does. Tests first: the five `edgeSpeed` tests and the scroll and stop tests in `Board.svelte.test.ts` failed before the code; the tests added in review (landing after a scroll, the board's sideways scroll, the page scroll on a phone) were each seen to fail with that part of the code taken out. `npm run check` (0 errors, 0 warnings) and `npm test` (1100 tests, on main 78a30cc) pass.

Found in the browser and fixed in the item: a card held at an edge redrew every column on every frame, which restarted the cards' glides (`animate:flip`) over and over. In the column the card left, the cards stretched and slid sideways without end (scale 8 after 3 s), and a sideways scroll bar came and went, which changed the list's height and kept the scroll going. Fixed in two parts: the columns' cards follow `carriedGroup`, which stays the same through a carry, so a column is drawn again only when what it holds changes (this also helps ordinary drags); and the column's list has `overflow-x: hidden`.

Browser check `drag-scroll.mjs` (new), on a fresh server of its own (port 4197) and private debugging ports, Chromium and Zen: at 1440 px a card held at the To do list's bottom edge scrolls it (no faster than 20 px a frame: 320 px in 300 ms in Chromium, 192 px in Zen), the In progress cards hold still, no sideways bar shows, and the card drops at place 28 to 30, below the 13 in sight at first; at 750 px the board scrolls sideways (582 px); at 390 px the page scrolls (864 to 1067 px) and the card drops below the 9 in sight at first. 18 of 18 pass. `drag-clipping.mjs` and `tab-drop.mjs` still pass in Chromium. Zen does not scroll a held list by itself: its speed is lower than Chromium's, not doubled. One early Chromium run used the shared debugging port 9335 and may have reached another worker's browser; it was discarded.

Reviews in separate subagents:

- `mr-review`, round 1: (1) no CHANGELOG line. Added under "Changed". (2) Web 7.2, tests found the list by structure. Fixed: by role. (3) No jsdom test for landing again after a scroll, the sideways scroll or the page scroll. Added, with a layout stub that moves rows and columns by their scroll. (4) The scroll starts at lift. Kept: a lift needs a 5 px move first, so the operator is already dragging. (5) `'[data-column] > ul'` ties Board to Column's markup. Kept: `pressBoard` uses the same selector. (6) `scrollBy` named like the DOM method. Renamed `scrollAlong`. (7) Repeated test helpers. Fixed: `carry` uses a shared `hold`; `renderWideLevel` moved up.
- `mr-review`, round 2: (1) the speed is per frame, so a 120 Hz screen scrolls at about 2,400 px a second. Kept as the plan decided ("20 px a frame, about 1,200 px a second at 60 Hz"); the check's comment now says its bound is for 60 frames a second. The operator may want it per second instead (scale by the frame's time). (2) A comment on the check's drop above the board. Added.
- `docs/WEB_STYLE.md`, round 1: Web 7.2 (fixed above); Web 7.1, a test name claimed "faster nearer the edge" (dropped; the `edgeSpeed` tests prove it) and the missing tests (added above); Web 1.4, an unused `edgeFrame = 0`. Removed. Round 2: Web 7.2, the sideways test found the board by structure. Fixed: it now asserts the move the operator would see (into Done). Round 3: nothing new.
- `code-style`, round 1: the same Web 7.2 finding and helpers; a side effect inside `&&` (Style 5.8, rewritten as an `if`); the `scrollBy` name; a test that threw away the list it had; a one-letter name and an empty `catch` with no reason in the check. All fixed. Round 2: nothing new; one optional nit on `sameTarget`'s compound condition, kept.

Deferred: if item 7 (V4) makes the page scroll from 700 to 999 px, `scrollUnder` must treat that width as it treats a phone.

**Speed by time (follow-up commit "UI2.V5: auto-scroll speed by time").** The operator decided on 01/12/2026 that the speed is by time, not by frame: up to 1,200 px a second at the edge, each frame moving by its own elapsed time, so the scroll feels the same at 60 and 120 Hz. `edgeSpeed` now gives pixels a second; `frameSeconds` turns a frame's milliseconds into seconds and counts a frame longer than 50 ms (as after a switch to another tab) as 50 ms, so the scroll never jumps. `Board.svelte` takes the time from the animation frame; the first frame of each carry only notes its time. Tests first: the `edgeSpeed` and `frameSeconds` tests and the Board tests (the same distance in 100 ms at 60 and at 120 frames a second; a 5 s frame scrolls as far as 50 ms) failed before the code. `npm run check` (0 errors, 0 warnings) and `npm test` (1124 tests) pass.

Browser check `drag-scroll.mjs` again, on a fresh server of its own (port 4197) and private debugging ports (9373, 9374): 18 of 18 pass in Chromium and Zen. The check now measures the rate over 300 ms in the page's own time and expects about 960 px a second 8 px from the edge (800 to 1,250): Chromium 961, Zen 901. Per frame, Zen was slower than Chromium; by time the two agree.

Reviews in separate subagents, one round:

- `mr-review`: pass. (1) Steps under one pixel may be lost at 120 Hz. Checked in the browser: headless Chromium at a device pixel ratio of 1 drops a 0.25 px step (Zen keeps it). So at 120 Hz the outermost 2 px of the 40 px zone (under 60 px a second) do not scroll in Chromium, against 1 px at 60 Hz, and each frame's step is rounded. Not fixed: it is a small band at the zone's outer edge, and a fix keeps a remainder for each scroller; the operator can ask for it if it shows on the 120 Hz screen. (2) A comment wrapped unevenly. Fixed. (3) The check's lower bound was loose. Fixed: 800 to 1,250.
- `docs/WEB_STYLE.md`: Web 7.1, no test that a new carry starts without a scroll. Added ("starts each carry without a scroll, however long since the last one"); it fails with the reset taken out.
- `code-style`: the same comment wrap. Fixed.

The fixes were a comment, a test and the check's bound, so no second round.

**A faster speed test (commit "UI2.V5: a faster speed test").** In the full `npm test` on a loaded machine, "scrolls as far in the same time at 60 and at 120 frames a second" took about 5 s and failed on the 5 s timeout. A CPU profile showed most of the time in the test's own `getBoundingClientRect` mock in `useScrollingLayout`. It found the board with `querySelector(':scope > [data-column]')` on every element. `middlesOf` asks for the box of each of about 100 rows and of each row's list, so each frame searched all of the list about 100 times. The mock now checks only the element's children. The code did not change. In the full run the test went from 4,858 ms to 516 ms, and "lands the card where the scroll brought it" from 3,404 ms to 469 ms. The test still fails with the time scaling taken out (`frameSeconds` replaced by 1/60): expected 270 to be close to 180. `npm run check` (0 errors, 0 warnings) and `npm test` (1302 tests, twice) pass. Reviews in separate subagents: `mr-review` passed, with two nits. (1) The comment was hard to read. Fixed. (2) `this.matches('.board')` is plainer. Not taken: the mock finds elements by structure, not by class, as before. The `docs/WEB_STYLE.md` pass found nothing. It noted the same wording, which the fix covers.

### 3. V6 Say when a ticket is missing (TL-222)

Commit "UI2.V6: say when a ticket is missing". Tests first: four new tests in `page.svelte.test.ts` and the rewritten live-reload test ("reads only all tickets again, once an address that names no ticket is replaced", which replaced "says nothing of an address that names no ticket") were seen to fail on main, then passed. The two tests added after round 1 were not run on main; each asserts what main lacks (a message, and a replaced address). `npm run check` (0 errors, 0 warnings) and `npm test` (1087 tests after the rebase) pass. `readLevel` gives `{ level, missing }`, with `missing` one of `'not a ticket ID'`, `'not on the board'` or null; `missingText` chooses the words, "was removed elsewhere" included. The address goes to all tickets with `location.replace('#')`.

Browser check, on a fresh server of its own (port 4237, own debugging ports), Chromium and Zen at 390 and 1440 px: `#TL-99999` as the first address says "TL-99999 is not on the board." with Dismiss and no link, the address becomes all tickets, and Back goes to the page before, not to `#TL-99999`; `#notes` says "That address names no ticket."; changing the address to `#TL-88888` from all tickets says so; Dismiss takes it away. Step 3.3: a ticket open at 1440 px and removed through the API says "TL-2 was removed elsewhere." and goes to all tickets, unchanged. 36 of 36 pass. Not checked at 750 px; the banner has no rule of its own there.

Reviews in separate subagents:

- `mr-review`, round 1: (1) the test for `#notes` no longer checked how many reads it made. Fixed: it asserts `[null, null]`, and a new test asserts `['TL-99999', null, null]` for a missing ticket. (2) Web 2.1: the words were written in two functions, and `missing` carried text. Fixed: `missing` is a union with a meaning, and `missingText` holds all three texts. (3) A dense comment. Fixed. (4) No test for `#notes` after an address change. Added. Also: no CHANGELOG line. Added under "Changed". Deferred, as it was there before this item: `readPage` calls `location.replace('#')` after it waits for the comment and decision reads, so a ticket opened during that wait can be sent back to all tickets.
- `mr-review`, round 2: no new fault. It noted that a missing-ticket message stays when the operator then opens a ticket, until Dismiss or an edit that works, as "removed elsewhere" and every refusal do. Kept as it is: decision 4 chose "with Dismiss, as other messages have". The operator may change it (the other option: `follow` takes away an `'other'` message when a ticket opens).
- `docs/WEB_STYLE.md`, round 1: Web 6.2, the `LevelRead` comment was not a sentence. Fixed. Round 2: no findings.
- `code-style`: (1) Style 8.4, the parameter `wasOpen` of `missingText` meant something else than `wasOpen` in `readPage`. Renamed `removedElsewhere`. (2) `location.replace('#')` costs one more read of the top level, through `hashchange`. Kept: the removed-elsewhere path already did this, and the tests state it.

The round 2 fix was one rename, so no third round.

### 4. V7 Editor hint while editing (TL-223)

Commit "UI2.V7: editor hint while editing". Tests first: the three new tests in `Description.svelte.test.ts` failed on main, then passed. `npm run check` (0 errors, 0 warnings) and `npm test` (1081 tests) pass. `ticket-view.svelte.test.ts` lost its check of the old hint, as decision 8 removes it.

Browser check, on a fresh server of its own (port 4197): Chromium at 1440 and 750 px, and at 390 px with touch emulation (`hover: none` true); Zen at 1440, 750 and 390 px. Every case: no hint under the shown text; the open box shows only the expected words ("Tap outside to save" with touch, else "Cmd+Enter saves · Esc cancels"); the hint sits under the box it describes; Escape closes the box and the hint goes.

Reviews, one round, in separate subagents:

- `mr-review`: (1) `CHANGELOG.md` had no entry. Fixed: a line under "Changed". (2) "Tap outside to save" is not checked on iOS Safari, which may not take focus from the box on a tap on content that cannot take focus. Not fixed: needs a check on an iPhone or the iOS Simulator; deferred. Noted, not changed: a touch screen has no way to cancel an edit (Esc only), as before this item.
- `docs/WEB_STYLE.md`: (1) Web 7.1: a test name said it "shows" both hints, which jsdom cannot prove. Renamed to "points the open box to a hint that holds the key text and the touch text". (2) Web 6.2: the helper's comment was not a sentence. Fixed.
- `code-style`: the same test name (fixed above), and no test opened the box from "Add a description". Added one.

The fixes were a rename, a comment, one test and a CHANGELOG line, so no second round.

### 5. V10 Phone: add a ticket on any tab (TL-226)

Commit "UI2.V10: add a ticket on any phone tab". With decision 5 as recommended: on a phone, one `NewTicketLine` (reused as it is) sits under the stage tabs on every tab and adds to Backlog under the open ticket, as before; the Backlog column's own line does not show on a phone. Board decides where the line goes and passes Column a `newTicketLine` prop; Column no longer names Backlog. Desktop is unchanged. Tests first: the two new phone tests in `Board.svelte.test.ts` (one line on every tab, outside the stage panel, adding with `parent: null`; and with `parent: 'TL-4'` under a ticket) failed before the code; the 700 px test (one line, at the end of Backlog) guards the other side of the width. `npm run check` (0 errors, 0 warnings) and `npm test` (1119 tests, on main d579b15) pass.

Browser check `phone-new-ticket.mjs` (new), on a fresh server of its own (port 4197) and private debugging ports, Chromium and Zen: at 390 px, on each of the four tabs, one line under the tabs, in sight without a scroll, and none in the stage shown; a ticket added from the In progress tab is in Backlog under the open ticket, and the Backlog tab's count goes from 3 to 4; at 750 and 1440 px, one line, at the end of Backlog. 16 of 16 pass. Screenshots `phone-fixture` and `phone-top` taken again in the check's scratch folder.

Reviews in separate subagents, one round:

- `mr-review`: pass, with nits. (1) Text typed in the open line is lost if the window crosses 700 px while it is open, as the line moves. Kept: rare, and keeping it means lifting the line's text out of `NewTicketLine`, which the item reuses as it is. (2) `NewTicketLine`'s style comment said the line sits at the end of the column. Fixed: it says what the line looks like, not where it is. (3) A snippet in place of the `newTicketLine` boolean. Kept: Column always shows the same component, and the boolean follows `headingHidden`. (4) On a phone the line is as wide as the tabs, not inset like the cards. Kept: it belongs to the tabs, not to the stage shown. Deferred: `call()` is copied in each check script.
- `docs/WEB_STYLE.md`: Web 6.2, the same comment as (2). Fixed.
- `code-style`: nothing to fix.

A CHANGELOG line was added under "Changed". The fixes were a comment and a CHANGELOG line, so no second round.

### 6. V11 Wrap long lines in code blocks (TL-227)

Commit "UI2.V11: wrap long lines in code blocks". `Markdown.svelte` styles only: `white-space: pre-wrap` on `pre`, and no `overflow-x: auto`. `overflow-wrap: anywhere` is not repeated on `pre`: the block takes it from `.markdown`, and the comment says so. `npm run check` (0 errors, 0 warnings) and `npm test` (1081 tests, after the rebase on V7) pass.

The browser check is the test, as jsdom has no layout. It ran on a fresh server of its own (port 4211) with a ticket whose description has a code block with one 180 character line and an indented line. On main it failed in Chromium and Zen at 1440, 750 and 390 px: the block's `scrollWidth` was 1450 against a `clientWidth` of 311 to 336. After the change, in both browsers and at all three widths, `scrollWidth` equals `clientWidth`, the indent stays and the page does not scroll sideways. At 390 px the description's fold still cuts the text at three lines with "Show all".

Reviews, in separate subagents:

- Round 1, `mr-review`: (1) `CHANGELOG.md` had no entry. Fixed: a line at the end of "Changed". (2) Nit: the comment's second and third lines used two tabs, not one tab and three spaces as other comments do. Fixed.
- Round 1, `docs/WEB_STYLE.md`: no findings.
- Round 2 on the fixes, both reviews: no new findings.

- `code-style` (added 01/12/2026, as TL-217 asks for three reviews): no findings.

### 8. V8 Error banner: name, no shift (TL-224)

Commit "UI2.V8: error banner names the ticket, no shift" (202aab7), on branch `ui2-v8`: made from `m22a-web` (d273166), then rebased on main (339b72c) once M22a landed. The rebase joined only the CHANGELOG and this file by hand; of the code files it touches, only `+layout.svelte` had changed on main (a new `--waiting` colour), in other lines. Tests first: the four `editFailureMessage` tests in `edits.test.ts` and the changed page test in `editing.svelte.test.ts` ("refuses one that has sub-tickets, and says why, naming it") failed before the code. `npm run check` (0 errors, 0 warnings) and `npm test` (1290 tests) pass. Both banners lie in one fixed layer (`.messages` in `+page.svelte`): from 700 px just under the header, on a phone at the top of the window. It is centred on the window and keeps as far from each edge as a sidebar's Close button reaches. Its z-index (25) is over the sidebars (20) and under the header's "…" list (30). The header's height (`--header-height`) and the Close button's size (`--close-button-size`) are each set once, in `+layout.svelte`; `PageHeader` now has a fixed `height` from 700 px, not a `min-height`.

The browser check is a new file, `error-banner.mjs`, not `card-controls.mjs` extended: it needs a width argument and nested levels, and the hover steps of `card-controls.mjs` do not work at phone width. It ran on a fresh server of its own (port 4194) and private debugging ports (9383, 9384). Before the layer it failed: the card moved 84 px at 1440 (as the audit says) and 102 px at 390, and the header buttons moved with it. Each later step was also seen to fail first: the "…" list blocked at z-index 40 (390 px), and the comments sidebar's Close covered at 750 and 390 px. Now 46 of 46 pass in Chromium and Zen at 1440, 750 and 390 px: the refusal names the ticket; the card and the header's buttons do not move; from 700 px the banner leaves the header in sight; the "…" list and the sidebar's Close take the pointer while the banner shows; no sideways scroll; Dismiss takes the banner away with nothing moving. The probe sits in Backlog from 700 px, as the board scrolls sideways below 1000 px until V4 lands.

Reviews in separate subagents, five rounds:

- Round 1, `mr-review`: (1) z-index 40 hid the "…" list. Fixed: 25, with a check step. (2) A work reference in the check's header. Removed. (3) `top: 60px` copied the header's 52 px. Fixed: `--header-height`. (4) "operator" and "user" in one comment. Fixed. (5) Prettier spacing in the check. Fixed.
- Round 1, `code-style`: the advice text written twice (fixed: `hasSubTicketsAdvice`); a compound condition (fixed: guard clauses); the same `top` copy, comment wording and work reference; the check's POSTs not checked (fixed).
- Round 1, `docs/WEB_STYLE.md`: Web 6.3, Web 2.1 (twice): the same three, fixed as above.
- Round 2, `mr-review`: (1) at 700 to 760 px the banner covered a sidebar's Close button. Fixed: the layer keeps clear of it, with a check step that failed first at 750 and 390 px. (2) The plan asks for Zen and 750 px too. Run: all six pass. (3) A carried card passes under the banner. Kept: it passes under the sidebars too. (4) A failed cleanup is silent. Fixed.
- Round 2, `code-style`: the check's `api` did not throw on a refused request (fixed, as the sibling checks do); `--header-height` used as a `min-height` (fixed: `height` from 700 px).
- Round 2, `docs/WEB_STYLE.md`: the layout comment "this high from 700 px" said to be untrue. Kept: `PageHeader` sets the height to auto under 700 px, so it is true. Short callback names in the check: kept, as the sibling checks use them and the file is outside `web/`.
- Round 3, `mr-review`: (1) on a ticket view from 700 px the banner lies over the name line and its Edit button; (2) with a wrapped banner on a phone, or two banners, it can lie over the top of a sidebar below its Close row. Kept: an overlay covers what is under it until Dismiss, as the plan chose; the CHANGELOG now says "over the top of the page, under the header". (3) The check exited 0 on a failure. Fixed.
- Round 3, `code-style` and `docs/WEB_STYLE.md`: `right: 64px` copied the Close button's size (fixed: `--close-button-size`); `rect` gave null for a missing element (fixed: it throws naming it).
- Round 4, `mr-review`: the banner sat 24 px left of centre. Fixed: centred, with a `max-width` that keeps clear of Close at both edges. `code-style`: a `press` helper that names a missing control, and one rounding for both shift tests. Fixed. `docs/WEB_STYLE.md`: Sidebar and HiddenSteps did not name their order against the banners. Fixed: a comment beside each z-index.
- Round 5, `mr-review`: no findings. `code-style`: two names in the check (`left`, `moved`). Fixed: `remaining`, and one `cardShift` helper. `docs/WEB_STYLE.md`: the two z-index comments were not sentences. Fixed.

The round 5 fixes were comment wording and two names in the check, so no sixth round; the check passed again after them (46 of 46).

### 9. V9 Say what each count counts (TL-225)

Commit "UI2.V9: say what each count counts" (6612207), on branch `ui2-v9` from `m22a-web` (d273166), not yet rebased on main. `ProgressBar` has an `allLevels` prop; the open ticket's two bars (in the header, and under the name on a phone) pass it, and read "3/7 done, all levels". The bar's accessible name and its `title` end with ", all levels" too, as the visible words are hidden from a screen reader. The cards' bars and "5 sub-tickets" do not change. Tests first: the header, single sub-ticket and phone tests in `ticket-view.svelte.test.ts` failed before the code (3 failed), then passed. The card test was written with them and passes on both, as it guards what must not change. `npm run check` (0 errors, 0 warnings) and `npm test` (1288 tests) pass.

Browser check, Chromium only, on a fresh server of its own (port 4195, its own board file) and a private copy of `browser.mjs` (debugging ports 9385 and 9386). The board has a ticket with five sub-tickets, one of them with three of its own. At 1440 and 750 px, the header bar reads "2/8 done, all levels", its name and title end ", all levels", the words are not cut, the bar keeps 127 px, the header is one row (52 px), the line under the name says "5 sub-tickets", and a card's bar still reads "1/3 done". At 390 px the bar sits under the name with the same words, and the header is one row (67 px). At 750 px with a three-level trail of long names, the bar keeps 128 px and the trail is cut first. At 700 px (the narrowest width with the bar in the header), with a total of "100/120 done, all levels", the box keeps 240 px, the bar 100 px, and the words end inside the box. 33 of 33 pass. Not checked: Zen, and the audit's `desktop-fixture` screenshot taken again on the audit's board.

Reviews in separate subagents:

- Round 1, `mr-review`: (1) the header box's `min-width: 120px` is less than the new words, so at that floor the bar would vanish. Checked in the browser at 700 px with a long trail and a three-digit total: the trail gives way first and the box keeps its 240 px, so the floor is not reached; the CSS is not changed. (2) The header test proved two things. Its old name is back, and a new test proves the "all levels" words show with "5 sub-tickets". (3) The phone test did not check the title. Added.
- Round 1, `code-style`: (1) Style 9.5 and 8.4: the card test's name gave a wrong reason ("a card counts only what is below it"; a card's bar counts every level too). Renamed: "which show no count of direct sub-tickets beside the bar". (2) The prop comment was hard to read. Rewritten.
- Round 1, `docs/WEB_STYLE.md`: Web 7.1, the same card test name. Fixed as above.
- Round 2, `mr-review`: (1) the CHANGELOG's "its name" could be read as the ticket's name. Reworded. (2) Two header tests both check "3/7 done, all levels". Kept: the new test's point is the pair of counts.
- Round 2, `code-style` and `docs/WEB_STYLE.md` (Style 9.5, Web 7.1): the new test's name said "beside", but on a wide screen the bar is in the header and the line in the details. Renamed: "shows the all-levels count and the count of direct sub-tickets at once".

The round 2 fixes were a test name and a CHANGELOG sentence, so no third round.

### 7. V4 Stack details below 1000 px (TL-220)

Commit "UI2.V4: stack details below 1000 px" (051ec46, made on `m22a-web`'s d273166 and rebased on main 0d7b9a7). The rebase joined `pageScrolls` with V5's speed by time: the page path scrolls by `edgeSpeed` times the frame's seconds, as the phone path did; the new Board tests count the first frame, which only notes its time, as V5's do. With decision 3 as recommended. `stackedQuery = '(max-width: 999px)'` sits beside `phoneQuery` in `layout.ts`, whose comments say which rules follow which query. Below 1000 px a ticket's view stacks its details above the board, with no resizer and no chosen width; the description folds; the progress bar stays in the header from 700 px; the board keeps four columns and the stage tabs stay a phone's. The page scrolls as a whole there: `+page.svelte` marks `main` with `ticket-open`, so the view of all tickets keeps its own column scrolls from 700 px. The sidebars were placed against `.panes`, which is now as tall as the page, so `TicketView` sets `--sidebar-position: fixed` below 1000 px and `Sidebar` reads it. Step 5: `Board` takes a required `pageScrolls` prop, its only input for which way to scroll (`TicketView` passes `stacked`, `+page.svelte` passes `phone` for all tickets); where the page scrolls, a carried card scrolls the page up and down and the board still sideways, as four columns do not fit at 750 px. This closes item 2's deferred note.

Files beyond the plan's list, each from "the page scrolls as a whole": `Board.svelte`, `Sidebar.svelte`, `+page.svelte`, `Description.svelte` (comments only), `drag-scroll.mjs`, and a new check `stacked-details.mjs`.

Tests first: the 999 px tests (no resizer, the description folds) and the Board test that the page, not the list, scrolls where the page scrolls failed before the code; then the sideways test where the page scrolls failed until the page path kept the sideways scroll. `npm run check` (0 errors, 0 warnings) and `npm test` (1292 tests before the rebase, 1314 after it, run twice) pass.

Browser check on a fresh server of its own (port 4193, its own board file), a private copy of `browser.mjs` on debugging ports 9381 and 9382. `stacked-details.mjs` (new): at 1440 px the details sit beside the board with the resizer, and the lists scroll, not the page; at 990 and 750 px the details sit above the board at full width, no resizer, four columns and no tabs, the board takes the width, the description folds, the progress bar and the colour row show, the header is one line (52 px, as at 1440), the page scrolls as a whole and never sideways, and the Decisions sidebar stays at the window's top after a scroll; at 390 px the phone layout is as before; the view of all tickets at 750 px does not scroll as a page. 34 of 34 pass in Chromium and in Zen; on the old build 14 fail in Chromium. `drag-scroll.mjs` gained a 750 px case: a card held at the window's bottom edge scrolls the page (624 to 992 px) and not the To do list; 10 of 10 pass in Chromium and Zen, and the new case fails on the old build. Screenshots `mid-fixture` and `mid-decisions` were taken again at 750 and 990 px in the check's scratch folder. A first Zen run failed at its first measure in both scripts and passed on each run after. One early "before" run reached another worker's server, which already held port 4194: the checks removed every ticket they made there, and the "before" run was made again on port 4193.

Reviews in separate subagents:

- Round 1, `mr-review`: (1) an open sidebar now lies over the header from 700 to 999 px, as on a phone. Kept, as decision 3 chose the phone's layout; the `Sidebar` comment and the CHANGELOG say so; the operator may want a sticky header there with the sidebar below it instead. (2) Web 6.2, `Description.svelte` comments said "on a phone". Fixed. (3) Web 1.4, `pageScrolls` was optional though every caller passes it. Now required. (4) Web 7.1, two tests set a width Board no longer reads. Removed and renamed. (5) A CHANGELOG wrap, and "a few lines" for three. Fixed. Deferred, as it is so on a phone already: while a view flies in, its transform places a fixed sidebar against the view.
- Round 1, `code-style`: (1) Style 4.1, Board decided the page scroll from its own phone check and the prop. Fixed: the prop is the only input. (2) A bare boolean in `renderWideLevel`. Now an options object. (3) A test looped over two widths. Now `it.each`. (4) The check guessed the Decisions button's name. Now one name, and it throws if the button is missing. (5) A check's detail did not explain a failure. Fixed.
- Round 1, `docs/WEB_STYLE.md`: Web 7.1, a test name claimed a 700 px boundary it did not prove. Renamed.
- Round 2, `mr-review`: pass, with one design finding for the operator: from 700 to 999 px the column lists no longer clip, so each column's "load on scroll" watch sees its tenth card from the end at once and a ticket view reads every page of each column when it opens, as the phone already does for its one column. Not changed: a fix (watch against the window where the page scrolls) changes phone paging too, which is beyond this item.
- Round 2, `docs/WEB_STYLE.md`: Web 6.2, the new helper comment was not a sentence. Fixed. Round 2, `code-style`: a check comment claimed more than the check tests. Fixed.

The round 2 fixes were two comments, so no third round.

After the rebase on main (V5's speed by time, M23.1, V9, V8), the join was mechanical: the page path scales by the frame's seconds as V5's phone path did, and the new Board tests count V5's first frame; Board tests that main added pass `pageScrolls`. The browser checks ran again on a fresh server (port 4193) from a private folder of checks on ports 9381 and 9382: `stacked-details.mjs` 34 of 34 and `drag-scroll.mjs` 10 of 10 in Chromium and Zen; V8's `error-banner.mjs` passes at 1440, 990, 750 and 390 px in both, so the banner layer sits under the header over the stacked details at 750 px, and the fixed comments sidebar's Close button takes the pointer. Under a load average near 37, V5's own 1440 px speed case once read 705 px a second in Zen; it read 874 and 895 on later runs.

### TL-265 Page columns by window scroll

Found by V4's round 2 review; the operator approved it as the next item on 01/12/2026. Branch `ui2-paging` from 814bd8c (V4 on main f8c8540).

Plan: `Column` takes Board's `pageScrolls`, the one source of truth for which way the page scrolls; where the page scrolls, its "load more" watch uses the window (`IntersectionObserver` root null) in place of the list, as the list no longer clips. `whenShown` takes a null root for the window. One Board test first: where the page scrolls, the watch is on the tenth card from the end within the window, nothing loads on open, and it asks for the next page when the card shows. A browser check, `page-scroll-paging.mjs`.

Commit "UI2: page columns by window scroll". Tests first: the new Board test failed before the code (the root was the list), then passed. `npm run check` (0 errors, 0 warnings) and `npm test` (1309 tests) pass.

Browser check, `page-scroll-paging.mjs` (new), on its own server (port 4201, its own board file) and a private copy of `browser.mjs` (debugging ports 9399 and 9400). A ticket with 150 sub-tickets in Backlog and 150 in In progress (three pages each). At 1440 px the view opens with 50 in each column and scrolling a list loads all 150; at 750 and 390 px the view opens with 50 in each column shown and scrolling the window to the end loads all 150. 6 of 6 pass in Chromium and in Zen; on the old build, Chromium fails both "opens with one page" checks (150 loaded on open).

Reviews in separate subagents:

- Round 1, `mr-review`: pass on the fix (`pageScrolls` is true at exactly the widths where the page scrolls; a column off to the side is still clipped by the board's sideways scroll; Comments and Decisions keep their own scrolling lists, so they need no change). One finding: the check copied `scrollColumnTo`'s loop and card count, and had drifted already (10 looks at 150 ms, not 20 at 100 ms). Fixed: `browser.mjs` has one `scrollUntil` loop behind `scrollColumnTo` and a new `scrollWindowTo`, and exports `cardsIn`.
- Round 1, `code-style`: (1) Style 1.4, the same copied loop. Fixed as above. (2) Style 8.6, `renderWide` took a bare `true`. Now an options object.
- Round 1, `docs/WEB_STYLE.md`: no findings.
- Round 2, `mr-review`: Style 1.4, `live-real.mjs` kept its own copy of the card count. Now it uses `cardsIn`.
- Round 2, `code-style`: Style 8.5, the callback came before the options. `onMore` is now in the options object, last.
- Round 2, `docs/WEB_STYLE.md`: no findings.
- Round 3, `mr-review` and `code-style`: no findings. Deferred, older than this item: `renderWide` and `renderWideLevel` in `Board.svelte.test.ts` could be one helper.
- Round 3, `docs/WEB_STYLE.md`: Web 2.1, the options typed `onMore` with `string` for a column. Now `Column` from `types.ts`.

The round 3 fix was a type name, so no fourth round. After the fixes, `npm run check` (0 errors, 0 warnings) and `npm test` (1309 tests) pass, and `page-scroll-paging.mjs` passes 6 of 6 in Chromium and in Zen.

Rebased onto main e329055 (V4 landed as b283799 and e329055); the plan file's two appended records were joined by hand. After the rebase, `npm run check` (0 errors, 0 warnings) and `npm test` (1315 tests) pass, and `page-scroll-paging.mjs` passes 6 of 6 in Chromium and in Zen. Another worker's Zen held port 9400, so the Zen run used 9410.

### 10. V2 Show when the board is not live (TL-218)

Commit "UI2.V2: show when the board is not live", on branch `ui2-v2` from `ui2-v8` (0d7b9a7), rebased on main (9bd3a47) once V8 landed; the rebase joined only this file by hand. `watch(onChange, onNewVersion, onLive)` calls `onLive(false)` on each stream error, whether the browser reconnects or gives up, and `onLive(true)` when a stream opens; a poll does not change it, and nothing is said after watching stops. The page turns `live` false once the stream has been down 2 s (decision 2); a repeat error does not restart the wait. `PageHeader` shows "Not live: reconnecting…" in an always present `role="status"` span; on a ticket's level `TicketView` passes `live` through. An edit that fails with no refusal while not live says "Can't reach the server, and the change was not saved." (`MessageSource` `'edit while not live'`); a stream that opens, or an edit that works, takes it away. Tests first: the `watch` tests failed (no `onLive` calls), the page tests failed (no `onLive` passed); with the 2 s delay set to 0, or the edit branch taken out, the matching page tests fail. `npm run check` (0 errors, 0 warnings) and `npm test` (1322 tests; 1329 after the rebase) pass; the browser check passed again after the rebase.

Found in the browser and fixed in the item: at 390 px on a ticket's level the full line overlapped the trail. On a phone only "Not live" shows; the rest is hidden from sight only, so a screen reader hears all of it. With the line showing at 390 px on a ticket's level, the open ticket's ID in the trail is cut to "TL…".

Browser check (a private script, not kept), on a fresh server of its own (port 4200, its own board file) and a private copy of `browser.mjs` (debugging ports 9397, 9398), Chromium and Zen at 1440 and 390 px: no line while live; none 1 s after the server stops; the line after 3.5 s; no sideways scroll, header height unchanged (52 px, 67 px on a phone); a rename while down says the new words; with the server started again both go within 15 s. 24 of 24 pass. Not checked: 750 px; a screen reader.

Reviews in separate subagents:

- Round 1, `mr-review`: (1) a working edit left the "not saved" message, now false, while the stream stayed closed (a 502 or full stream slots). Fixed: an edit that works takes it away, with a test that failed first. (2) `.not-live:empty { display: none }` took the status out of the accessibility tree. Fixed: `position: absolute`, so it leaves the row but stays a status. (3) Web 4.2 says a lost connection shows as "something went wrong". Not changed: the plan's approved words; the style guide is the operator's (see below). (4) The `open` handler guarded one line. Fixed: a guard clause. (5) No `PageHeader` test with `live: false`. Added, both ways. (6) The refusal test only checked the words were absent. Fixed: it expects the `not_found` words. (7) The clear by source written twice. Fixed: `clearReadFailure` renamed `clearMessageFrom` and used for every source.
- Round 1, `code-style`: (1 to 3) `onLive(boolean)` is a flag argument; three positional callbacks; "live" means two things. Kept the plan's decided signature ("a third callback on `watch`"); the page names the argument `streamOpen` and keeps `live` for its delayed state. (4) As mr-review 7. (5) A compound guard. Fixed: `??=`. (6) A negated compound ternary. Fixed: a guard clause. (7) Web 4.2, as above. (8) `notReachedText` unlike its neighbours. Renamed `editNotReached`, beside `refreshFailed`.
- Round 1, `docs/WEB_STYLE.md`: (1) Web 4.2, as above. (2) Web 6.1: `streamUp` and `goingDown`. Renamed `streamOpen` and `notLiveWait`. (3) Web 6.2: four comments not full sentences. Fixed. (4) `getByRole('status')` would also match the search dialog's status. Not changed: no test opens both.
- Round 2, `mr-review`: (1) the CHANGELOG did not say a working edit takes the message away. Fixed. (2) The `clearMessageFrom` comment listed only some callers. Fixed: it states its contract only. (3) No test sees the CSS. Kept: jsdom does not apply component CSS. `code-style`: the same comment. `docs/WEB_STYLE.md`: the same comment, and Web 7.1, no test that a late `open` after stop neither calls back nor asks for the served build. Added; it fails without the guard.
- Round 3: `mr-review` and `docs/WEB_STYLE.md` passed; one wording note (the test said "reads the build" where its neighbour says "asks for the served build"), fixed. `code-style`: the new test and the one above it proved the same guard. Merged into one.

The round 3 fixes were a test name and two tests merged into one, so no fourth round.

For the operator: Web 4.2 now disagrees with the code. It says a lost connection shows as "something went wrong"; while the board is not live, an edit that fails with no refusal now says "Can't reach the server, and the change was not saved.", as this item's plan says. The guide needs a line for that case, or the item goes back to the old words.

## Closing check

Run on 01/12/2026 to close the gaps in "Done when" before the operator signs off. Tested main at 79e22a0, built in a detached worktree, on a server of its own (port 4206, its own board file) and a private copy of `browser.mjs` (debugging ports 9409 and 9410). Main moved during the run (M23 and TL-269 landed); the results are for 79e22a0. No code was changed.

The board was a fresh copy shaped like the audit's fixture: "Audit fixture: a long ticket nam" (TL-2) under "Kanban" (TL-1), overdue dates, a long Markdown description with a code block, 40 sub-tickets (10 in each column, one named with 32 W's), a chain 8 deep below the first sub-ticket (deepest TL-54, a trail of 10 steps), 55 comments and 6 open decisions. The private scripts (`fixture.mjs`, `close.mjs` for V3, V6 and V9, `v2.mjs` for V2, `after-shots.mjs`) were not kept.

### Items by browser and width

"Record" means the item's record above already showed it passed, so it was not run again. "Closing" means this check ran it.

| Item | Chromium 1440 | Chromium 750 | Chromium 390 | Zen 1440 | Zen 750 | Zen 390 |
|---|---|---|---|---|---|---|
| V3 trail | record; closing | record; closing | record; closing | record; closing | record (see below); closing | record; closing |
| V5 drag scroll | record | record | record | record | record | record |
| V6 missing ticket | record | **closing** | record | record | **closing** | record |
| V7 editor hint | record | record | record | record | record | record |
| V10 phone new ticket | record | record | record | record | record | record |
| V11 code blocks | record | record | record | record | record | record |
| V4 stacked details | record | record | record | record | record | record |
| V8 error banner | record | record | record | record | record | record |
| V9 counts | record | record | record; closing | **closing** | **closing** | **closing** |
| V2 not live | record; closing | **closing** | record | record | **closing** | record |
| TL-265 paging | record | record | record | record | record | record |

Bold cells were gaps. Each now passes:

- V3, 6 of 6 widths (5 checks each): the record ran before M22a's Search was on main (see Risks). With Search in the header, the trail at depth 10 is one row, Search sits in the header to the right of the trail, the header keeps its height (52 px, 67 px on a phone), and the page does not scroll sideways. The record's Zen 750 px Tab case (passed alone in a fresh Zen) was not run again.
- V6 at 750 px, Chromium and Zen (9 checks each): `#TL-99999` says "TL-99999 is not on the board." with no link, and the address goes to all tickets; `#notes` says "That address names no ticket."; a change of address to `#TL-88888` says so and is replaced, and Back returns to the ticket before it; Dismiss takes the banner away; no sideways scroll.
- V9 in Zen at 1440, 750 and 390 px (9 checks each): one own bar, in the header from 700 px and under the name on a phone; it reads "12/52 done, all levels", not cut; its name and title end ", all levels"; "40 sub-tickets" stays; a card's bar reads "0/8 done" with no "all levels"; the header keeps its height; no sideways scroll. Since then, eae0801 (TL-269) took ", all levels" away at the operator's request, so these words are no longer on main.
- V2 at 750 px, Chromium and Zen (7 checks each): no line while live, none 1 s after the server stops, "Not live: reconnecting…" after 3.5 s, the header keeps its height, no sideways scroll, a card dragged while down says "Can't reach the server, and the change was not saved.", and with the server started again both go within 15 s. The 1440 px Chromium run again only took the screenshots, and passed.

### Screenshots taken again

In `.scratch/web/ui-audit-2/after/`, with the audit's names (the audit's own are on branch `ui-audit-2`, 322b8d3). Phone shots in Chromium use touch emulation, so `hover: none` holds.

| Item | Screenshots | What they show |
|---|---|---|
| V2 | `chromium-desktop-server-down`, `chromium-desktop-server-back` | "Not live: reconnecting…" in the header while the server is down; after it is back, no line and no banner. |
| V3 | `chromium-desktop-deep`, `chromium-mid-deep`, `chromium-phone-deep`, `zen-mid-deep` | The depth 10 trail on one row, with "…", beside Search. |
| V4 | `chromium-mid-fixture`, `chromium-mid-decisions` | At 750 px the details above the board at full width, the header on one line; the Decisions sidebar over the page. |
| V5 | `chromium-desktop-drag-todo-edge` | A card held at the To do list's bottom edge, the list scrolled to its end. Taken by `drag-scroll.mjs` on its own probe (30 cards in To do), as the fixture's To do column does not overflow. |
| V6 | `chromium-desktop-missing-ticket` | "TL-99999 is not on the board." with Dismiss, over all tickets. |
| V7 | `chromium-desktop-description-editor`, `chromium-phone-description-editor`, `chromium-phone-fixture` | "Cmd+Enter saves · Esc cancels" under the open box; "Tap outside to save" on a phone; no hint under the shown text. |
| V8 | `chromium-desktop-remove-parent` | "TL-3 still has sub-tickets: remove or move them first." over the board, nothing moved. |
| V9 | `chromium-desktop-fixture`, `zen-desktop-fixture` | "12/52 done, all levels" in the header and "40 sub-tickets" in the details (words since removed by TL-269). |
| V10 | `chromium-phone-fixture`, `chromium-phone-top` | "+ New ticket" under the stage tabs, on the In progress tab, in sight. |
| V11 | `chromium-desktop-focus-8` | The code block's long line wrapped, the indent kept. |

Also taken: `zen-phone-fixture`. Not taken again, as no V2 to V11 finding names them: the audit's comments, decisions, drag-from-name, keyboard-move, name-editor, new-ticket and top screenshots, and V1's `desktop-remove` and `phone-card-editor` (TL-216, not in this plan).

### Failures

None. One thing for the operator to look at: at 750 px the board shows three of its four columns, and Done is reached by the board's sideways scroll (`chromium-mid-fixture`, `chromium-mid-deep`, `zen-mid-deep`). V4's record says four columns do not fit at 750 px, and its check passes; step 7.4 of the plan says "all four columns at full width". The audit's finding (1.4 columns in sight) is fixed either way.

## TL-264: colour from a card's edit

Plan:

1. `TicketEditor` shows the existing `ColourPicker` inside its form when it edits a card (`size="card"`), under the dates row. The open ticket's editor does not, as its details already have the colour row.
2. The row sits in the form, so moving focus from the fields to the swatches does not save and close the editor. A press on a swatch keeps focus where it is, as a press on the × does (Firefox and Safari on macOS do not focus a pressed radio, so focus would leave and close the editor).
3. A pick is sent at once through `setColour`, with the row's own queueing and refusal handling; Enter and leaving still save the name and dates, and Escape undoes only those. The row is a radio group, so the arrow keys move the colour and Tab leaves the group.
4. Escape on a swatch undoes and closes, as on every other field.
5. Layout: the row lines up with the card's text (no inset), the swatches wrap on a phone, where they are 44px targets.
6. Tests first, in `colour-row.svelte.test.ts`: a card's edit has the row; a pick tints the card and the editor stays open; None clears it; a refusal says why; Escape from a swatch closes; a press on a swatch keeps focus.
7. Browser check in Chromium and Zen at 1440 and 390 px; reviews: `mr-review`, `code-style`, `docs/WEB_STYLE.md`.

Commit "TL-264: set a colour from a card's edit". Tests first: the card edit's row test failed (no Colour group), then the swatch press and Escape tests failed, then all passed. `npm run check` (0 errors, 0 warnings) and `npm test` (1335 tests) pass.

Found in the browser and fixed in the item: a press in the middle of None hit its crossed line, a part of the label, and in the card's edit did not pick None; the line now lets a press through to the radio (`pointer-events: none`).

Browser check (a private script and a private copy of `browser.mjs`, not kept), on a server of its own (port 4204, its own board file), debugging ports 9405 and 9406, Chromium and Zen at 1440 and 390 px: the pencil opens the edit with the Colour row; no sideways scroll; a click on Purple tints the card and the server has purple, the edit stays open and focus stays in the name; None clears it; Tab from the name reaches the row on its checked choice; Right picks Red, Left goes back to None; Escape on a swatch closes the edit. The open ticket's own row still sets and clears. 22 of 22 pass in Chromium; 20 of 22 in Zen, where the two misses are the focus ring: headless Zen's window never has focus (`document.hasFocus()` is false), so `:focus-visible` does not match. For the same reason Zen's "focus stays" passes without the guard being tested there; the jsdom test covers the guard. Not checked: 44px touch swatches (the headless browsers report a hover pointer), a screen reader.

Reviews in separate subagents:

- Round 1, `mr-review`: (1) no CHANGELOG line. Added, under Added. (2) The colour row's header comment named only the details. Fixed. (3) `size` chose content as well as layout (Web 3.5). Fixed: `TicketEditor` takes an optional `belowDates` snippet, and `TicketCard` passes the colour row; the editor no longer imports `ColourPicker`. (4) The Escape test did not prove the undo. Fixed: it types a name first and checks it was not saved; it fails with the form's Escape handler taken out. (5) No test that a press on a typed field goes through. Added; it fails with the check inverted. (6) `.editor :global(.colours)` reached into the child. Fixed: the 8px inset moved out of `ColourPicker` into a wrapper in `TicketView`, the one place that lines up with boxes. Deferred, older than this item: in the open ticket, the colour row is outside the edit form, so a swatch pressed while the name is being edited saves and closes that edit.
- Round 1, `code-style`: (1) as mr-review 3. (2) as mr-review 6. (3) as mr-review 2. (4) The card tests repeated the group lookup. `colours()` takes an optional container. (5) The swatch test's name said more than it proved. Renamed "stops a press on a swatch from moving focus". (6) The condition is named: `typedField`.
- Round 1, `docs/WEB_STYLE.md`: Web 7.1, as mr-review 5.

After the fixes, `npm run check` (0 errors, 0 warnings) and `npm test` (1336 tests) pass, and the browser check passes again as above.
- Round 2, `mr-review`: the "None" and refusal tests found the row on the whole page, not in the edit. Both use `colours(editor)` now. `code-style`: the same, and the card lookup copied in two tests is one `savedCard` helper (Style 1.4). `docs/WEB_STYLE.md`: Web 6.2, the helper's comment was a phrase; now a sentence.
- Round 3, `mr-review`, `code-style` and `docs/WEB_STYLE.md`: no new findings.

After round 2's fixes, `npm run check` (0 errors, 0 warnings) and `npm test` (1336 tests) pass.

For the operator: a colour is sent as it is picked, while the name and dates still wait for Enter or leaving, so Escape in a card's edit undoes the name and dates but not a colour already picked (as in the ticket's details, where a pick is sent at once). The pencil's hover text is now "Edit name, dates and colour". On a touch phone the swatches are 44 px, so the row wraps to two lines on a narrow card.

Rebased onto main 48a4823 (M23 and the UI2 closing check landed); this file's two appended sections were joined by hand. After the rebase, `npm run check` (0 errors, 0 warnings) and `npm test` (1334 tests; main dropped two) pass, and the browser check passes again as above (Chromium 22 of 22, Zen 20 of 22 with the same two focus ring misses).
## TL-270 and TL-216: remove from the details

The operator decided on 01/12/2026: no trash on the cards; a Remove button in the open ticket's details, pressed twice (TL-216's option 1). No server change.

1. Test, then `RemoveButton.svelte` in `lib/board/`: a `SmallButton` "Remove" at the end of the details. The first press turns it into a red "Remove?" for 4 s; a second press sends `removeTicket`. Escape, a press elsewhere or the 4 s put it back. `SmallButton` gets a `danger` look for it.
2. Test, then `TicketView` shows it under the description, for the open ticket.
3. Test, then the page (`edit` in `+page.svelte`): a removed open ticket takes the page to its parent's level, or to all tickets for a top-level one, with `location.replace`, so Back never returns to it. A refusal (sub-tickets) stays on the ticket and names it, as V8 does.
4. `TicketCard`: the trash, `--remove-shade` and their styles go; the card tests that pressed it change to the details or to the pencil. The pencil sits after the ID in the heading row, so it never covers the ID (the coordinator's request from the operator's screenshot).
5. Checks: `card-controls.mjs` drops the trash steps and checks the pencil never covers the ID; `error-banner.mjs` presses Remove twice in the probe's details; a new `details-remove.mjs` checks the two presses, Escape, a press elsewhere and the time-out, and the parent's level after a remove. Chromium and Zen at 1440, 750 and 390 px on a server of its own (port 4205).

### TL-270 and TL-216 Remove from the details

Commits "TL-270: remove from the ticket's details, press twice" (54d6cf0) and "TL-270: its reviews", on branch `tl270` from main (cafdfc3). Tests first: the `RemoveButton` tests and the page tests under "removing a ticket" failed before the code; each later fix had a test that failed first. The browser checks failed first on main's build: the pencil covered the ID at 1440, 750 and 390 px, the card had a trash, and the details had no Remove.

What changed: the card's trash, `--remove-shade` and their styles are gone. The details end with `RemoveButton`, a `SmallButton` with a new red `danger` look: the first press asks "Remove?" for 4 s; Escape, a press elsewhere, focus that leaves it or the wait put it back; the second press removes. A double-click only arms it, and a held Enter presses once. After a remove the page goes to the parent's level, or all tickets, with `location.replace`, so Back skips the removed ticket. The card's pencil sits after the ID in a room of its own, kept while hidden, so it never covers the ID; the ID no longer fades on hover.

Browser checks on a server of its own (port 4205, its own board file), a private copy of `browser.mjs` (ports 9407, 9408), Chromium and Zen at 1440, 750 and 390 px: `card-controls.mjs` (pencil beside the ID, the ID readable on hover, no trash, the pencil's target), `error-banner.mjs` (now presses Remove twice in the probe's details), and the new `details-remove.mjs` (two presses, the red look, Escape, a press elsewhere, focus that leaves, the wait, the parent's level, Back, a top-level ticket). `scenario.mjs` now removes TL-4 from its details; its comment step had a stale selector for the Add button, fixed so the run reaches the remove. Not checked in a browser: a real double-click and a held Enter (unit tests only).

Reviews in separate subagents (`mr-review`, `code-style`, `docs/WEB_STYLE.md`), six rounds:

- Round 1: `scenario.mjs` still pressed the card's trash (fixed); Remove enabled again on the removed ticket after a saved remove (fixed: stays disabled); Escape not through `escapeIsFree` (fixed); focus leaving the armed button (fixed: puts it back); a ticket opened during the remove (fixed: checks `openId`, with a test); focus lost after a refusal (fixed); cleanup in `finally` in `card-controls.mjs`, a loop of one, helpers taking the ticket ID, comments as sentences, an unused class, a double import (fixed). Kept: the hover red `#a40e26` as a literal, as `SmallButton` writes its other colours.
- Round 2: focus taken back from a field the user moved to (fixed: `focusIfLost`); a dead `relatedTarget` guard (removed); `renderBoard` takes an `Api`; comment wording.
- Round 3: a double-click removed the ticket (fixed: `event.detail > 1` is no press); `pressRemoveTwice` moved to `press-remove.ts`; `overlay-keys.ts` comments widened; `onTestFinished` cleanup.
- Round 4: holding Enter could arm and then remove (fixed). Not changed: a Firefox-on-macOS keyboard-then-mouse case where a blur may only re-arm the button (it fails safe).
- Round 5: the repeat rule blocked every held key (fixed: Enter only); the boundary test.
- Round 6: test names and the boundary case, and `ignoreRepeatedEnter` renamed. Test-only and a name, so no seventh round.

## TL-291

Fix: the board pane scrolls to blank. Commit "TL-291: the board pane does not scroll", on branch `tl291` from main (ce4251a).

Cause: TL-270 (5b36692) took `position: relative` off the card (`.ticket`) when the card's trash went. The card's comment word for screen readers (`.visually-hidden`, `position: absolute`) then took the board (`.board`, positioned, `overflow-x: auto`) as its containing block. A card with comments far down a list that scrolls stretched the board's scroll height, so from 1000 px up the board scrolled up and down, its columns' tops went out of sight and the space below them was blank.

Fix: the column's list (`ul` in `Column.svelte`), the box that scrolls the cards, is positioned. All hidden text in its rows (the card's comment word, and the gap's "Drop here" while a card is carried) now lies inside the list and scrolls with it. A row that fades out is clipped by the list too, as the cards are.

Test first: the new `board-pane-fill.mjs` (its own server on port 4212 and its own board file, 40 tickets with a comment each on a ticket with a long description and at the top level, most in Backlog) failed on ce4251a in Chromium and Zen at 2470, 1440 and 1000 px, with a ticket open and on the view of all tickets (board scroll height 2002 against 1216 at 2470 px), and passes 30 of 30 after the fix. At 999, 750 and 390 px the page scrolls as a whole and the lists do not scroll on their own, as before. Also rerun in both browsers with a private `browser.mjs` (ports 9419, 9420): `stacked-details.mjs`, `page-scroll-paging.mjs`, `drag-clipping.mjs`, `drag-scroll.mjs` and `column-end.mjs` pass. `npm run check` clean, `npm test` 1355 pass.

Reviews in separate subagents (`mr-review`, `code-style`, `docs/WEB_STYLE.md`):

- Round 1: no bug. The comment and the check's measure comment made full sentences (Web 6.2); `subTicketCount` renamed `cardsPerLevel`; a needless `parentElement` dropped; the 1000 px boundary added (Web 7.1), measured above the board's sideways scroll bar. Kept: the comment on `.board`'s `position: relative`, still true for the column's hidden count. The check now waits for the board, as Chromium sometimes measured before it showed.
- Round 2: no bug. The check's wait for the board now fails with a message after 10 s; the pause after it says what it waits for; the pane's top and bottom both come from its inside; `backlogCardCount` names the 25; a comment made a sentence; 999 px added, the stacked side of the boundary.
- Round 3: `mr-review` found nothing new. `code-style` nits in the check only: the Backlog comment says the rest are spread over all four columns, `placed` renamed `addCard`, and the server start fails after 10 s as in `header-buttons.mjs`. A comment, a name and a copied guard, so no fourth round.
