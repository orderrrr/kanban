# web: milestones

The MVP0 ticket board front end, built first with no backend; see [BRIEF.md](BRIEF.md).

## Decisions (with the user, 03/11/2026)

- **Model:** tickets move as a whole between To do, In progress and Done; scheduled by ticket start and due dates; tasks are a checklist (title, done). No users.
- **Stack:** SvelteKit 3, adapter-static, Svelte 5, TypeScript, Vite 8, latest stable versions pinned exactly.
- **Data:** one `api.ts` over `types.ts` (the API contract); in memory plus `localStorage`, seeded, until the Zig `api` exists; since M18 the page uses the server, and the fake stays for tests.
- **Tests:** Vitest and `@testing-library/svelte`; no browser tests yet.
- **Review:** the milestone gate for web runs `mr-review` and a [`docs/WEB_STYLE.md`](../docs/WEB_STYLE.md) pass in separate subagents, with `npm run check` and `npm test` passing.
- **Look:** neutral, no branding.
- **Drag and drop:** tickets to any column and position; tasks reordered within their ticket. Order within a column is the user's manual order (03/11/2026).

## Open, settled in the milestone named

- None left open. Settled in M0 and changed since (see `src/lib/types.ts` and `src/lib/api.ts`): dates optional, both or neither; Done is never overdue. The limits now in force:
  - Ticket IDs: generated only, `TL-` and 1 to 8 digits, never reused (M12; before, typed `DEV-` IDs too).
  - Tickets: 1,000,000 on the board, with no limit on one level (M20); nesting 32 levels deep (M6; tasks are gone).
  - Text, counted in characters after trimming: names 32, descriptions 4000 (M9), comments 2000 (M11); 10,000,000 comments on the board and 10,000 on one ticket itself (M20).
  - Search: a query of 3 to 100 characters after trimming (over 100 is `too_long`), at most 50 results, snippets of 160 characters (M22a); at most 100,000 rows of the index read, with `capped` when a search stops there (M22a.27), or after 5 s (M22a.28).

## Milestones

| # | Milestone | Done when |
|---|---|---|
| M0 | **Contract and fake data.** `types.ts` (Ticket, Task, Column), the `api.ts` function signatures, synthetic seed tickets covering every case (each column, overdue, no tasks, all done, at the limits). | Reviewed with the user. |
| M1 | **Skeleton.** SvelteKit 3 project in `web/` with adapter-static, TypeScript, pinned versions and lockfile, `npm run check`, Vitest with one test; `docs/WEB_STYLE.md`. | `npm run build` writes `build/`; `npm run check` and `npm test` pass. |
| M2 | **Fake API.** `api.ts` in memory, saved to `localStorage`, seeded on first run; limits enforced with named errors. | Every function is tested, including limits and reload. |
| M3 | **Board.** `Board`, `Column`, `TicketCard`, `Checklist`, `TaskItem`, `DateRange` showing the seed tickets: dates, overdue, progress. | Component tests cover each case in the seed data. |
| M4 | **Editing.** Create a ticket; edit name and dates; drag tickets to any column and position; add, tick, rename, remove and drag to reorder tasks. | Each action is tested and survives a reload. |
| M5 | **Design pass.** A neutral, readable look; keyboard use; works at phone width. | The user is happy with it. |
| M6 | **Sub-tickets.** Tasks go; tickets nest to any depth, each with a typed or generated ID (typed ones removed in M12); one board at every level. | Tested, gate passed, and the user is happy with it. |
| M7 | **Motion.** Short transitions for every change: lists glide, things fade and fold in and out, lift and drop, hover controls, views. Reduced motion respected. | The user is happy with it. |
| M8 | **Select several.** Draw a box on empty space, Cmd- or Ctrl-click, or Space to select cards; move them to a stage as one by drag or Alt and an arrow. | Tested, checked in a real browser, gate passed, and the user is happy with it. |
| M9 | **Description.** An editable plain-text description on each ticket's own view; boards saved before load with empty ones. | Tested, checked in a real browser, gate passed, and the user is happy with it. |
| M10 | **Edit in place.** A "+ New ticket" line and in-place name and date fields replace the forms. | Tested, checked in Chromium and Zen, gate passed, and the user is happy with it. |
| M11 | **Comments.** Comments per ticket, rolled up the hierarchy, in a sidebar on the ticket's view. | Tested, checked in Chromium and Zen, gate passed, and the user is happy with it. |
| M12 | **Generated IDs only.** No typed IDs: every ticket, the seed too, gets a `TL-` ID; boards saved with `DEV-` IDs are left unread. | Tested, checked in Chromium and Zen, and gate passed. |
| M18 | **The page on the server.** `http-api.ts` in the layout; the fake `Api` kept for component tests; one contract suite against both; the Vite proxy. Planned with the server, on [`../.scratch/server/issues/06-m18-web-on-server.md`](../.scratch/server/issues/06-m18-web-on-server.md). | `npm run check` and `npm test` pass against both `Api`s; works in Chromium and Zen from an empty board; changes survive a server restart; gate passed. |
| M19 | **UI pass.** The page as in the approved mockup: the trail by name in a header, a details panel beside the board, folded descriptions with Markdown shown, richer cards, "No tickets", the sidebar over the board, stage tabs on a phone. Plan: [`../.scratch/server/issues/08-m19-ui.md`](../.scratch/server/issues/08-m19-ui.md). | `npm run check` and `npm test` pass; matches the mockup in Chromium and Zen at desktop and phone sizes; gate passed. |
| M20 | **Level reads.** The page reads one level at a time: `getLevel`, `listColumn` and paged `listComments` in the `Api`, the fake and over HTTP; columns load more on scroll; the sidebar pages its comments; live reload keeps the loaded pages; the new limits; the whole-board reads gone. Plan: [`../.scratch/server/issues/07-m20-level-reads.md`](../.scratch/server/issues/07-m20-level-reads.md). | `npm run check` and `npm test` pass against both `Api`s; a level of 5,000 scrolls and loads in pages in Chromium and Zen; gate passed. |
| M21b | **Decisions.** The header's Decisions button and count, the decisions pane with Open and Decided tabs, deciding by an option or an "Other" answer, Reopen, the card line "Waiting on a decision", live reload of the pane; the decision types, requests and fake. Planned with the server, on [`../.scratch/server/issues/11-m21b-decisions.md`](../.scratch/server/issues/11-m21b-decisions.md). | `npm run check` and `npm test` pass, with the contract suite on the fake and the server; the browser check passes in Chromium and Zen at desktop and phone sizes; gate passed. |
| M22a | **Search and ticket colours.** The Search button and Cmd+K, the search dialog with marked matches, opening a result (a comment on its comment), the phone layout; ticket colours: the tint values checked for contrast, the card's tint, the colour row; `searchTickets` and `setColour` in the `Api`, the fake (by the search rules shared with the server) and over HTTP. Planned with the server, on [`../.scratch/server/issues/12-m22a-search-colours.md`](../.scratch/server/issues/12-m22a-search-colours.md). | `npm run check` and `npm test` pass, with the contract suite on the fake and the server; the browser check passes in Chromium and Zen at desktop and phone sizes; gate passed. |
| M23 | **Live updates, lean.** A page whose stream the browser gave up (all 64 of the server's streams taken, or a proxy's 502 while the server restarts) reads again every 10 s until a stream opens (`watch` calls back; design section 5); a test that a change through MCP reaches the page; the 200 ms check in real browsers (`live-real.mjs`). The event kinds stay out: a change reaches another page within 200 ms. Planned with the server, on [`../.scratch/server/issues/13-m23-live-updates.md`](../.scratch/server/issues/13-m23-live-updates.md). | `npm run check` and `npm test` pass; in Chromium and Zen a change from the HTTP API and from MCP shows within 200 ms, a column scrolled 20 pages included; gate passed. |

Order (decided 03/11/2026): M0, M1, then **M3 before M2**, so the board can be seen sooner; M3 renders the seed tickets directly and M2 puts the fake `Api` behind them. Then M4, M5, then M6 and M7 (added 03/11/2026 at the user's request; sub-tickets before motion). M8 to M11 were added at the user's request on 03/11/2026 and 04/11/2026, and M12 on 20/11/2026, when the board moved to its own repo.

Every milestone passes the gate in [`../CLAUDE.md`](../CLAUDE.md) before it is resolved.
