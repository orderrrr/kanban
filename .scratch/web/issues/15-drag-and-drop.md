# TL-271 Better drag and drop placing

The operator asked on 01/12/2026 for better drag and drop, "specifically the moving stuff around when I drag into spots in between cards". This file has three parts: what is wrong with ours (measured), what four open-source projects do at a gap, and a plan of small test-first items.

Status: in progress. Plan approved by the operator on 01/12/2026 as written, items 1 to 9, with no flash after a drop.

Branch `tl271` from main eae0801, rebased onto main 32b1894, then onto ce4251a.

## 1. Ours today

### How it works

- `lift.ts` `pressToLift` turns a press into a carry after 5 px. `Board.svelte` keeps `carried` (the ticket, the pointer, the grab offset, the `target`).
- On every pointer move, `targetAt(x, y)` finds the column whose box holds the pointer and calls `landingIndex(y, middlesOf(column))`: the gap goes before the first card whose middle is below the **pointer**. `middlesOf` reads `getBoundingClientRect`, so it reads each card where it is drawn, glide included.
- `Column.svelte` builds `rows` (the cards with a gap row spliced in at `gap.index`) and draws them in one keyed `{#each}` with `animate:flip` (200 ms, `cubicOut`). The gap row is a `li` with `height: <card height>px` and a 1 px dashed border.
- The carried copy is a fixed `div` at the pointer minus the grab offset, tilted with sideways speed. On release it glides `left`/`top` to the live gap for 200 ms, then the move is saved and the row appears at once.
- V5 scrolls the list (or the page, where `pageScrolls`) near an edge, and finds the target again after each scroll.

### How it was watched

A server of its own on port 4207 with its own board file; a probe ticket with 20 sub-tickets in To do (every fifth one taller: a two-line name, dates and a progress bar, 101 px against 46 px) and In progress empty. Headless Chromium at 1440 x 900 through a private copy of `browser.mjs` on debugging ports 9411 and 9412. Two scripts (`observe.mjs`, `observe2.mjs`, kept in the agent's scratch folder, not committed) moved a real mouse in 2 px and 12 px steps and read, after each step, the gap's index and box, the carried copy's box, and how many rows were animating. Each scenario reset the cards' order through the API first.

### What is wrong (evidence)

1. **The gap trails the card by a whole slot going down, and depends on where the card was grabbed.** The decision uses the pointer, not the card the operator sees. Distance from the copy's middle to the gap's middle at the moment the gap moves:

   | Carry | Down | Up |
   |---|---|---|
   | short card grabbed 8 px below its top | 57 to 72 px | 27 to 40 px |
   | short card grabbed 6 px above its bottom | 25 to 40 px | (not run) |
   | tall card (101 px) grabbed 10 px below its top | 110 px | 31 px |
   | short card, quick 12 px steps | 56 to 75 px | 39 to 62 px |

   A slot is 56 px (46 px card and 10 px spacing). So a card grabbed near its top must be carried more than one whole card past the gap before the gap moves down; a tall card more than its own height. The screenshot after the slow sweep down shows the copy over the top half of Card 9 while the gap is still above Card 9, and Card 8 still gliding. Going up the gap moves sooner, so the same gap opens at different places for the two directions.

2. **The cards that move aside never finish gliding while the pointer moves.** Every pointer move gives `Column` a new `gap` object (`gapIn` returns a new one), so `rows` is a new array and Svelte's keyed `{#each}` reconciles. With `animate:flip`, Svelte measures every row before and after each reconcile, and `apply()` aborts any running animation and starts a new one from where the row is drawn now (svelte 5.57.3, `src/internal/client/dom/blocks/each.js` lines 468 to 480 and 652 to 658; `src/internal/client/dom/elements/transitions.js`, `animation()`, `apply()`). The same card after the gap passed it:

   - pointer still: the glide ends at +273 ms;
   - pointer moving 1 px a look (about every 33 ms): still 0.2 px off at +701 ms, its offset falling slowly (34.8, 20.8, 12.4, 7.3, 4.3, 2.6, 1.5, 0.9 px at about 67 ms steps).

   Each restart begins a new 200 ms ease-out from the current spot, so the glide becomes a long, slow tail. The count of rows animating grows through a sweep (2, 3, ... 9 in the quick sweep), so several cards drift at once. This is the "sluggish, rubbery" feel. V5 found the same cause for the edge scroll and fixed it there with `carriedGroup`; the pointer move path still has it.

3. **The hit test reads cards in mid-glide.** `middlesOf` uses `getBoundingClientRect`, which includes the flip transform. In the quick sweep the gap's own box was read at 181..229 while it was gliding to 222..270. With fault 2 the glides are long, so the hit test often reads positions the cards are only passing through. No back-and-forth was seen in any sweep (0 in each), so today this makes the decision late and uneven rather than flickering.

4. **Lifting shifts every card below by 2 px, and the save shifts them back.** The gap row's height is the card's height, and its 1 px border adds 2 px (gap box 166..214 for a card at 166..212). On every drop, 17 rows began a glide at the moment of the save (`J` in the notes); the 2 px difference is the likely cause (inference: the row heights were not compared at that moment).

5. **The 12 px gutter between columns is a dead zone.** With the pointer in the gutter both columns report no gap (`target` is null), so a drop there sends the card back. Crossing from To do to In progress closes To do's gap (13 rows glide up) and opens In progress's; crossing back reopens it (13 rows glide for about 290 ms). The gutter makes both happen even on a short sideways move.

6. **What works and stays.** No oscillation: because the gap is in the flow, a card that the gap passes moves away from the pointer by a whole slot, so a 1 px jitter at a middle line gave `2 3 3 3 ...` and never flipped back, also with tall over short and short over tall. An empty column opens the gap at its top wherever the pointer is in the column (the copy can be 700 px below it; every library below does the same for an empty list). Below the last card the gap goes last among the cards in sight; V5's scroll carries it further. The drop glide is clean: the copy reaches the gap in about 165 ms, the row appears in the same frame.

## 2. What four projects do at a gap

Read from each project's source at a fixed commit (by `gh api`), and from its own docs. Short links are `repo@sha:path#lines`. "Inference" marks a reading of the code that the source does not state.

| Project | Commit read | Licence |
|---|---|---|
| dnd-kit (`@dnd-kit/core` 6.3.1, sortable 10) | `clauderic/dnd-kit@e9215e8` (`master`); new `main` at `ccaf3d5` | MIT |
| SortableJS 1.15.7 | `SortableJS/Sortable@48b626b` | MIT |
| Pragmatic drag and drop (Atlassian) | `atlassian/pragmatic-drag-and-drop@2e0514a` | Apache-2.0 |
| svelte-dnd-action 0.9.81 | `isaacHagoel/svelte-dnd-action@063f2c5` | MIT |

### dnd-kit

- **At a gap:** it does not test gaps. A collision function picks one "over" item; the new index is `arrayMove(active, over)`, so moving down lands after the over item and moving up before it (`sortable/src/hooks/defaults.ts#L11-L16`). `closestCenter` compares the centre of the **dragged card's box** with each item's centre (`core/src/utilities/algorithms/closestCenter.ts#L10-L49`); `closestCorners` averages the four corner distances (`closestCorners.ts#L10-L37`). Its docs (dndkit.com, "Collision detection algorithms") recommend closest corners for a kanban board, as closest centre can return the whole column.
- **Rects at rest:** droppables are measured without transforms (`getTransformAgnosticClientRect`, `core/src/components/DndContext/defaults.ts#L20-L32`), so the hit test never reads a card in mid-glide and cannot feed back into itself.
- **Across columns:** the MultipleContainers story caches `lastOverId` and returns it when nothing is hit, and holds it for one frame after a card changes column, because the layout shift "can cause items to incorrectly shift positions" (`stories/2 - Presets/Sortable/MultipleContainers.tsx#L188-L257`, `#L297-L301`). Its `isBelowOverItem` compares the dragged box's top with the over item's bottom (`#L339-L352`).
- **The others:** each item gets a `transform` of the dragged card's height plus the spacing, with a 200 ms `transform` transition (`strategies/verticalListSorting.ts#L10-L93`, `hooks/useSortable.ts#L214-L243`). After the list changes, `useDerivedTransform` plays a FLIP glide (`hooks/utilities/useDerivedTransform.ts#L16-L56`). The new `main` cancels running transitions before it measures, so it never measures mid-flight (`packages/dom/src/sortable/sortable.ts#L271-L343`), and has a `@dnd-kit/svelte` package at 0.5.3.

### SortableJS

- **At a gap:** the target is the card under the pointer; the dragged DOM node takes its place when the pointer is in the target's swap zone (`swapThreshold`, default 1: the whole target; `src/Sortable.js#L361-L400`, `#L1877-L1883`). `_getSwapDirection` gives the hysteresis: after a swap it remembers `lastTarget`, `lastDirection` and how far the target moved, and swaps back only when the pointer enters the strip the target left (`#L1832-L1901`, `#L1250-L1320`). `invertSwap` moves the swap zones to the target's ends, "for the effect of sorting 'in between' items" (`README.md#L290-L337`). It also ignores a target while it animates, and all events for 30 ms after each insert (`#L1140-L1146`, `#L1299-L1300`).
- **Ends:** `_ghostIsLast` appends when the pointer is below the last child or 10 px outside the list (`#L1822-L1830`, `#L1188-L1219`); an empty list takes the card from `emptyInsertThreshold` (5 px) outside it (`#L224-L245`).
- **The others:** classic FLIP in `src/Animation.js`: capture every rect with any running transform subtracted, move the node, translate each child back, then transition to zero; a reversal mid-glide is shortened to the distance left (`#L9-L33`, `#L43-L175`).

### Pragmatic drag and drop

- **At a gap:** the element under the pointer is the target; `attachClosestEdge` gives the nearer of its top and bottom edges, a midline split (`packages/hitbox/src/attach-closest-edge.ts#L6-L52`); `getReorderDestinationIndex` turns target and edge into an index (`hitbox/src/get-reorder-destination-index.ts#L3-L39`). "Sticky" targets keep the last card and edge while the pointer crosses the space between cards (`documentation/constellation/05-core-package/03-drop-targets/index.mdx#L225-L290`).
- **The others do not move.** The board example draws a 2 px line in the middle of the gap (`examples/pieces/board/card.tsx#L228`); its design guidance says to use a background colour, not a line, for an empty list, and to flash the moved card for 700 ms after the drop (`constellation/08-design-guidelines/index.mdx#L347-L476`). A drop on the column below the last card appends; on an empty other column it inserts first (`examples/board.vr.ap.tsx#L357-L388`). The docs give no reason for not moving cards; inference: nothing moves, so the hit test needs no hysteresis.

### svelte-dnd-action

- **At a gap:** it tests the **centre of the dragged clone** (or the cursor, with `useCursorForDetection`, for large items over small targets; `src/pointerAction.js#L126-L132`, `README.md#L121`). The test runs on a timer no faster than the flip duration and at least 100 ms, because a faster one "can cause elements to jump back and forth", and only after a 10 px move (`pointerAction.js#L39-L40`, `#L122-L133`; `helpers/observer.js#L13-L14`, `#L46-L55`). `findWouldBeIndex` takes the index of the card holding the point unless the point is still outside the cached rect of where the shadow sat at that index (the hysteresis); in a space between cards it takes the nearest centre; a hidden clone of the last card decides "after the last" (`helpers/listUtil.js#L44-L112`). An empty zone gives index 0.
- **The others:** it splices a shadow item into the data, as our gap row does, and the app's `animate:flip` glides the cards (`README.md#L96-L109`). This is our model; the timer is how it keeps `animate:flip` from restarting on every move.

### Boards built on them

Planka and Focalboard use `react-beautiful-dnd` (Focalboard also `react-dnd`); Wekan uses `jquery-ui` (inference: jQuery UI Sortable). From each `package.json`: `plankanban/planka@2cf4238:client/package.json#L144`, `mattermost-community/focalboard@a84bbb6:webapp/package.json#L56-L61`, `wekan/wekan@94f3665:package.json#L70`.

### Side by side

| | dnd-kit | SortableJS | Pragmatic | svelte-dnd-action | ours |
|---|---|---|---|---|---|
| Tests | dragged card's box | pointer | pointer | dragged clone's centre | pointer |
| Reads cards | at rest (no transform) | at rest (transform subtracted) | as drawn | at rest | as drawn, mid-glide |
| Hysteresis | none in a list | the "shadow" strip | sticky targets | cached shadow rect, 10 px, 100 ms timer | the gap in the flow |
| Between columns | last target kept | nearest empty list within 5 px | sticky target | none | none: card goes back |
| Others during drag | transform, 200 ms | DOM move and FLIP | do not move; a line | shadow and `animate:flip` | gap row and `animate:flip`, restarted on every move |

## 3. Recommendation

**Keep our model and our code; copy four ideas.** Ours is svelte-dnd-action's model (a gap row in the data, `animate:flip`). Measured, it already has the hard part: no back-and-forth at any middle line, with any mix of heights, because the card the gap passes moves a whole slot away. Each fault in part 1 has a small, local cause. A library would not remove them for free:

- svelte-dnd-action has our model and our `animate:flip`, and hides the restart with a 100 ms timer, which makes the gap late on purpose.
- dnd-kit's Svelte package is at 0.5.3. Adopting it means moving every card by transforms, and rebuilding V5's scroll, the phone's page scroll, the tab drop and the group carry on its sensors.
- Pragmatic moves nothing during a drag. That is a different look (a line, not a gap), and the operator asked for the cards that move aside to move better, not to stop.

So no dependency. What follows copies ideas, not code: nothing is copied from any of the four, so no licence notice is needed (Apache-2.0 and MIT ask for one only with copied code). Each idea names where it comes from.

1. **Test the carried card, not the pointer** (dnd-kit's dragged box, svelte-dnd-action's clone centre). The gap moves down past the next card when the carried card's bottom passes that card's middle, and up past the card above when the carried card's top passes that card's middle (Pragmatic's midline split of `attachClosestEdge`, applied to the edge that leads). With the gap in the flow this needs no direction and has a built-in band of 10 px (the list's spacing): just after the gap moves down past card X, X's middle is 10 px above the carried card's top, so a 10 px move back is needed to undo it, whatever the two heights. The gap then moves after 10 px plus half the passed card's height (33 px past a short card) either way and from any grab point, against 25 to 110 px today.
2. **Read cards where they rest** (dnd-kit's transform-agnostic rects; SortableJS subtracts the running transform in `captureAnimationState`). Middles come from each row's box minus its flip translate, so a glide never changes a decision.
3. **Do not restart glides on pointer moves** (svelte-dnd-action's comment on why its timer is no faster than the flip; dnd-kit `main` cancels a running transition before it measures). `Column` gets new `rows` only when the gap's index or height changes, so a glide runs its 200 ms once.
4. **Keep a column while the pointer is between columns** (Pragmatic's sticky targets, dnd-kit's `lastOverId`). Inside the board, the column under the pointer, or else the nearest one by x, takes the card.

And one fault of our own: the gap row's border makes it 2 px taller than the card.

Not in the plan (the operator may want them later): Pragmatic's 700 ms flash on the moved card; a live-region message on drop (keyboard moves already keep focus); a line instead of a gap.

### Plan

Each item is test first: the test fails before the code. Each item gets its reviews and its own commit, as the project's way of working says. Files: `web/src/lib/board/lift.ts`, `lift.test.ts`, `Board.svelte`, `Board.svelte.test.ts`, `Column.svelte`, and a new check `.scratch/web/checks/drag-gaps.mjs`.

1. **Check first: `drag-gaps.mjs`** (new browser check, from `observe.mjs` and `observe2.mjs`; its own server and board file, private debugging ports). At 1440 px, with 20 cards (every fifth tall) and an empty column, it asserts: (a) at each gap change, the carried card's middle is within 40 px of the gap's middle, down and up, for a top grab, a bottom grab and a tall card; (b) no back-and-forth in slow and quick sweeps; (c) a card the gap passes ends its glide within 300 ms while the pointer keeps moving; (d) lifting moves no card below; (e) the pointer in the gutter between two columns keeps a gap. On main eae0801, (a), (c), (d) and (e) fail and (b) passes.
2. **Test, then the gap row's border inside its height** (`Column.svelte`: `.gap { box-sizing: border-box; }`). The test is `drag-gaps.mjs` (d); the 17-row glide at the save also goes.
3. **Test, then `restingMiddle(box, transform)`** in `lift.ts`: a row's vertical middle without the translate of its running glide (`transform` as `getComputedStyle` gives it: `none`, `matrix(...)` or `matrix3d(...)`). Unit tests for each form.
4. **Test, then `middlesOf` reads resting middles** (uses item 3, still through `seenMiddle`). Board test: with a row's transform set as if mid-glide, the card lands by where the row rests.
5. **Test, then `nextGap(carried, middles, gap)`** in `lift.ts`: from the gap's index and the carried card's `{ top, bottom }`, it moves the gap down while the bottom is below the next middle, else up while the top is above the middle before it. Unit tests: moves down at the bottom edge, up at the top edge, stays inside the 10 px band, moves several places in one step (a quick move or a scroll), stops at 0 and at the end, and with `-Infinity` and `Infinity` middles (rows out of sight) never lands among hidden rows.
6. **Test, then `targetAt` uses the carried card's box** (`Board.svelte`). The box is the pointer minus the grab offset, with the lifted height. In the column that holds the gap, `nextGap` from the current index; in a column just entered, `landingIndex` of the carried card's middle. Board tests: the same carried position lands in the same place whether the card was grabbed at its top or its bottom; the gap moves down once the card's bottom passes the next middle. V5's "lands the card where the scroll brought it" still passes.
7. **Test, then a stable gap for `Column`.** `Board.svelte` derives the gap's index and height as plain values, so `Column`'s `rows` changes only when they change. Tests: `drag-gaps.mjs` (c), and a Board test that a move within one slot keeps the list's row elements.
8. **Test, then `columnAt(x, columns)`** in `lift.ts`: the column whose box holds `x`, or else the nearest by horizontal distance; null outside the board. Unit tests: inside, in a gutter (nearer side), at the board's edges. Then `targetAt` uses it; Board test: a drop with the pointer in the gutter lands in the nearer column, not back.
9. **Close:** `drag-gaps.mjs` passes in Chromium and Zen at 1440 px, and at 750 px and 390 px where the page scrolls; `drag-scroll.mjs`, `drag-clipping.mjs`, `drag-and-live.mjs`, `tab-drop.mjs` and `card-controls.mjs` still pass; `npm run check` and `npm test` pass. Keyboard moves do not change. The record goes on TL-271 and at the end of this file.

Order: 1 first (the evidence), then 2, then 3 to 7 (each needs the one before), then 8 and 9.

For the operator before code: approve the plan, and say whether the 700 ms flash after a drop (Pragmatic) is wanted.

## Record

Runs use the agent's own server on port 4207 with its own board file, and a private copy of `browser.mjs` on debugging ports 9411 and 9412. The committed checks keep the shared ports.

### 1. drag-gaps check

Commit "TL-271.1: drag-gaps check". Two changes from the plan's wording, both decided without asking: (a) asserts the stricter rule items 5 and 6 build (the carried card's leading edge passes the passed card's middle, within 5 px), not "within 40 px of the gap's middle"; and the check runs at 1440, 750 and 390 px, as item 9 asks, not at 1440 px only. On main 32b1894 in Chromium, (a), (c), (d) and (e) fail at every width and (b) passes, as the plan expected. The numbers before any fix (leading edge past the middle at each gap change): a short card grabbed near its top, 38 to 40 px going down and 8 to 9 px going up; grabbed near its bottom, 6 to 8 px down and 40 to 42 px up; a tall card, 91 px down (73 px at 390 px) and 11 px up. The passed card still glides after 1000 ms while the pointer moves. Lifting moves 18 cards by 2 px. In the space between columns no gap is open and the card goes back.

Reviews in separate subagents, round 1:

- `mr-review`: (1) (c) could pass with no glide at all. Fixed: it fails unless the first look after the jump shows the gap past the card and the card gliding. (2) The 300 ms limit was read in Node's time, rounded up by a look. Fixed: it reads the page's own time (`performance.now()`) from that first look; the limit stays 300 ms (a glide is 200 ms). (3) The jitter sat on the pointer's line, not the carried card's edge. Fixed: it jitters where the carried card's bottom meets a card's middle. (4) The plan's wording differs. Recorded above. (5) The header promised screenshots. Fixed. (6) The tall cards' dates were fixed and would turn overdue. Now relative to today. Deferred, older than this item: the shared debugging ports of `browser.mjs`.
- `code-style`: (1) the jitter, as `mr-review` (3). (2) "No gap" was `-1`; now `null`, and a part that finds no gap stops with ERROR. (3) The quick sweep now needs a change both ways. (4) The check exits 1 on any FAIL or ERROR, as the newer checks do. (5) `lift` read the page twice; rows now carry `left`. (6) A comment said "says whether" of a list; fixed. (7) `copy` renamed `carried`. (8) `cards` is a `const` beside `made`. (9) The dense start of (c) is split into named steps. (10) Each part is its own function.
- `docs/WEB_STYLE.md`: Web 6.1, the one-letter `r`, `x` and `y` are gone (`rect` dropped, `pointerX`, `pointerY`); Web 6.2, the parts' comments are sentences, and the fault comment is true; Web 1.4, the unused `left`, as above; Web 2.2, the grab is `{ from, by }`, not a signed number.

The fixed check, run on item 2's build in Chromium: as before, except (d), which item 2 fixes.

Round 2 (commit "TL-271.1: drag-gaps check, review round 2"):

- `mr-review`: (1) `backAndForth` missed a return on the first pair of changes. Fixed: a sweep goes one way, so any change against its way counts. (2) A change that closed the gap was skipped. Now a fault ("the gap closed"). (3) An unrounded shift in a detail. Rounded.
- `code-style`: (1) as `mr-review` (2). (2) The page's matrix reading copies `glideDown` in `lift.ts`; a comment says to change both. (3) (c) had two exits; now one `check`, with the cause named ("the gap did not pass the card", "the card did not glide", "still gliding after 1000 ms"). (4) The 1 px early bound is named, `edgeEarlyMax`, with its reason. (5) (d) says "moves no other card", as it compares every card. (6) The sweep's loop counts steps.
- `docs/WEB_STYLE.md`: Web 4.3, the tall cards' dates are local dates, not `toISOString()` of now. Web 6.1, `lift` gives `{ pointerX, pointerY }`, held as `pressed`. Web 4.4, the clean-up swallows only a 404 and reports any other failure. Web 2.2, a check with no detail passes `null`, not `''`.

Run again on item 2's build at 1440 px in Chromium: (a), (c) and (e) fail as before, (b) and (d) pass.

Round 3 (commit "TL-271.1: drag-gaps check, review round 3"): all three found that the page's matrix reading no longer matched `glideDown` after item 3's round 2 (it lacked the guard and `?? 0`). It is now the same code, named `glideDown`. `code-style`: `backAndForth` skipped a gap that closed or opened again; now counted as going back. `code-style` and `docs/WEB_STYLE.md` (Web 2.2): (c) kept two nullable values that had to agree; now one `outcome`, a failure or a time.

Round 4: `mr-review` and `docs/WEB_STYLE.md`, no findings. `code-style`: `look()` read each row's computed transform twice; now once (commit "TL-271.1: drag-gaps check, review round 4").

### 2. The gap's border inside its height

Commit "TL-271.2: the gap as tall as the card". `.gap` in `Column.svelte` takes `box-sizing: border-box`, so its 1 px border is inside the carried card's height. Test first: `drag-gaps.mjs` (d) failed before (18 cards moved by 2 px) and passes after at 1440, 750 and 390 px in Chromium.

Reviews: `code-style` and `docs/WEB_STYLE.md`, no findings. `mr-review`: the commit message says nothing below moves "when it is dropped and saved", but nothing measured the save. Item 9 measures it.

### 3. restingMiddle

Commit "TL-271.3: restingMiddle". `restingMiddle(box, transform)` in `lift.ts` gives a row's middle without the up and down part of its running glide, from `none`, a `matrix(...)` or a `matrix3d(...)`. Test first: its three tests in `lift.test.ts` failed before the function (not exported) and pass after.

Round 2 (commit "TL-271.3: glideDown, review round 2"):

- `code-style`: (1) `restingMiddle` and `seenMiddle` both worked out a middle, and item 4 could not pass one to the other. Fixed: the function is now `glideDown(transform)`, the offset down alone; `middlesOf` takes it from the drawn top and hands `seenMiddle` the resting box. (2) A test that a sideways glide leaves the offset 0. Added.
- `docs/WEB_STYLE.md`: (1) Web 7.1 and 4.5, a transform it cannot read (`''`, as jsdom gives, or `translateY(...)`) gave `NaN`, which would land a card last. Now a guard clause gives 0, with a test. (2) Web 6.2, the comment named a use not yet made. It now says what the offset is for.
- `mr-review`: no findings.

Round 3: `docs/WEB_STYLE.md` (Web 7.1) and `code-style`: the `?? 0` path had no test. `glideDown('matrix(1, 0)')` is 0 now, tested (commit "TL-271.3: glideDown, review round 3"). `mr-review`: no findings.

Round 4: no findings from any of the three.

`npm run check` found that the committed `glideDown` read a possibly missing array value; commit "TL-271.3: glideDown passes the type check" gives 0 for it.

### 4. middlesOf reads resting middles

Commit "TL-271.4: middlesOf reads where cards rest". `middlesOf` takes each row's glide (`glideDown` of its computed transform) off its drawn top and hands `seenMiddle` that resting box. Test first, in `Board.svelte.test.ts`: "lands a card by where the cards rest, not where a glide draws them" (Wide 2 rests at 100 to 200, drawn 100 px lower; a card carried to 200 lands after it, at 2) failed before (it landed at 1) and passes after. The test layout `useScrollingLayout` moved up a level, beside `useLayout`, and draws a row lower by its inline matrix. `npm run check` (0 errors, 0 warnings) and the board tests (342) pass.

Round 1:

- `mr-review`: a row leaving its list (Svelte makes it inert, `position: absolute`, and holds it with an inline translate) would now be read at a made-up resting place. Fixed: `middlesOf` leaves out inert rows. Test first: "lands a card as if a card leaving its list were not there" failed before (it landed at 2) and passes after.
- `code-style`: the test layout's `drawnLower` reads the matrix itself; its comment now says why (so a test never depends on the code it checks).
- `docs/WEB_STYLE.md`: no findings.

Commit "TL-271.4: middlesOf, review round 1". The board tests (350) and `npm run check` pass.

Round 2: `docs/WEB_STYLE.md` and `code-style` on the commit, no findings. `mr-review` and `code-style`: item 6 later moved the carried card's middle off the test's line, so the inert test passed with or without the filter. Fixed in item 6's round: it carries to 300, where it fails without the filter (lands at 2) and passes with it.

### 5. nextGap

Commit "TL-271.5: nextGap". `nextGap(carried, middles, gap)` in `lift.ts` moves the gap down while the carried card's bottom is below the next resting middle, or else up while its top is above the one before. Test first: its seven tests in `lift.test.ts` (stays between, down at the bottom edge, up at the top edge, several places in one step, the 10 px band after a move, stops at the top and the end, never among rows out of sight) failed before the function and pass after. `npm run check` passes.

Round 1:

- `mr-review`: (1) a gap past the end (a card taken away by another client during the carry) never moved, as the first middle above was missing. Fixed: it starts from the end. Test first: "moves from the end when the cards are fewer than its place" failed before (gave 3) and passes. (2) The comment said rows out of sight are never passed, but a gap scrolled out among them moves out past them, rightly. The comment now says so, and the test covers it.
- `code-style` and `docs/WEB_STYLE.md`: no findings.

Commit "TL-271.5: nextGap, review round 1".

Round 2: `mr-review` and `docs/WEB_STYLE.md`, no findings. `code-style`: the comment and the test named only a card taken away as the reason for a gap past the end; the common one is the lift of a group. Both now name it. The test of rows out of sight held two behaviours; now two tests.

### 6. targetAt uses the carried card's box

Commit "TL-271.6: land by the carried card, not the pointer". `targetAt` takes the carry (its group, the grab offset and height, and its target so far). The carried card's box is the pointer less the grab offset, with the lifted height. In the column that holds the gap, `nextGap` moves it from where it is; in a column just entered, `landingIndex` of the carried card's middle opens it. Tests first, in `Board.svelte.test.ts`: "lands a card by where it is carried, wherever it was grabbed" (grabbed at its top and at its bottom, carried to the same place, both land at 2) failed for the top grab before; "moves the gap by the carried card's leading edge against the next card's middle" (stays at 1 while the bottom is short of the middle, 2 once past) failed for the second case before. Both pass after. Two older tests changed their numbers, not their point: "lands a card by where the cards rest" now carries to 300 (the carried card's middle, not the pointer, decides), and V5's "lands the card where the scroll brought it" lands at 20, not 21, as the carried card is 50 px above the pointer there; it still lands one row later than before the scroll. The board tests (354) and `npm run check` pass. `drag-gaps.mjs` at 1440 px in Chromium: (a) passes for every grab and the tall card, with (b) and (d); (c) and (e) still fail, for items 7 and 8.

Round 1 (commit "TL-271.6: targetAt, review round 1"):

- `mr-review` and `code-style`: (1) item 4's inert test no longer proved its claim (above). Fixed. (2) `carryGrabbed` copied `hold`. Now one `press(name, pressY, moves)` lets the board draw after each move; `hold`, `carryGrabbed` and item 7's test use it.
- `code-style`: (3) a target's index meant two things at the lift: `placeOf` counts a group's carried cards above the grabbed one. The move that lifts it corrects the gap with `nextGap` before the board is drawn, so no wrong place shows or lands; a comment there says so. (4) The three-part condition in the ternary. Fixed in item 8 by `gapIndexIn`. (5) and `docs/WEB_STYLE.md` (Web 7.1): the leading-edge test's "stays" case was 5 px short of the line. Now on it (bottom 250 against middle 250).
- `docs/WEB_STYLE.md` and `mr-review`: `targetAt`'s comment began with a fragment. Now "Gives where the carried cards in `carry` would land".

The board tests (360) and `npm run check` pass.

Round 2: `mr-review`: (nit) `hold` presses 150 px down, below the 100 px card of the scrolling test layout. Not taken: `hold` serves both test layouts (`useLayout` draws a card at 100 to 300, `useScrollingLayout` at 0 to 100), so no one press point is inside both, and each test's comment now states the offset it relies on. `code-style`: (nit) item 7's test moved the pointer by hand; a `moveTo` helper now serves it and `press`. `docs/WEB_STYLE.md` (Web 6.2): `carryGrabbed`'s comment was a fragment. Fixed.

### 7. A stable gap for Column

Commit "TL-271.7: glides run once". The plan said `Board.svelte` would derive the gap's index and height as plain values. Done at the source instead, as V5 did with `carriedGroup`: a move that keeps the same target keeps the same target object, and `gapIn` reads `carriedTarget` and `carriedLifted`, two deriveds that change only when the target or the lift does. So the template asks a column for its gap again only when the gap moves, and `Column` gets no new `rows`. Test first, in `Board.svelte.test.ts`: "does not start the cards' glides afresh on a move that keeps the gap where it is" (Svelte measures every row of a list, the gap among them, when it reconciles an animated list; nothing else measures the gap) failed before (the gap was measured on a 1 px move) and passes after. The board tests (355) and `npm run check` pass. `drag-gaps.mjs` (c) at 1440 px in Chromium: the passed card's glide ends after 214 ms while the pointer moves, against still gliding after 1000 ms before.

Round 1: `mr-review`: no findings. `code-style`: every caller of `targetAt` had to keep the same target object itself, in two forms; a third caller could bring back the restarts unseen. Fixed: `targetAt` keeps it (it gives the carry's own target while the place is the same) and `findTarget` finds a new one; `scrollAtEdges` compares by identity. `docs/WEB_STYLE.md` (Web 6.2): the comment on `carriedTarget` began with a fragment. Fixed.

### 8. columnAt

Commit "TL-271.8: the nearer column takes a card between two". `columnAt(x, boxes)` in `lift.ts` gives the column under `x`, or in the space between two the nearer one (the left one when halfway), or none beyond the first and last. `targetAt` uses it over the columns shown, then checks the height against the chosen column, and names the held gap with a small `gapIndexIn(column, target)`, which also takes the three-part condition out of the ternary (a `code-style` nit from item 6's round). Tests first: the three `columnAt` tests in `lift.test.ts` and the Board test "lands a card dropped in the space between two columns in the nearer one" failed before and pass after. The board tests (359) and `npm run check` pass.

`drag-gaps.mjs` in Chromium on this build: every part passes at 1440, 750 and 390 px (34 of 34). The passed card's glide ends after 198 to 200 ms.

Round 1: `mr-review`: (nit) the chosen column was measured twice. `code-style`: the same; `board?.` inside a closure that the guard had already settled (now `root`); `shown` meant something else elsewhere (now `areas`); `gapIndexIn`'s tab case (its comment now says it holds no index over a tab). `code-style` and `docs/WEB_STYLE.md`: `columnAt`'s and `gapIndexIn`'s comments ended or began with fragments; `nearestDistance` became `distanceNearest` (Web 6.1). Not raised by Web 6.1: `x` and `y` stay, as the module's names for pointer coordinates.

Commit "TL-271.7, TL-271.8: review round 1" holds the fixes for items 5 (round 2), 6 (round 2), 7 and 8 (round 1); they touch the same lines of `Board.svelte`. The board tests (361) and `npm run check` pass. `drag-gaps.mjs` in Zen on item 8's build: 34 of 34, glides 200 to 236 ms.

Round 2 of items 5 to 8, on that commit: `mr-review` and `docs/WEB_STYLE.md` (Web 6.2): the comment on the new `Carry` type was a fragment and named only `targetAt`. Fixed. `code-style` (Style 2.5): `Carry` now sits above its first user, and `sameTarget`, whose only caller is now `targetAt`, sits after `targetAt`'s other helpers. `mr-review`, deferred and older: `placeOf`'s comment was a fragment too; fixed while there. Commit "TL-271.7, TL-271.8: review round 2".

Round 3, all three in one subagent: the `Carry` comment was still not a sentence. Now "A `Carry` is what `targetAt` and `findTarget` need of a carry: ..." (commit "TL-271.7, TL-271.8: review round 3"). Nothing else.

### 9. Close

Rebased onto main ce4251a (TL-270, which took the trash off cards and changed `card-controls.mjs`); the rebase was clean. Commit "TL-271.9: close" adds three lines under "Changed" in `web/CHANGELOG.md`. `npm run check` (0 errors, 0 warnings, 512 files) and `npm test` (1380 tests, 59 files) pass. The item 7 and 8 round 3 fix (one comment) is checked in the gate's first round.

Browser checks on the rebased build, own server on 4207, private copies of the checks on ports 9411 and 9412, a parent ticket TL-301 for the checks that need one:

| Check | Chromium | Zen |
|---|---|---|
| `drag-gaps.mjs` (1440, 750, 390 px) | 34 of 34 | 34 of 34 |
| `drag-scroll.mjs` (1440, 750, 390 px) | 10 of 10 | 9 of 10, see the gate |
| `drag-clipping.mjs` | 8 of 8 | 8 of 8 |
| `drag-and-live.mjs` | 3 of 3 | 3 of 3 |
| `tab-drop.mjs` (390 px) | 5 of 5 | 5 of 5 |
| `card-controls.mjs` | 10 of 10 | 10 of 10 |

`drag-and-live.mjs` first failed in Chromium at its second part, as the parent had no description to edit; with one set it passes in both. The passed card's glide while the pointer moves: Chromium 197 to 205 ms, Zen 225 to 237 ms (before the fix, still gliding after 1000 ms). Measures at a load average of 30 to 60 on the machine.

## Gate

### Round 1

Three passes in separate subagents over `git diff main...tl271`.

- `mr-review`: (1) Should fix: a column just entered opened the gap by the carried card's middle, but `nextGap` keeps a gap by its edges, so for about half of each slot the gap opened one place low and jumped up on the next move. Fixed: it opens by the carried card's top (after every middle the top has passed), where `nextGap` keeps it. Test first: "lands a card by where it is carried, wherever it was grabbed" now expects 1 (it failed, giving 2) and a new test, "opens the gap in a column just entered where the next move keeps it", enters and moves 1 px. (2) The close table left Zen's `drag-scroll.mjs` blank, and the header named the old base. Fixed here and below. (3) The check's `glideDown` copy differed from `lift.ts` (`matrix3d`); now the same, see below. (4) Item 2's claim about the save was not measured. Measured now in Chromium with a one-off script: after a drop, 5 rows glide at the save on main and none on this branch.
- `code-style`: (1) `targetAt`'s comment described `findTarget`'s rule. Moved to `findTarget`. (2) `others`, `top` and `box` were declared before two early returns. Now just above their use. (3) `columnAt`'s guard joined four parts. Now two guards.
- `docs/WEB_STYLE.md`: (1) Web 1.4, `glideDown` read `matrix3d`, which nothing in the app makes (`animate:flip` is 2D). Now 2D only; a `matrix3d` counts as a transform it cannot read, tested. The check's copy matches. (2) Web 6.1, `slowStep` and `emptyColumn` in the check are `stepSlow` and `columnEmpty`. (3) Web 6.2, the check's widths line is a sentence.

Commit "TL-271 gate round 1". The board tests (376) and `npm run check` pass.

### Round 2

- `mr-review`: (1) the close table pointed Zen's `drag-scroll.mjs` to the gate with nothing there. Recorded under "Zen's edge scroll" below. (2) The browser checks and the full `npm test` had not run again after round 1. Run again on round 1's build: `drag-gaps.mjs` 34 of 34 in Chromium and in Zen, `npm test` 1380 of 1380. (3) Web 6.1 names, as below.
- `code-style`: three Board test comments still gave the middle rule after round 1, and two tests passed on a tie (the carried card's top exactly on a middle). The two now carry to 320 (top 170, clear of the middle at 150), and the comments give the top.
- `docs/WEB_STYLE.md` (Web 6.1, qualifiers last): in the check `quickDown`, `quickUp`, `carriedHeight`, `passedRow`, `passedIndex` and `betweenX` are now `downQuick`, `upQuick`, `heightCarried`, `rowPassed`, `indexPassed` and `xBetween`. In `Board.svelte`, `carriedTarget` and `carriedLifted` are `targetCarried` and `liftedCarried`, and main's `carriedGroup` became `groupCarried` with them, so the three stay alike; the test's `carriedTop` is `topCarried`.

Commit "TL-271 gate round 2". The board tests (376) and `npm run check` pass.

### Zen's edge scroll

`drag-scroll.mjs`'s first part (the To do list scrolls at about 960 px a second, 8 px from its edge) passes in Chromium (923 px a second) but reads lower in Zen on this branch than on main. A second server on port 4208 served main ce4251a's build from a git worktree, with its own board file, to compare in turns. The machine's load average ran from 6 to 180 through the evening, and some Zen runs hung and were stopped.

| Load | This branch | main |
|---|---|---|
| 7 to 8 | 792, 793 | 901 |
| 14 to 21 | 735 | 898 |
| 30 to 60 | 627, 848, 413, 156, 0 | 838, 1055, 893 |

At low load this branch reads about 12% slower in Zen, under the check's floor of 800 px a second, so the check's first part fails in Zen. The first guess was the read of every row's computed transform each frame (`middlesOf` through `glideDown`). A third server on port 4209 served this branch with that read taken out, in turns with the other two: branch 417 and 624, without the read 204 and 531, main 816 and 929 (load 24 to 84). So the read is probably not the cause, and the cause is not found. The machine's load made cleaner runs impossible. The other nine parts of `drag-scroll.mjs` pass in Zen, and every other check passes in both browsers. This is open for the operator: accept and record it, or look for the cause in a follow-up on a quiet machine before landing.

#### TL-298: measured again on a quiet machine (02/12/2026)

The operator landed TL-271 and ticketed this as TL-298. Two detached worktrees, built with `zig build -Doptimize=ReleaseSafe` and `npm run build`: main before TL-271 (ce4251a) on port 4214 and main after it (e4ffc55, which holds TL-271 at f4f4623) on port 4215, each with its own board file. Headless Zen through a private copy of `browser.mjs` on debugging ports 9421 and 9422. `drag-scroll.mjs` ran in Zen against each in turns, 7 runs each. The load average (1 minute) was read before each run, and a run waited while it was over 10.

| Run | Load | Before TL-271 (px a second) | Load | After TL-271 (px a second) |
|---|---|---|---|---|
| 1 | 9.3 | 954 | 8.1 | 951 |
| 2 | 6.0 | 900 | 5.2 | 954 |
| 3 | 5.6 | 902 | 5.1 | 1007 |
| 4 | 4.0 | 954 | 3.5 | 1000 |
| 5 | 6.3 | 1007 | 4.6 | 950 |
| 6 | 3.7 | 844 | 3.2 | 1007 |
| 7 | 3.1 | 1004 | 2.9 | 897 |
| Mean | | 938 | | 967 |

Every run passed all ten parts of the check, on both builds. The readings fall in steps of about 50 px a second (844, 897 to 902, 950 to 954, 1000 to 1007): the check reads the scroll over one 300 ms window, so one frame more or less in that window moves the rate by a step. After TL-271 is not slower than before it; its mean is 3% higher, within one step. So the 12% read during TL-271's gate (792 and 793 against 901) was the machine's load, not the change. No cause to find and no code change. TL-298 closed.

Note for a later comparison: TL-271's branch started from bbb168e, not ce4251a, so ce4251a to e4ffc55 also holds TL-272 (rows out of sight not drawn), TL-291 and TL-267. As main after TL-271 is not slower, this does not change the result.

### Round 3

- `code-style`: (1) the inert test still told its two cases apart only at a tie (its top, 150, on Wide 2's resting middle). It now carries to 320 (top 170): counted, the leaving card would land it at 2; left out, it lands at 1. (2) Web 6.1 again in the check: `grabOffset` and `lineY` are `offsetGrab` and `yLine`.
- `docs/WEB_STYLE.md`: no findings.

Commit "TL-271 gate round 3".
- `mr-review` (run on round 2's commit, reported late under the machine's load): (1) the same inert-test tie, fixed above. (2) V5's edge-scroll test comment still gave the middle rule's numbers ("it would land at 19"). By the top rule it lands at 18 before the scroll, and the 180 px scroll brings two rows up past its bottom, to 20; the expected 20 was right. Comment fixed (commit "TL-271 gate round 3, a comment"). (3) Zen's edge scroll: this branch's readings at low load (792, 793) are under the check's floor of 800 px a second, so `drag-scroll.mjs` fails its first part in Zen even at low load, against 901 on main. Open for the operator; see "Zen's edge scroll".

### Round 4

On "TL-271 gate round 3": `code-style` and `docs/WEB_STYLE.md`, no findings. (`code-style` noted, outside this change, that the check's `pointerX` and `pointerY` put the axis last while `xBetween` and `yLine` put it first.)
`mr-review` on round 3's commit: (1) the test "opens the gap in a column just entered where the next move keeps it" checked only the drop, which lands at 1 under either opening rule, so it could not fail. It now reads the gap's place among To do's rows after entering and again after a 1 px move. With the old middle rule put back it fails (the gap opens at 2); with the top rule it passes. (2) Zen's edge scroll still has no decision on record: see "Zen's edge scroll" and the report. (3) Round 3's `mr-review` result was missing from the record; it is the late report above.

Commit "TL-271 gate round 4". The board tests (376) pass.

### Round 5

On "TL-271 gate round 4": `docs/WEB_STYLE.md`, no findings. `mr-review` (pass) and `code-style`, one nit each, the same: two tests found the gap row with the same expression. Now one `gapPlace()` helper beside `toDoList()`, whose comment says it gives -1 when To do has no gap. Commit "TL-271 gate round 5". `npm run check` and the Board tests (60) pass.

### Round 6

On "TL-271 gate round 5": `mr-review`, no findings (pass). `docs/WEB_STYLE.md` (Web 6.2): the helper's comment had no verb; now "Gives ...". `code-style` (Style 4.3, absent is not a magic value): `gapPlace()` gave -1 for no gap, and the glide test indexed rows with it. It now gives null, and the test checks for null before it reads the row. Commit "TL-271 gate round 6". `npm run check` and the Board tests (60) pass.

### Round 7

On "TL-271 gate round 6": `mr-review` (pass), `code-style` and `docs/WEB_STYLE.md`, no findings. The review rounds end here. The gate waits on one operator decision, Zen's edge scroll (above), before it passes.
