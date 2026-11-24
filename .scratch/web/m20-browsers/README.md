# M20: level reads in Chromium and Zen (24/11/2026)

The record for item 19 of [the M20 ticket](../../server/issues/07-m20-level-reads.md).

## How it was checked

- **Big board:** [`level-reads.mjs`](../checks/level-reads.mjs) starts its own server on a new file (port 4198) and fills it through the API: 5,000 top-level tickets in Backlog, and a ticket with 120 comments over it and its sub-ticket. It never touches the operator's board.
- **Every other check:** on the audit copy of the operator's board (port 4192), or on a server of its own (`scenario.mjs`). The scripts that write refuse port 4180 ([`guard.mjs`](../checks/guard.mjs)).
- **Browsers:** headless Chromium and headless Zen, at 1440×900 and 390×844.
- `scenario.mjs` reads the server's state through levels and comment pages now, not `GET /api/board`.
- `tab-drop.mjs` puts its probe card at the end of In progress (the column's count); before, it used the loaded cards less one, which is −1 on an empty column. The drop on a tab of a stage with more cards than are loaded is in `level-reads.mjs`.

## Results

| Check | Chromium | Zen |
|---|---|---|
| The top level opens with 50 cards in Backlog and the count 5,000 | 1,533 ms | 1,625 ms |
| A change from another client shows, with a column scrolled to its third page kept | 55 ms, 250 cards | 55 ms, 250 cards |
| Scrolling loads Backlog to its end, each card once, in order | 5,000 in 5.1 s | 5,000 in 5.2 s |
| A card dragged between two loaded cards lands there, and stays after a reload | pass | pass |
| On a phone, a card dropped on a stage tab goes to the true bottom | pass | pass |
| The sidebar loads all 120 comments when scrolled up | pass | pass |
| `GET /api/board` and `GET /api/comments` answer `400` (run again after item 16, f5744eb) | pass | pass |
| [`scenario.mjs`](../checks/scenario.mjs): create, rename, move by keys, open, sub-ticket, dates, description, add and remove comments, remove a ticket; kept after a reload and a server restart | pass | pass |
| [`drag-and-live.mjs`](../checks/drag-and-live.mjs): a real drag lands; a ticket made elsewhere shows; an open editor keeps its text | 3/3, 60 ms | 3/3 |
| A comment added elsewhere shows in the open sidebar (a one-off script on 4192) | 65 ms | 68 ms |
| [`tab-drop.mjs`](../checks/tab-drop.mjs) | 5/5 | 5/5 |
| [`card-controls.mjs`](../checks/card-controls.mjs) | 12/12 | 12/12 |
| [`column-end.mjs`](../checks/column-end.mjs) | 4/4 | 4/4 |
| [`sidebar-outside.mjs`](../checks/sidebar-outside.mjs) | 5/5 | 5/5 |

## Screenshots

`chromium-*.png` and `zen-*.png`: all tickets and TL-3 at 1440×900, the sidebar open at both sizes, and TL-3 on a phone. The audit copy holds the operator's board as it was copied, so the content is older than the live board. The two browsers draw the page the same way.
