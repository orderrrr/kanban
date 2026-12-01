# M24: attachments

Type: task
Labels: wayfinder:task
Mode: HITL
Status: on hold (01/12/2026): plan written, not approved; the operator said not to pick this workstream up yet.
Assignee: nmcintosh
Parent: [server design](../design.md)
Board: none yet.
Blocked by: none for the plan. The code items wait for the M22a, M23 and UI audit 2 items named under "Seams".

## Goal

The operator asked for "attachments which aren't actual attachments but
links to files, photos, websites" on tickets.

- An **attachment** is a link on one ticket, with an optional label. The
  link is a web address (`http://` or `https://`) or a path to a file on the
  operator's machine (see real decision 1).
- The operator adds and removes attachments in the ticket's details panel.
  Agents add and remove them through MCP, and read them with the ticket.
- A web link opens in a new tab. A path shows as text with a Copy button, as
  a page served over `http://` cannot open a `file://` link in Chromium, Zen
  or Safari.
- Each change shows on every open page through `changed`, as every change
  does today.

The words: "attachment" is the thing on the ticket (the operator's word);
"link" is the text it holds (a web address or a path); "label" is its
optional name. `TicketLink.svelte` already names a link to a ticket, so no
new type or component is called `Link` alone.

## The shapes

```
Attachment: { id: "A-12", ticketId: "TL-7", link: "https://…" | "/Users/…" | "~/…", label: "" | "Signed form" }
Level, added: parentAttachments: Attachment[] | null   (null at the top; the parent's, oldest first)
The ticket route (GET /api/tickets/{id}), added: attachments: Attachment[]
```

`label` is `""` for none, as `description` is. The page and agents tell a web
link from a path by the link's first characters, by one rule on each side
(server item 3, web item 14). No `kind` field is stored or sent: one source
of truth.

### The rules

1. **The link.** Trimmed as a name is. Empty: `blank`. Over 2,048 characters:
   `too_long`. Otherwise it must be one of these, or it is `bad_link`:
   - a **web link**: `http://` or `https://` (ASCII case ignored), then at
     least one character, with no space and no control character
     (U+0000 to U+001F, U+007F) anywhere;
   - a **path**: `/` or `~/`, then any characters but control characters.
     Spaces and non-ASCII letters are allowed, as macOS file names have them.

   `file:`, `javascript:`, `data:`, `mailto:`, a relative path and a Windows
   path are `bad_link`. The link is stored as sent, after the trim: the
   server does not change its case or encode it.
2. **The label.** Trimmed as a name is; empty means none. Over 100
   characters: `too_long`. A control character other than tab is `bad_link`
   (a label shows on one line).
3. **The order of refusals** (`board.refusal.order`): `invalid_id`,
   `not_found`, `blank`, `too_long`, `bad_link` (new, after `bad_colour`),
   then the limits, `attachment_limit` (new, last, after `decision_limit`).
   When both the link and the label break a rule, the link's rule is checked
   first.
4. **Order on a ticket:** oldest first, by number. A new attachment goes at
   the end. There is no reordering.
5. **Duplicates** are allowed: the same link twice on one ticket is two
   attachments.

### Limits (`board.limits` and `types.ts`)

| What | Limit |
|---|---|
| A link | 2,048 characters after the trim |
| A label | 100 characters after the trim (as an option's label) |
| Attachments on one ticket | 20 |
| Attachments on the board | 1,000,000 (as decisions) |
| Generated numbers (`A-n`) | 99,999,999 (as every ID) |

Each limit is tested at its edge and one past it.

### Routes and tools

| Method and path | `Api` method | Body | Answer | MCP tool |
|---|---|---|---|---|
| `POST /api/tickets/{id}/attachments` | `addAttachment` | `{ link, label }` (`label` may be left out) | `201`, `Attachment` | `add_attachment` (`ticket_id`, `link`, `label?`) |
| `DELETE /api/attachments/{id}` | `removeAttachment` | | `204` | `remove_attachment` (`id`); text "Removed A-n." |

The level route and the ticket route carry the attachments (shapes above), so
`get_level` and `get_ticket` give them to agents with no new read tool.
`add_attachment` is not idempotent; `remove_attachment` is destructive and
idempotent; `openWorldHint` stays false for both (the server never opens a
link).

Errors: as section 6. `bad_link` and `attachment_limit` are `422`. A body
with a missing `link`, an unknown field, or a `label` that is not a string is
malformed (`400`). An `A-` ID in a `TL-` place, or the other way round, is
`invalid_id`, as today for `C-` and `D-`.

## Done when

- `zig build test` passes, with tests for migration 12, each rule and limit
  above at its edge and one past it, the error order, the counts check with
  attachments, a removed ticket taking its attachments with it, the reads,
  the routes, the two MCP tools and their contract cases, and the query-plan
  test (no full scan).
- `npm run check` and `npm test` pass, with the contract suite run against the
  fake and the real binary.
- The operator approved the mockup (web item 13) before items 20 to 22 start.
- A browser check against the real binary and a real build passes in Chromium
  and Zen (`.scratch/web/checks/attachments.mjs`), at 1440×900 and 390×844.
- The gate is passed: server items get `mr-review`, `STYLE.md` and
  `TIGER_STYLE.md`; web items get `mr-review` and `WEB_STYLE.md`, each in a
  separate subagent, until a round finds nothing new. M24 is resolved only
  after the operator signs it off.

## Seams

- **Migration number.** Main is at schema 11 (`0011_ticket_search_automerge.sql`).
  No branch in flight adds a migration: M22a's are 7, 9 and 10, M22's is 11,
  all on main; M23 and UI audit 2 change no server code. So M24 takes 12. If
  another milestone commits a migration first, whoever commits second
  renumbers (the operator's rule from M22a, 26/11/2026).
- **M22a server (items 10 to 12, branch `m22a-server`).**
  - M22a.10 adds `set_ticket_colour` and `search_tickets` to `mcp/tools.zig`,
    `mcp/arguments.zig`, `mcp/calls.zig`, the contract tests and the
    `tools/list` snapshot. M24.11 changes the same files, so it starts after
    M22a.10 is on main.
  - M22a.11 changes the bench; M24 does not touch the bench.
  - M22a.12 edits design sections 4, 6 and 7 and `server/MILESTONES.md`.
    M24.12 edits the same sections, so it comes after M22a.12.
  - M22a.9 (the routes) is already on main; M24.10 adds rows to the same
    route table.
- **M22a web (branch `m22a-web`, not on main).** It changes `types.ts`,
  `api.ts`, `fake-api.ts`, `http-api.ts`, `edits.ts` (`failureMessage(error,
  otherwise)`, `bad_colour`), `api-contract.test.ts` and `TicketView.svelte`
  (the colour row in the details panel). Every M24 web item but the mockup
  touches one of these, so the web code items start after `m22a-web` is on
  main.
- **Search (M22a).** Attachments are not in the search index in M24 (real
  decision 4). So `ticket_search`, its triggers and the search rules stay as
  M22a leaves them.
- **M23 (live updates, lean).** Neither attachment change needs a new event:
  each sends `changed` through `api.operations`, and the page's re-read of
  the level brings the new `parentAttachments`. M23.1 changes `watch` in
  `http-api.ts`; M24.16 adds two methods to the same file, in other
  functions. M23.4 edits design sections 5 and 10 and `server/MILESTONES.md`;
  M24.12 comes after it. M24's browser check is its own file and uses
  `browser.mjs` and `guard.mjs`, as M23.3 does.
- **UI audit 2 (TL-217, `.scratch/web/issues/14-ui-audit-2.md`).**
  - Item 7 (V4, stack details below 1000 px) changes `layout.ts` and the
    details panel in `TicketView.svelte`. The attachments list goes in that
    panel, so M24.20 starts after V4 is on main, and the mockup (item 13)
    draws the panel as V4 leaves it.
  - Item 8 (V8, the error banner) changes `failureMessage` in `edits.ts`.
    M24.18 adds two codes there, so it starts after V8 is on main.
  - Item 6 (V11) is on main already (`e2a3a85`). It changed `Markdown.svelte`'s
    styles, which M24.19 also touches (the shared outside link).
- **One component per job.** The web link uses the same outside-link
  component as the description's Markdown links (item 19). The remove button
  is the shared `SmallButton`; the refusals use `Problem` and
  `failureMessage`, as the other edits do.

## Plan

Every item gets its reviews (server: `mr-review`, `STYLE.md`, `TIGER_STYLE.md`;
web: `mr-review`, `WEB_STYLE.md`), each in a separate subagent, its findings
applied and its own commit (`M24.1: attachment limits and refusals`, and so
on). Tests come first and are seen to fail (the `tdd` skill).

Server:

- [ ] 1. **Limits and refusals.** `board.limits`: `attachment_link_chars_max`
  (2,048), `attachment_label_chars_max` (100), `ticket_attachment_count_max`
  (20), `attachment_count_max` (1,000,000), their byte limits, and the
  compile-time checks beside the others. `board.refusal`: `BadLink` after
  `BadColour`, `AttachmentLimit` after `DecisionLimit`. Test: the codes match
  `types.ts`'s `ApiErrorCode` in order (the existing test, two codes added).
- [ ] 2. **The `A-` ID.** `Id("A-")` in `board/Id.zig`, beside `TL-`, `C-` and
  `D-`. Tests: parse and format round-trip; `A-0`, `a-1`, `C-1` and
  `A-100000000` refused.
- [ ] 3. **`board.attachment.clean`.** New file `board/attachment.zig`: the
  link and label rules (rules 1 and 2), giving the cleaned link, its kind
  (`web` or `path`) and the cleaned label. Tests: `http://x`, `HTTPS://x`,
  `/tmp/a b.png`, `~/Photos/é.jpg`; refused: empty, 2,049 characters,
  `http://`, `http://a b`, `file:///x`, `javascript:x`, `mailto:x`, `a/b`,
  `C:\x`, a tab in a web link, a line feed in a path, a label of 101
  characters, a label with a line feed; 2,048 and 100 accepted; the link's
  refusal before the label's.
- [ ] 4. **Migration 12: attachments.** `0012_attachments.sql`: table
  `attachment (number INTEGER PRIMARY KEY AUTOINCREMENT, ticket INTEGER NOT
  NULL REFERENCES ticket(number) ON DELETE CASCADE, link TEXT NOT NULL, label
  TEXT NOT NULL DEFAULT '')`, index `attachment_ticket (ticket)`, and
  `totals.attachments INTEGER NOT NULL DEFAULT 0 CHECK (attachments >= 0)`.
  The migrator adds its checksummed `schema_migrations` row as for every
  migration. Tests: a new file; a file at version 11 with tickets and
  comments keeps them, with `totals.attachments` at 0; the schema snapshot;
  the history check accepts the new row.
- [ ] 5. **The counts check.** `testing.count_checks` gets two queries:
  `totals.attachments` equals the rows, and no ticket holds more than 20.
  Test: each fails on a file set wrong by SQL.
- [ ] 6. **`store.attachments.add`.** New file `store/attachments.zig`, with
  `Attachment.zig` for the row. Checks in order (`NotFound`, the rules, then
  `AttachmentLimit` for the ticket's 20, the board's 1,000,000 and the
  numbers), inserts the row and adds 1 to `totals.attachments`, in one
  transaction. The ticket's count is a `count(*)` over `attachment_ticket`,
  bounded at 20 rows. Tests: a web link and a path at the top and at depth
  32; the error order; the 20th and the 21st; the 1,000,000th and the next
  (counts set by SQL); number 99,999,999 and the next; the counts check after
  each.
- [ ] 7. **`store.attachments.remove`.** Deletes the row and takes 1 off
  `totals.attachments`. Refused for an attachment not on the board
  (`NotFound`); a total at 0 is `Corrupt`. Tests: removed once, the second
  remove `NotFound`, the number never given again; a damaged total is
  `Corrupt` and deletes nothing.
- [ ] 8. **A removed ticket takes its attachments.** `tickets.remove` takes
  the ticket's attachment count off `totals.attachments` before the cascade
  deletes the rows. Tests: a ticket with 3 attachments removed, the counts
  check passes; a damaged total is `Corrupt` and removes nothing.
- [ ] 9. **The reads.** `store.attachments.list` reads a ticket's attachments,
  oldest first, by `attachment_ticket`, into a fixed array of 20.
  `levels.get_level` fills the level's parent attachments with it, and
  `levels.get_ticket` the ticket's. Tests: none, one, 20 in order; the top
  level has none; the query-plan test reads `attachment` only through its
  index; `Worker` still fits `request_kib_max` with the larger `Level`.
- [ ] 10. **Routes.** `POST /api/tickets/{id}/attachments` and `DELETE
  /api/attachments/{id}`, one row each in the route table and one operation
  each in `api.operations`; `answer.attachment`, used by the add, the level
  and the ticket answers. Tests: each success, each refusal in order, the
  malformed bodies, an `A-` ID in a `TL-` place and the other way round, and
  a `changed` event after each change (`test_tcp.zig`).
- [ ] 11. **MCP tools.** `add_attachment` and `remove_attachment` in
  `mcp.tools`, `mcp.arguments` and `mcp.calls`, with their hints; the
  `get_level` and `get_ticket` descriptions say they give the attachments.
  Tests: a success and a refusal for each in the contract tests; the
  `tools/list` snapshot.
- [ ] 12. **Server docs.** `design.md`: section 3 (schema and migration 12),
  section 4 (the limits table), section 6 (routes, shapes, codes), section 7
  (tools) and section 10 (M24's row); `server/BRIEF.md` and
  `server/MILESTONES.md`.

Web:

- [ ] 13. **Mockup.** `.scratch/web/mockups/Attachments.html`: the details
  panel with the attachments under the description (none; three, with a
  label, without one, a path; twenty; the add fields; a refusal), at desktop
  width and at 390 px, drawn on the panel as UI audit 2's V4 leaves it. The
  operator approves it before items 20 to 22. It can start now: it changes no
  code.
- [ ] 14. **Types and the link rule.** `types.ts`: `Attachment`,
  `isAttachment`, `isAttachmentId`, `attachmentNumber`, the four limits,
  `bad_link` and `attachment_limit` in `apiErrorCodes`, `parentAttachments`
  on `LevelHead`, `attachments` on the ticket route's shape; `linkKind(link)`
  giving `'web'`, `'path'` or `null` by rule 1. Tests: the guards on valid,
  invalid and boundary values; `linkKind` on the same cases as server item 3.
- [ ] 15. **Fake.** `addAttachment` and `removeAttachment` in `api.ts` and
  `fake-api.ts`; `getLevel` gives `parentAttachments`; `removeTicket` drops a
  ticket's attachments. Tests: add, remove, order, each refusal in order,
  the limits at the edge and one past it.
- [ ] 16. **HTTP.** `addAttachment` and `removeAttachment` in `http-api.ts`;
  the level answer's `parentAttachments` checked by `isLevel`. Tests: the
  request each sends; the answers read and checked; a bad answer is a fault.
- [ ] 17. **Contract cases.** Attachment cases in `api-contract.test.ts`, run
  against the fake and the real binary: each success and refusal, a link with
  "é" in a path and a 2,048-character web link, and the level carrying the
  parent's attachments.
- [ ] 18. **Edits.** `edits.ts`: `addAttachment` and `removeAttachment` edit
  kinds, the level read again after each, and plain words for `bad_link` and
  `attachment_limit` in `failureMessage`. Tests: each kind; each message.
- [ ] 19. **One outside link.** `OutsideLink.svelte`: an `<a>` with
  `target="_blank"` and `rel="noopener noreferrer"`, rendered only for an
  `http:`, `https:` or `mailto:` address (Markdown's `linkSchemes`, moved
  here). `Markdown.svelte` uses it in place of its own `<a>`. Tests: the
  attributes; a `javascript:` address renders text, not a link; the Markdown
  tests still pass.
- [ ] 20. **The attachments list.** `Attachments.svelte` in the details panel,
  under the description: a heading "Attachments" with the count; each
  attachment on one line, its label (or its link when it has none), and in
  muted text the web link's host or the path. A web link is an
  `OutsideLink`. A path is text with a Copy button
  (`navigator.clipboard.writeText`; "Copied" for 2 seconds; a failure shown
  with `Problem`). Each row has a remove `SmallButton`, shown on hover and
  always on a touch screen, as the comments' remove is. "No attachments" when
  there are none. Long text is cut with an ellipsis and shown whole in its
  tip. Tests: each state; the copy; the remove; a screen reader name on each
  button that names the attachment.
- [ ] 21. **The add fields.** An "Add attachment" button opens two fields,
  "Link" and "Label (optional)". Enter in either adds; Escape closes and
  gives focus back to the button. The fields keep their text on a refusal and
  show it as the other edits do; on success they clear and stay open for the
  next. `maxlength` from the limits. Tests: add a web link, a path, with and
  without a label; each refusal; Escape; focus.
- [ ] 22. **Phone.** Under 700 px the list sits under the description in the
  details above the board. It folds as the description does (`folds`), with
  the count in its fold line. Test: the fold in jsdom; the layout in the
  browser check.
- [ ] 23. **Browser check.** `.scratch/web/checks/attachments.mjs` on the real
  binary and a real build, on a copy of a board (`guard.mjs`), in Chromium
  and Zen: add a web link and a path from the page; add one through MCP and
  see it in a second window through `changed`; open the web link (a new tab,
  no `Referer`); copy the path; remove both; screenshots at 1440×900 and
  390×844 beside the mockup.
- [ ] 24. **Web docs.** `web/MILESTONES.md` (M24's row), `web/BRIEF.md` ("What
  it shows"), and the README where it names features.
- [ ] 25. **The gate.** Server and web gates as in `CLAUDE.md`, until a round
  finds nothing new; `zig build test`, `npm run check` and `npm test` pass;
  item 23 run again on the result.

## Decided (the operator may change any of them)

- **The word "attachment".** It is the operator's word, and "link" alone
  already names `TicketLink` (a link to a ticket) and the description's
  Markdown links.
- **No stored kind.** The link's first characters say whether it is a web
  link or a path. A stored kind could disagree with the link.
- **No time and no author.** Comments keep a time because they are a
  conversation; an attachment is a reference. An agent that wants to say who
  added it and why can add a comment.
- **Attachments are the ticket's own; no roll-up.** A parent does not show
  its sub-tickets' attachments. A roll-up would take up to 32 rows for each
  attachment, as comments do, for a list the operator reads on one ticket.
- **No count on the card.** A card already shows its comments, progress,
  dates and decision line. The attachments show when the ticket opens.
- **On the level and the ticket answers, not a read of their own.** One
  request opens a ticket today; a separate read would add one to every open
  and every re-read after `changed`. At 20 attachments of at most 2,048
  characters, the level answer grows by at most about 170 KB, about the size
  of half a comment page.
- **20 on a ticket.** It bounds the level answer and the request thread's
  memory (item 9). A ticket that needs more can list them in its
  description.
- **The board limit and `totals.attachments`.** Every other kind of row has a
  board limit, so the file's size stays within what the bench measured.
- **The ticket's count is counted, not kept.** The design keeps counts so no
  read counts a large range. Here the range is at most 20 index entries.
- **The page checks the scheme again before it makes a link** (item 19),
  as the Markdown does. A link the server would refuse can still be in a
  file another program wrote.
- **No bench change.** An attachment change writes one row, one index entry
  and one total: less than a comment add, which the load mix already times,
  with no roll-up and no search index. The level read adds one index range of
  at most 20 rows. The bench's seeded files have no attachments, so a new
  load kind would measure the same small costs. The gate records one default
  bench run's level read and change times to confirm.
- **No new event.** `changed` and the level re-read carry attachments, as
  M23 keeps `changed` for every change.

## Real decisions for the operator

1. **Local file paths.**
   - (Recommended) **Accept absolute paths (`/` or `~/`), shown as text with a
     Copy button.** The page cannot open them; the operator pastes the path in
     Finder (Cmd+Shift+G) or a terminal. Agents on the same machine read the
     path directly, so a screenshot or a log an agent made is one step away.
     Cost: two kinds of link on the page, a Copy button, and the path rule on
     both sides (in the plan above).
   - Refuse paths: only web links. Cost: a photo or file on the operator's
     disk cannot be attached at all, nor a file an agent made. It saves the
     path rule and the Copy button (about half of items 3 and 20).
   - Open a path through the server (a route that serves the file, or one
     that asks macOS to open it). Cost: the server would read or open any
     file on the machine for any request that passes the Host and Origin
     checks; a navigation `GET` from another site carries no Origin. That is
     a new attack surface for a local-only server with no login (section 8),
     and about 5 more items with a security review. Not worth it before a
     login exists.
   - Store a `file://` link. Cost: Chromium, Zen and Safari block a
     `file://` link from an `http://` page, so it would be a dead link.
2. **Image previews.**
   - (Recommended) **No previews in M24.** A preview of a web image makes
     the browser fetch it each time the ticket opens. That sends the
     operator's address to the image's host, and to an intranet host it also
     sends the operator's cookies. A path cannot be previewed at all from an
     `http://` page. A new tab shows the image at one click.
   - Preview on request: a "Show" button per image link loads it once, with
     `referrerpolicy="no-referrer"` and a size limit. Cost: about 3 more web
     items, a content security rule for images (`img-src`), and the request
     still goes to the host when shown.
   - Thumbnails always: every image link loads as the ticket opens. Cost:
     the privacy cost above at every open and every re-read, slow or broken
     images in the panel, and the items of the option above.
3. **Edit.**
   - (Recommended) **Add and remove only, as comments.** To fix a label or a
     link, the operator removes the attachment and adds it again. Fewest
     items, and the operator can ask for an edit later with no change to
     what is built.
   - Edit the link and the label in place: `PUT /api/attachments/{id}` with
     `{ link, label }`, an `edit_attachment` tool, the fake, the HTTP method,
     a contract case and an inline editor. Cost: about 5 more items, server
     and web.
4. **Search.**
   - (Recommended) **Not in M24; a follow-up ticket once M22a is resolved.**
     M22a's server items 10 to 12 are still in progress. Adding attachments
     to the index changes its triggers, its rowid ranges (today a ticket's
     row and its comments' rows share one numbering, by design) and its
     match kinds on the server, the fake and the dialog.
   - Search labels and links in M24. Cost: about 6 more items (a migration
     to the index's triggers, a new rowid range, an `attachment` match kind on
     both sides, the dialog's result line, the bench's write cost), and M24's
     server half waits for M22a's gate.

## Risks

- **The level answer's size.** At its limits a ticket's attachments add about
  170 KB to the level answer and to the request thread's fixed memory. Item 9
  checks that `Worker` still fits `request_kib_max` (2 MiB with its stack); if
  it does not, the link limit comes down (1,024 characters halves it), which
  goes to the operator.
- **A link to an intranet page.** A web link opens with the operator's own
  browser and cookies, as any link does. `rel="noopener noreferrer"` keeps
  the board's address out of it and stops the new tab from reaching the
  board's tab. An agent could add a misleading label; the muted host beside
  each label shows where the link goes.
- **Migration 12 on the live board.** As for every migration, the server
  copies the file to `<file>.before-12` first. The new table and column take
  no time to add (`ALTER TABLE ADD COLUMN` with a default does not rewrite
  rows).
- **Rebases.** Most web items touch the files `m22a-web` and UI audit 2
  change. They wait for those on main (Seams), so each M24 item starts on
  the latest main rather than carrying a rebase.
