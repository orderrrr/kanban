# web: brief

The front end of the MVP0 ticket board: a SvelteKit static site. In the [module plan](../.scratch/kanban/assets/module-plan.md) this is the `web` module; everything here was decided with the user on 03/11/2026.

## What it shows

- One board with four columns: Backlog, To do, In progress, Done. Changed on 03/11/2026 from three columns.
- Each **ticket** is one card in one column: its name with its ID beside it (generated, `TL-` and a number; there are no typed IDs), start and due dates, overdue mark, progress (a bar split by its sub-tickets' stages, "3 done, 1 in progress, 2 to do", with "3/6 done" beside it) and how many comments it has; its sub-tickets show when it is opened. The whole ticket moves between columns.
- An open ticket shows its details in a panel beside its board. The operator sets the panel's width. The description shows as a small, safe subset of Markdown, the comments open in a sidebar, and a trail of names leads back to all tickets.
- Below 700px wide the page is laid out for a phone: the details above, and the board one stage at a time, chosen by tabs.
- Changed in [M19](../.scratch/server/issues/08-m19-ui.md) (the UI pass), from the operator's [approved mockup](https://claude.ai/artifact/GqEw5T3kMDta7cMytzVj7q).
- The page **updates itself** when the board changes elsewhere (another tab, another client, MCP), through the server's event stream. Added in M19; since M20 it reads again the open level and the pages it has loaded, so nothing scrolled is lost.
- The page **reads one level at a time** (M20): each column's first 50 cards and its total count, 100 more as the operator scrolls near a column's end, and the comments sidebar 50 comments at a time. So a level opens with the same few requests at any board size; M21 measures the speed.
- Tickets **nest**: a sub-ticket is a whole ticket under another, as deep as wanted, so a main ticket carries its workstreams. Opening a ticket shows its sub-tickets on the same board. This replaced tasks (checklist items) on 03/11/2026.
- No users and no done notes yet (a later release).
- The [ticket board prototype](../.scratch/kanban/prototypes/ticket-board-PROTOTYPE.html) shows the model; its look is not kept.

## How it is built

- **SvelteKit 3 with `@sveltejs/adapter-static`, Svelte 5 (runes), TypeScript, Vite 8.** Versions pinned exactly in `package.json` with a committed lockfile. Prerendered, SSR off: `npm run build` writes plain files to `build/`, which `server` serves later. No Node at runtime.
- **Small composable components**, each with one job (for example `Board`, `Column`, `TicketCard`, `TicketView`, `DateRange`).
- **One `api.ts` is the only door to data.** Its types (`types.ts`) are the API contract the Zig `api` module implements. Since M18 the page uses `http-api.ts`, one `fetch` per call to the kanban server; no component changed. Since M19 `watch` tells the page when to read again, from the server's `/api/events`. Since M20 the page reads levels, column pages and comment pages (`getLevel`, `listColumn`, `listComments`); it never reads the whole board, and keeps what it holds in pure functions (`lib/board/level.ts`, `lib/board/comment-pages.ts`). The fake `Api` (`fake-api.ts`), in memory, saved to `localStorage` and seeded with synthetic tickets, stays for the component tests.
- **Tests:** Vitest for the `Api`s and pure logic (dates, overdue, progress); `@testing-library/svelte` for components. Both run in Node. A contract suite runs the same tests against the fake `Api` and the server binary, so the two keep the same rules. Browser checks are by hand, in Chromium and Zen.
- **Style:** [`docs/WEB_STYLE.md`](../docs/WEB_STYLE.md), written in M1.
- **Look:** neutral, no branding; since M19 it follows the operator's approved mockup.

## Rules

- Synthetic data only: fictional customers and names. Never content copied from a real tracker.
- No secrets or personal data in the code, seed data or `localStorage`.
- `localStorage` is only the fake `Api`'s store, for tests; the page does not use it.
