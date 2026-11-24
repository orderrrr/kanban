# UI audit of the board (24/11/2026)

Asked by the operator through work-kanban, while M19 is on hold. No code was changed.

## How it was checked

- The page as built at M18 (`web/build`), served by the kanban server.
- To leave the operator's board untouched, the agent copied it (`sqlite3 .backup`) and ran a second server on the copy (port 4192). On the copy only, it added test data: cards in each column, dates (one overdue), three sub-tickets under TL-6 for a progress bar, and four comments under TL-3 (one long, one on a sub-ticket).
- Headless Chromium (CDP), at 1440×900 (`desktop-*`) and 390×844 (`phone-*`, mobile mode). The screenshots are in [`ui-audit/`](ui-audit/):
  - `01-top`: the top level (one card, three empty columns)
  - `02-ticket-view`, `03-ticket-view-full`: TL-3, a long description, in the window and the whole page
  - `04-ticket-with-subtickets`: TL-6, with dates, overdue, three sub-tickets
  - `05-comments-open`: TL-3 with the sidebar open
  - `06-card-editor`, `07-view-name-editor`, `08-description-editor`, `09-new-ticket-line`: the in-place editors
  - `10-drag-in-progress` (desktop): a card carried from To do over In progress
  - `11-keyboard-focus` (desktop): after six presses of Tab
- Not checked: Zen (the operator's browser), touch input, and the window edges while dragging (auto-scroll).

## Problems found

Each row ends with how M19 (the UI pass) dealt with it (24/11/2026).

Size: **S** is under a day of work, with its tests; **M** is one to three days; **L** is more. "M19" marks a problem whose fix changes a component that M19's plan also rewrites (`Board`, `Column`, `TicketCard`, `Comments`, or `TicketView`'s data).

| # | Where | What is wrong | Screenshot | Proposed fix | Size | M19 |
|---|---|---|---|---|---|---|
| U1 | Ticket view | A long description pushes the sub-ticket board off the screen. On TL-3 the board starts about 1,150px down on desktop and 2,200px down on a phone; the page is 2,406px and 3,071px high. To drag or open a sub-ticket, the operator scrolls past the whole description first. | `desktop-02`, `desktop-03`, `phone-02`, `phone-03` | Show the description folded to its first 6 lines with "Show all" (and "Show less"), so the board starts near the top of the window. Unfolded, it is the same as now. | S | no. Fixed in M19.6 and M19.8: the details sit beside the board; a description folds only on a phone. |
| U2 | Ticket view, wide screens | The description is capped at 70 characters a line (`Description.svelte`, `max-width: 70ch`), so on 1440px about 55% of the width to its right stays empty, while the text runs down the page. | `desktop-02` | Put the ticket's details (name, dates, description) and the board side by side above about 1200px: details in a left panel of about 420px that scrolls on its own, the board on the right. Below that width, keep them stacked, with U1's folding. | M | yes (`TicketView`). Fixed in M19.6 (the two panes) and M19.6a (the panel's width). |
| U3 | Description and comments | Markdown shows as raw text: `**bold**` and backticks stay as typed. The board's own plans are written in Markdown, so long descriptions are hard to read. | `desktop-02`, `desktop-04`, `phone-04` | Show a small, safe subset of Markdown: bold, italic, inline code, code blocks, lists, headings and links. No raw HTML ever reaches the page. The text is still stored and edited as plain text. See decision 1. | M | no. Fixed in M19.1 to M19.3 (Markdown), and in comments in M19.12. |
| U4 | Ticket view | "Not scheduled" shows under the name when a ticket has no dates. It is noise on most tickets and reads like a warning. | `desktop-02`, `phone-02` | Show nothing when there are no dates; the pencil already offers "Edit name and dates". | S | no. Fixed in M19.7 (the meta line). |
| U5 | Trail | The trail shows IDs only ("All tickets › TL-2 › TL-3"); the names are only in a tooltip. On deeper levels the operator cannot tell where they are. | `desktop-04`, `phone-04` | Show each step's name, cut to about 20 characters with an ellipsis, and the ID after it in grey. M19's `getLevel` gives the trail's names, so this fits M19. | S | no (fits M19's data). Fixed in M19.4 (the header: names with IDs). |
| U6 | Every view | The heading "Ticket Board" takes the first line of every view, and the browser tab is always "Ticket Board", so several open tabs look the same. | `desktop-01`, `desktop-02` | Make the tab title the open ticket's name ("M19: level reads – Board"), and fold the heading into the trail's line ("Board › Kanban › M19…"), which gives a line back to the board. | S | no. Fixed in M19.4 (the header) and M19.5 (the tab title). |
| U7 | Sidebar, desktop | The comments sidebar lies over the board. With it open, Done is hidden and In progress is cut in half, and the board does not reflow. | `desktop-05` | On screens wider than about 1100px, give the sidebar its own space: the board narrows beside it (its columns already scroll sideways when they do not fit). On narrow screens keep it over the board. | M | yes (`TicketView`, `Comments`). Changed in M19.12: the sidebar stays over the board, as the approved mockup has it, now below the header and closed by a press outside. |
| U8 | Sidebar | A comment on a sub-ticket is marked only with its ID ("TL-6"), and a comment on the open ticket has no mark, so the operator cannot tell at a glance what each comment is about. | `desktop-05`, `phone-05` | Mark each comment from a sub-ticket with its name and ID ("Started on the shapes. · M19.3: level shapes, TL-6"); leave the open ticket's own comments unmarked. | S | yes (`Comments`). Fixed in M19.12 ("on <name> <ID>"). |
| U9 | Cards | The progress bar has no text; the counts show only on hover. A bar all in one stage (TL-2: all To do) reads like a plain coloured line. | `desktop-01`, `desktop-04` | Add a short count beside the bar, "3/20 done". | S | yes (`TicketCard`; M19 changes where progress comes from). Fixed in M19.10 ("d/t done"). |
| U10 | Cards | A card does not show that a ticket has comments or a description, so the operator opens tickets to find out. | `desktop-04` | Add a small comment count to the card when there are comments (M19's `TicketCard` gives `commentCount`). A description mark is optional. | S | yes (`TicketCard`). Fixed in M19.10 (the comment count). |
| U11 | Phone board | The four columns sit side by side at 300px each, so a phone shows one column with the next one's header cut off at the right edge. Nothing shows which column is in view, and sideways scrolling stops anywhere, often between two columns (`phone-06`). | `phone-01`, `phone-04`, `phone-06` | Snap the sideways scroll to whole columns (`scroll-snap`), and add a row of four stage tabs at the top that shows and changes the column in view. | M | yes (`Board`, `Column`). Fixed in M19.13 (stage tabs, one stage at a time). |
| U12 | Phone, card editor | The card's editor is wider than the card: the name box and the date row run past its right edge, and the clear-dates "×" is cut off. | `phone-06` | Let the date row wrap onto two lines, and make the name box fit the card. | S | yes (`TicketCard`'s editor). Fixed in M19.14 (the card editor's date row wraps). |
| U13 | Description editor | The box grows to the whole text (over 2,000px on TL-3), so the board and anything below it go off the screen while editing. Nothing on screen says how to save or cancel (Cmd and Enter, Escape, or leaving the box). | `desktop-08`, `phone-08` | Give the box a maximum height of about 60% of the window, scrolling inside it, and put a one-line hint under it: "Cmd+Enter saves · Esc cancels". | S | no. Fixed in M19.9 (60% of the window, the hint). |
| U14 | Empty columns | An empty column shows only its header on a tall grey panel; the board gives no sign that a card can be dropped there. | `desktop-01` | Show "No tickets" in grey at the top of an empty column; while carrying a card, the drop gap already shows. | S | yes (`Column`). Fixed in M19.11 ("No tickets"). |
| U15 | Cards | Each card spends a whole line on its ID above the name. With 16 cards in Backlog, about one card in five is ID lines. | `desktop-03` | Optional: put the ID on the same line as the name, at the right, in grey. A matter of taste; the operator may prefer it as it is. | S | yes (`TicketCard`). Fixed in M19.10 (the ID beside the name). |

Checked and found fine:
- **Keyboard focus** is visible on every control reached (`desktop-11`: the pencil on TL-8 has a clear outline), and the edit and remove buttons appear on focus as well as on hover.
- **Dragging** shows the carried card, a dashed gap where it will land, and the live counts (`desktop-10`).
- **The name and dates editors** sit in place and show the dates in the operator's format (`desktop-06`, `desktop-07`).
- **The sidebar on a phone** takes the whole screen, which is right at that width (`phone-05`).
- **The overdue mark** (red border and "Overdue") is clear (`desktop-04`).

## Proposed UI milestone, by value to the operator

1. **The ticket view fits the screen** (U1, U13, U4): fold long descriptions, cap the editor's height, and drop "Not scheduled". This fixes the reported problem with the smallest change, and none of it touches M19's components. Size: S + S + S.
2. **Markdown in descriptions and comments** (U3): the board's plans become readable. No M19 overlap. Size: M. Needs decision 1.
3. **Where am I** (U5, U6): names in the trail, the ticket's name in the tab, one line given back to the board. U5 fits M19's trail data. Size: S + S.
4. **Use the wide screen** (U2, U7): details beside the board, and the sidebar beside the board instead of over it. Marked M19: both change `TicketView` and the sidebar's frame, which M19 changes too. Size: M + M.
5. **Cards say more** (U9, U10, U8): progress as text, a comment count, and named comment marks in the sidebar. Marked M19: they use M19's card data (`progress`, `commentCount`) and change `TicketCard` and `Comments`. Size: S + S + S.
6. **Phone board** (U11, U12, U14): whole-column snapping, stage tabs, the editor that fits, empty-column text. Marked M19: they change `Board` and `Column`, which M19 rewrites for paging. Size: M + S + S.
7. **Optional** (U15): the ID beside the name.

Suggested order with M19 (for the operator to decide):
- Groups 1 to 3 can go before M19: they are small, they fix what the operator reported, and they do not touch what M19 rewrites.
- Groups 4 to 6 fit best after M19, or folded into M19's items 11 to 14. Done before M19, they would be done again when M19 changes the same components' data.

## Decisions for the operator

1. **How to show Markdown.** Recommended: a small Markdown renderer written in the project for the subset in U3, which turns text into page elements and never inserts HTML.
   - No new package (Web 8.1), and no HTML is ever inserted, so text from the server cannot run script.
   - The cost is about 150 lines and their tests; anything outside the subset (tables, images) shows as typed.
   - The other choice: a Markdown package with an HTML sanitiser. It covers all of Markdown, but it adds two dependencies and HTML insertion that must stay sanitised.
2. **Order with M19.** Recommended: the UI groups 1 to 3 as a short milestone now, then M19, then groups 4 to 6 as a second UI milestone (or inside M19's items 11 to 14).
3. **U15** (the ID beside the name) is taste: keep or change.
