# M19: the page against the mockup, in Chromium and Zen (24/11/2026)

The record for item 16 of [the M19 ticket](../../server/issues/08-m19-ui.md).

## How it was checked

- **Board:** a fresh server filled with the approved mockup's content by
  [`mockup-board.mjs`](../checks/mockup-board.mjs): Kanban TL-2, "M19: level reads" TL-3 and its
  sub-tickets in the mockup's stages, with progress and comments. The plan asks for a copy of
  the live board with the mockup's content; a fresh board holds that content and nothing else,
  so the operator's board is never written to. One extra card, TL-8 in Done, comes from the
  numbering: the mockup leaves TL-8 out.
- **Browsers:** headless Chromium and headless Zen, at 1440×900 and 390×844, driven by
  [`shots.mjs`](../checks/shots.mjs).
- **The mockup:** its two pages need the mockup tool's runtime, which is not kept with them.
  [`mockup-runtime.js`](../checks/mockup-runtime.js) stands in for it: it runs each page's own
  script and fills its template once.
- The scripts that write ([`guard.mjs`](../checks/guard.mjs)) refuse the operator's board on
  port 4180, and `mockup-board.mjs` refuses a board that is not empty.

## Side by side

- [`side-desktop-chromium.png`](side-desktop-chromium.png): ours in Chromium, then the mockup.
- [`side-desktop-zen.png`](side-desktop-zen.png): ours in Zen, then the mockup.
- [`side-phone.png`](side-phone.png): ours in Chromium, ours in Zen, then the mockup.
- All tickets: `chromium-desktop-top.png`, `zen-desktop-top.png`, `chromium-phone-top.png`,
  `zen-phone-top.png`.
- The comments sidebar on a phone, open after a scroll (from the gate): `chromium-phone-sidebar.png`,
  `zen-phone-sidebar.png`. It covers the whole screen.
- The name editor on a phone (from the gate): `chromium-phone-name-editor.png`,
  `zen-phone-name-editor.png`. The Comments button stays at its top, and both dates show in full.
- The phone header (from the gate): `chromium-phone-header.png`, `zen-phone-header.png`, and
  without a progress bar `chromium-phone-header-nobar.png`, `zen-phone-header-nobar.png`. The
  Comments button is centred against the name and the bar.

The two browsers draw the page the same way.

## Differences from the mockup

Each one is fixed or agreed. "Plan" is [the M19 ticket](../../server/issues/08-m19-ui.md).

Fixed in item 16:

1. **The name showed a focus ring in Chromium** when the view opened. The name takes focus for
   a screen reader but is not a control, so it shows no ring.
2. **On a phone, a second "In progress" heading sat under the stage tabs.** The tab names the
   stage, so the column's own heading is kept for a screen reader only.
3. **On a phone, the details panel was grey**, where the mockup's top is white. It is white.

Agreed:

4. **The description shows in full on a desktop**, with no "Show all": the operator changed
   item 8 ("only fold when we need to"). It folds on a phone, as the mockup shows.
5. **No "Created" date:** the operator dropped it (decision in the plan's header; there is no
   such data).
6. **The header shows the open ticket's progress:** the operator added item 14a.
7. **An "Edit" button beside "Show all":** decision 3 (the keyboard way to edit).
8. **On a phone, "Show all" and "Edit" are bordered buttons with the hint under them**, where
   the mockup has a "Show all" link and no hint: item 9 gives the buttons the mockup's desktop
   style and puts the hint under them, and the same component serves both sizes.
9. **The meta line ("13 sub-tickets") shows on a phone**, where the mockup's phone has none:
   item 7 puts it under the name at every size.
10. **The columns are narrower, with smaller gaps, on a desktop:** item 6 sets the grid
    (`minmax(220px, 1fr)` and a 12px gap) so a narrow window keeps four readable columns.
11. **The ticket name and the column titles are bold in ours, regular in the stand-in's
    drawing.** The mockup sets no weight on them, which in a browser is bold; the stand-in
    runtime draws them regular. Not checked against the mockup tool itself.
12. **Counts differ:** "13 sub-tickets" counts TL-3's own sub-tickets as the page does; the
    mockup's "20" is its own made-up number. "Comments 4": the filled board has 4 comments,
    the mockup shows 3.

## Every action, in both browsers

| Check | Chromium | Zen |
|---|---|---|
| [`scenario.mjs`](../checks/scenario.mjs), on its own server: create, rename, move by keys, open, sub-ticket, dates, description, add and remove comments, remove a ticket; kept after a reload and a server restart | pass | pass |
| [`drag-and-live.mjs`](../checks/drag-and-live.mjs): a real-mouse drag from Backlog lands in To do | pass | pass |
| The same: a ticket made through the API shows on the open page | 62 ms | 60 ms |
| The same: an open description editor keeps what was typed through that change | pass | pass |
| [`card-controls.mjs`](../checks/card-controls.mjs): pencil and trash targets, hover, no carry, remove, selected outline | 12/12 | 12/12 |
| [`column-end.mjs`](../checks/column-end.mjs): "+ New ticket" never covers a card | 4/4 | 4/4 |
| [`sidebar-outside.mjs`](../checks/sidebar-outside.mjs): a press outside only closes the sidebar | 5/5 | 5/5 |

The event stream through `vite preview` was checked in R4: the heartbeats came through as sent.
