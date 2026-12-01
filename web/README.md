# web

The front end of the MVP0 ticket board: a SvelteKit 3 static site (Svelte 5, TypeScript) that
shows tickets in Backlog, To do, In progress and Done, each with its dates and its sub-tickets
(tickets nest to any depth), all editable, with drag and drop, and keeps itself up to date when
the board changes elsewhere. A search finds text across the whole board, and a ticket can have one
of six colours, which tints its card. What it is and why: [`BRIEF.md`](BRIEF.md). The plan:
[`MILESTONES.md`](MILESTONES.md). Style: [`../docs/WEB_STYLE.md`](../docs/WEB_STYLE.md).

```
npm ci             # exact versions from package-lock.json; also runs svelte-kit sync
npm run dev        # development server; /api and /mcp go to the server on 127.0.0.1:4180
npm run build      # prerendered site in build/, which the Zig server serves
npm run preview    # serve build/ locally, with the same proxy
npm run check      # type check, zero errors and zero warnings
npm test           # builds ../server with zig, then Vitest
npm run lint       # Prettier format check (there is no ESLint)
npm run format     # rewrite the code in Prettier's style
```

All board data goes through one `Api` (`src/lib/api.ts`), whose types (`src/lib/types.ts`) are
the contract the Zig `api` module implements. The page uses `src/lib/http-api.ts`, which sends
each call to the kanban server. A new server starts with an empty board; a board this browser
kept in `localStorage` before is no longer read.

To run the page against a server:

1. Build the page: `npm run build`.
2. Build the server: `cd ../server && zig build`.
3. Start the server on a board file: `zig-out/bin/server --db <file> --web ../web/build` (port 4180).
4. Open `http://127.0.0.1:4180/`, or run `npm run dev` in `web/` and open the address it prints.

`npm run build` replaces `build/`, and a server or `vite preview` that was serving it keeps serving
the old files, so the page breaks until it is restarted. The operator's own board therefore runs
from a stable copy of the page, not from `build/`:

- `http://localhost:4180/` is the operator's board: `~/.local/share/kanban/bin/server`, a copy
  of the server binary (a `zig build`, which `npm test` runs, rewrites `server/zig-out/bin/server`),
  on `~/.local/share/kanban/board.db` with `--web ~/.local/share/kanban/web`.
- After each committed web change, the copy is rebuilt from the committed tree (not from work in
  progress) and the server restarted with `../.scratch/web/restart4180.sh`. Only one agent restarts
  it at a time: the script takes the lock `mkdir ~/.local/share/kanban/restart.lock`, starts the
  copy in its own session so it outlives the agent, checks the page and its entry script answer
  200, then removes the lock.
- `npm run preview` (port 4173) is for checking work in progress; restart it after each build.

The component tests use a fake `Api` (`src/lib/fake-api.ts`) that keeps the board in
`localStorage`, seeded with the synthetic tickets in `src/lib/seed.ts`. The contract suite
(`src/lib/api-contract.test.ts`) runs the same tests against the fake and against the server
binary, each on an empty board, so `npm test` needs Zig.

Versions are pinned exactly, and `.npmrc` refuses packages published in the last two days
(`min-release-age=2`), so a new release waits before it can be pinned. Node 22.22.2, 24.15 or 26 and later (what jsdom
needs), with npm 11.20 or later (older npm ignores `min-release-age`).
