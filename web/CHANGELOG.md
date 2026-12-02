# Changelog

All notable changes to the kanban board's front end (`web`). Versions follow [Semantic Versioning](https://semver.org/).

## Unreleased

### Added

- The board contract: `types.ts` (tickets that nest as sub-tickets under a parent, four stages,
  schedules, limits in characters, generated IDs, schedule and overdue rules, error
  codes and the server's error body), `tickets.ts` (the queries and the one move rule the fake
  `Api` answers by), `api.ts` (the async `Api` every component uses, including drag-and-drop
  positions), and the synthetic seed data in `seed.ts`, one ticket per case the board must show.
- The SvelteKit 3 project: static adapter with SSR off, strict TypeScript, Prettier, and Vitest
  tests for the contract's rules and the seed data. Style rules in `docs/WEB_STYLE.md`.
- The fake `Api`: the board kept in `localStorage`, seeded on the first visit, and following
  every rule of the contract. A saved board that can't be read is rejected and kept, never
  replaced.
- The board: Backlog, To do, In progress and Done columns reaching the bottom of the window, each
  headed by its stage's box, its name and a count. Cards show the ID, name, dates as DD/MM/YYYY,
  an Overdue label (and a red border, in place of a coloured card's own) and a progress bar of
  its sub-tickets split by stage ("2 done, 1 in progress, 1 to do" on hover); dates and progress
  show only when there are any.
- Tickets nest: a sub-ticket is a whole ticket under a parent, up to 32 levels deep, with no
  limit of its own on how many sit under one ticket (64 before M20). Every ticket gets a
  generated `TL-` ID that is never reused; there are no typed IDs. New tickets start in Backlog,
  at whichever level is open.
- Editing in place: a "+ New ticket" line ends Backlog (type a name, then
  Enter); the pencil turns a ticket's name and dates into fields where they sit (Enter or leaving
  saves, Escape undoes; the pencil shows on hover). Drag tickets to any column and position, or
  move them with Alt and the arrow keys. A ticket with sub-tickets can't be removed until they are
  gone. A refusal is explained in plain words; anything else says something went wrong.
- A card shows how many of its sub-tickets are in each stage ("2 done, 1 to do"); opening it
  shows them.
  A pencil and a trash icon show at the card's top right on hover.
- A ticket has a description, plain text up to 4000 characters, shown and edited on its own view.
- Comments: each ticket's view opens its comments in a sidebar, with the box at the bottom, full
  width. Cmd or Ctrl and Enter adds one; the list shows the comments of the ticket and every ticket
  below it, oldest first, tagged with the ticket they were written on, and scrolls to the newest
  when it opens and after an add; a trash icon on hover deletes one.
- Editing in place moves nothing: the name, dates and description fields take the place, size and
  font of the text they replace, outlined dashed while open and solid where you are typing.
- Opening a ticket (from its name) shows it with a trail back up and its
  sub-tickets on the same four-column board; the address holds the open ticket, so the browser's
  back button returns.
- Names are at most 32 characters; every text field stops at its limit.
- On touch screens the pencil, trash icon and grip always show. Dragging needs a mouse.
- Several tickets can be moved as one: draw a box on empty space to select the cards it touches
  (Shift adds), or Cmd- or Ctrl-click a card, or press Space on its ID; Escape or a click on empty
  space clears. Dragging any selected card carries them all; Alt with Left or Right moves them all
  a stage.
- Columns keep a readable width; when they don't all fit, the board scrolls sideways.
- Motion: cards glide to their new place and fade in and out, the drop gap fades in and out, a
  carried card lifts, sways as it moves and glides into place when dropped, hover controls fade,
  and each view slides in; all short (120 to 200 ms) and off when the system asks for reduced
  motion.
- `npm run dev` and `npm run preview` pass `/api` and `/mcp` to the server on `127.0.0.1:4180`.
- A contract suite runs the same tests against the fake `Api` and the server binary, so
  `npm test` builds the server with Zig first.
- Live updates: the page reads again whenever the server reports a change (from any tab, client
  or MCP): since M20, the open level with the column pages and comment pages it has loaded,
  without remounting, so open editors, the sidebar and the scroll stay.
  When the open ticket is removed elsewhere, the page says "TL-n was removed elsewhere." and
  goes to all tickets.
  `Api.watch` listens to `/api/events`; when the browser closes the stream for good, the page
  opens a new one after 3 s.
  Until a new stream opens, the page also reads again every 10 s (M23), so it still shows
  changes when it has no stream: all 64 of the server's streams are taken, or a proxy answers
  502 while the server restarts. In the 502 case each of those reads fails, and the page says
  "Could not refresh the board; it may be out of date." until a read works.
- An open tab loads a new build of the page when the server restarts with one, so it never keeps
  code the server no longer answers. When a field holds text, it says "A new version of the board
  is ready." with a Reload button instead.
- Markdown in descriptions and comments: bold, italic, inline code, code blocks, headings,
  lists (two levels) and links (http, https and mailto only), drawn as elements, never as HTML.
- An open ticket's details sit in a panel beside its board, 400px by default; a handle between
  them sets its width (280px to half the window, by drag or arrow keys), kept in this browser.
- Below the name, a line with the dates, Overdue and how many sub-tickets; the header shows the
  open ticket's progress bar with "d/t done".
- Below 700px wide: the board shows one stage at a time, chosen by tabs, and a card dropped on
  a tab goes to the bottom of that stage; the trail is short; a long description folds to 3
  lines.
- An empty column says "No tickets".
- The header's buttons (Search, Decisions, and Comments on a ticket) are one size, each an icon with
  its count where there is one, named in full for a screen reader and in a tip; Comments sits
  in the header beside Decisions at every width.
- Decisions (M21b): agents ask the operator questions on a ticket (MCP `ask_decision`), and the
  operator answers them on the board.
  - The header's Decisions button shows in orange how many are open on the open level and
    every ticket below it (the whole board at the top), and opens the decisions pane over the
    board, with an Open and a Decided tab, 20 decisions to a page.
  - An open decision shows its ticket, who asked and when, the question and its options, the
    recommended one in green. A click on an option decides it; an "Other" box, which grows with
    its text as the comment box does, sends a written answer with Cmd or Ctrl and Enter or "Use
    this answer". A refusal says why under the decision.
  - A decided decision shows the answer with a tick, who decided it and when, its note, and
    Reopen, which opens it again.
  - A card with an open decision on its ticket or any ticket below it says "Waiting on a
    decision"; a click opens the pane on that ticket, titled with its name. The pane closes when
    that ticket is removed, and says why.
  - The pane reads again with the level when the board changes elsewhere, one read at a time,
    and after a decide or a reopen it waits for that read rather than moving anything itself.
  - Open decisions do not stop a move to Done.
  - A decision may be on the board itself, with no ticket (TL-299): an agent with no ticket asks
    there. It shows only in the top level's pane, marked "on the board" in place of its ticket,
    and counts only in the top level's count. `askDecision` and `recordDecision` take a ticket
    ID or null, which posts to `/api/decisions` and `/api/decisions/recorded`; such a
    decision's `ticketId` and `ticketName` are both null.
- Search (M22a): a Search button in every view's header (an icon, with its keys in its tip), and
  Cmd+K on a Mac or Ctrl+K elsewhere (not in a text field), open a search over the page.
  - It finds ticket names, IDs, descriptions and comments as the operator types, once the query
    has a word of 3 or more characters: part words, and a word of 5 or more characters with one character missing (6 or
    more with one wrong). The 50 best show, each ticket once: its name, ID, stage and where it
    matched, the matched parts marked.
  - Up and Down choose a result and Enter or a click opens its ticket; a comment match opens the
    ticket's comments on that comment, read in page by page and marked for a moment. A ticket
    gone since the search keeps the search open and says so.
  - Escape or a press outside closes it, and focus goes back to where it was, or to the Search
    button; a sidebar under it stays open. K with Shift or Alt does not open it.
  - On a phone the search fills the screen, with a × to close it.
  - `searchTickets` is new in the `Api`. Limits: a query of 3 to 100 characters after the trim
    (over 100 is `too_long`), at most 50 results, and a snippet of at most 160 characters.
  - A search reads at most 100,000 rows of the index, the newest first (M22a.27): a common
    part of a word made a search read most of a full board. `SearchPage.capped` says it stopped
    there, and the search then says "Showing the newest matches only" under its results, or
    after "Nothing found", to the eye and to a screen reader. The fake reads the rows the
    server's index would give, in its order, and `createFakeApi` takes the cap, fewer only in
    tests.
  - The server also stops a search after 5 s, with the same `capped` (M22a.28): the cap bounds
    the rows read, not the index's own work. The page does not change; the fake never runs
    that long.
- Ticket colours (M22a): a ticket's details have a Colour row of None and six colours (red,
  orange, yellow, green, blue, purple). A coloured ticket's card is tinted, with a border a shade
  darker; text, stage colours, the selection outline, the overdue border and the decision line
  keep their contrast on every tint. Colours are light only; the board has no dark mode.
  - `setColour` is new in the `Api`, `colour` is on `Ticket` and `TicketCard`, and `bad_colour`
    refuses a colour that is not one of the six.
- A card's edit (its pencil) has the Colour row too, under the dates, so a colour is set
  without opening the ticket. A colour is sent as it is picked, so Escape undoes only the name
  and dates.

### Changed

- Dragging a card places it by the card, not the pointer: the gap moves down past a card once
  the carried card's bottom passes that card's middle, and up once its top does, wherever the
  card was grabbed, with a 10px band so it never flickers at a middle line (TL-271).
- The cards that move aside glide once (200 ms) instead of starting afresh on every pointer move,
  and the hit test reads cards where they rest, not mid-glide (TL-271).
- The drop gap is exactly as tall as the card, so nothing below it moves when a card is lifted;
  a card held or dropped in the space between two columns goes to the nearer one instead of
  going back (TL-271).
- A card's comment count counts the comments on its ticket and on every ticket below it, at any
  depth, as its progress bar counts the tickets below it, and as the open ticket's Comments
  button does.
- The square behind the trash icon under the pointer is a shade darker (the red tint's border),
  so it shows on a red card too (M22a).
- The description editor's hint shows only under the open box, which points to it: "Cmd+Enter
  saves · Esc cancels", or "Tap outside to save" on a touch screen. The shown text has no hint;
  the Edit button is there.
- An address that names no ticket on the board says so in the message banner, "TL-99999 is not
  on the board." or, when it is not a ticket ID, "That address names no ticket.", and is replaced
  with all tickets, so Back skips it.
- A carried card held within 40px of a column's top or bottom edge scrolls the column, faster
  nearer the edge, so it can land below the cards in sight; near the board's sides the board
  scrolls sideways, and on a phone the page scrolls.
- On a phone, "+ New ticket" sits under the stage tabs, in sight on every tab, and adds to
  Backlog; the Backlog stage no longer ends with a line of its own.
- Level reads (M20): the page reads one level at a time and never the whole board.
  - Each column shows its first 50 cards and its total count; scrolling near a column's end
    loads 100 more. Headers and stage tabs give the total count, and Alt with Left or Right, or a
    drop on a stage tab, moves a card to the true bottom of the column.
  - The comments sidebar reads 50 comments at a time, older ones as it is scrolled up, each
    named by the ticket it was written on; "Comments N" counts the ticket's comments and those
    below it, from the server.
  - Limits: 1,000,000 tickets, any number under one ticket, 10,000,000 comments on the board and
    10,000 on one ticket itself.
  - `listTickets` and the whole-board comment read are gone from the `Api`; `getLevel`,
    `listColumn` and paged `listComments` replace them. The page keeps each column's count in
    step after a change; it reads comments and their counts again.
- The UI pass (M19), from the operator's approved mockup:
  - A header bar on every view: a trail of names with their IDs, back to all tickets, in place
    of the "Ticket Board" heading; the browser tab is named after the open ticket.
  - Cards show the ID beside the name, "d/t done" beside the progress bar, and a comment count.
    The pencil and trash are 32px targets (44px on touch); the trash turns red under the pointer.
    A selected card's outline is drawn inside it.
  - The description shows in full beside the board; an Edit button and a click on the text open
    the editor, which grows to about 60% of the window, with the hint "Click the text to edit ·
    Cmd+Enter saves · Esc cancels".
  - The comments sidebar is 360px, below the header, with its own header and close button; a
    sub-ticket's comment says "on <name> <ID>". A press outside closes it and does nothing else;
    an unsent comment is kept.
  - "Not scheduled" no longer shows.
- Each column heading's stage box has its stage's colour: grey for Backlog, yellow for To
  do, orange for In progress, green for Done. Columns and cards keep their colours.
- A card's progress bar has one part per stage, sized by how many of its sub-tickets are in it:
  Done, In progress, To do and Backlog from the left, in the same colours as the column headings'
  boxes, and stages with none left out. Hovering lists the counts.
- Text boxes have 6px corners, like the cards. These are the description, the comment box, the
  "+ New ticket" line and the name and dates fields on a ticket's own view. Card fields stay
  square. The description box's left edge lines up with the name above it, and its text sits
  inside by the box's padding, the same while reading and editing.
  The description shows a dashed outline on hover and on keyboard focus.
- On a ticket's own view, the name and dates fields are boxes like the description: their outline
  sits on their own edge, lined up with the description's, and their text sits 8px inside, the
  same while reading and editing. Cards keep their fields as before.
- No typed IDs: every ticket, the seed tickets too, gets a generated `TL-` ID, and the "+ New
  ticket" line takes all of its text as the name.
- The page reads and changes the board through the kanban server (`http-api.ts`), not this
  browser's `localStorage`. A new server starts with an empty board, and a board kept in the
  browser before is left there unread. When the server cannot be reached, the page says
  "Something went wrong loading the board." The fake `Api` stays for the component tests and
  the contract suite.
- Node 22.22.2, 24.15 or 26 and later, which jsdom needs for component tests.
- A carried card is fully opaque, so the cards it passes over never show through it. While the
  cards of a column glide after a card or the gap leaves it, the column keeps its height, so it
  never cuts off its lowest card.
- A long line in a code block wraps at the panel's edge, keeping its leading spaces, rather than
  scrolling sideways out of sight.
- The header's trail stays on one line however deep the ticket: "All tickets › … › parent ›
  ticket", and on a phone "… › parent › ID". The "…" button opens the hidden steps as a list of
  links, which Escape, a press outside or a chosen step closes. A long name is cut with an
  ellipsis, the open ticket's last.
- The header says "Not live: reconnecting…" ("Not live" on a phone) once the event stream has
  been down for 2 s, until a stream opens. An edit that fails with no refusal while the board
  is not live says "Can't reach the server, and the change was not saved.", and goes when a
  stream opens or an edit works.
- A refused remove names the ticket: "TL-209 still has sub-tickets: remove or move them first."
  The message banner and the new-version banner lie over the top of the page, under the header
  (on a phone, at the top of the window), so nothing on the page moves when one shows or goes.
- Below 1000px wide, a ticket's details sit above its board, as on a phone: no resizer, a long
  description folds with "Show all", and the page scrolls as a whole, the open sidebar holding
  to the window over the header. From 700px the board keeps its four columns and the progress
  bar stays in the header. A card carried to the window's top or bottom edge scrolls the page
  there. The view of all tickets does not change.
- Where the page scrolls as a whole (a phone, and a ticket's view below 1000px), a column loads
  its next page only when the window comes near its end. Before, a ticket's view loaded every
  page of every column as it opened.
- The open ticket's own progress bar reads "10/48 done", with no ", all levels": a build on
  01/12/2026 added the words and the operator took them out the same day. Its name for screen
  readers and its hover text end at the last stage ("… 14 in backlog").
- A ticket is removed only from its own details, with the Remove button at their end, pressed
  twice: the first press turns it into a red "Remove?" for 4 s, and Escape, a press elsewhere,
  focus that leaves it or the end of the wait put it back. After the remove the page shows the
  parent's level, or all tickets for a top-level ticket, and Back skips the removed ticket. A
  ticket with sub-tickets is refused, named, and stays open. A double-click only turns it red.
  The cards have no trash icon any more.
- A card's pencil sits after its ID, in a room of its own kept while it is hidden, so it never
  covers the ID; the ID no longer fades while the card is hovered.
- The board pane no longer scrolls up and down to blank space when a card with comments lies
  far down a column's list: each column's list now holds the text in its cards that is only
  for screen readers, so only the list scrolls.
- After a change elsewhere, a column scrolled deep shows the change sooner: the page reads each
  column it had loaded past its first page again in one request (`listColumnFirst`, up to 2,000
  cards), beside the level read, not one request per page (TL-272). The browser lays out and
  paints only the card rows in sight; a row not yet drawn takes a one-line card's height until it
  shows, so the scroll bar's thumb can shift a little as such rows first show.
