# M21b: the decisions pane against the mockup, in Chromium and Zen (25/11/2026)

The record for item 39 of [the M21b ticket](../../server/issues/11-m21b-decisions.md).

## How it was checked

- **Script:** [`decisions.mjs`](../checks/decisions.mjs) at commit 1c18225, on a server binary
  (`zig build -Doptimize=ReleaseSafe`) and a `npm run build` made in a clean, detached worktree
  of that commit. Each size runs on a new board on port 4194, never the operator's board on
  4180.
- **Browsers:** headless Chromium and headless Zen, at 1440×900 and at 390×844.
- **Two pages:** the main page opens a second window on the same level, at the same size, with
  a real click, so the second page has its own event stream. An iframe cannot do this: the
  server refuses to be framed (`X-Frame-Options: DENY`, `frame-ancestors 'none'`).
- **Steps:** the second page's pane is open before anything is asked. An agent asks two
  questions through MCP (`ask_decision`): one two levels below the M21.7 card, one on the
  M21.5 card. The header count, the card lines and the second page's open pane show them in
  both pages with no reload. The operator decides one by an option and one by an "Other"
  answer, with the real pointer, and the count drops in both pages; the Decided tab shows the
  answers chosen. An agent records its own decision (`record_decision`), which shows under
  Decided with Reopen. Reopen moves it back to Open in both pages.
- **Result:** 42 of 42 checks pass in each browser (21 at each size).
- **The mockup:** drawn with [`mockup-runtime.js`](../checks/mockup-runtime.js), as in M19.

## Screenshots

- Side by side: [`side-desktop-chromium.png`](side-desktop-chromium.png) and
  [`side-desktop-zen.png`](side-desktop-zen.png) (the page, then the mockup);
  [`side-phone.png`](side-phone.png) (the level's pane and the Decided tab, Chromium then Zen).
- Each step, for each browser and size: `<browser>-<size>-1-card-scope.png`, `-2-level-pane`,
  `-3-decided`, `-4-reopened`.

The two browsers draw the pane the same way.

## Differences from the mockup

Each one is fixed or agreed.

1. **The details panel on the left, and the cards' look.** The page keeps its layout from M19
   (the approved M19 mockup); the decisions mockup draws a plainer board. Agreed in M19.
2. **Times carry the year** ("25/11/2026 14:50", where the mockup has "25/11 09:12"). Decided
   in item 35: the pane uses the page's time format, as the comments do.
3. **The mockup's title and questions look plain, its ticket links grey, and its Other box
   empty.** This comes from the stand-in renderer, which makes elements with upper-case tag
   names, so the browser's own styles for `h2`, `h3`, `a` and `textarea` do not apply. The
   mockup's source has a bold title and questions, blue links and a text box, as the page has.
   Not a difference.
4. **The options fit inside their card.** In the mockup's source they reach past its right
   edge (a width of 100% plus padding). Fixed in the page.
5. **The Other box grows with its text**, as the comment box does: it starts one line high,
   grows to a limit, then scrolls, with no drag handle (`resize: none`, as the mockup has). The
   mockup's box stays one line high. Decided for the operator by the communication agent on
   25/11/2026, in place of a drag handle; both boxes share `fitToText`.
6. **Reopen shows on every decided decision**, the operator's own included; the mockup shows
   it on agent-made ones only. The operator's decision 1.
7. **The card line covers the card's ticket and every ticket below it, and opens the pane on
   that ticket**, titled "Decisions · <name> <ID>"; the mockup opens the level's pane. The
   operator's decision 3.
8. **After a reopen, the pane stays on Decided**, and the decision leaves it with the server's
   read; the mockup jumps to Open. The operator's choice: no local tab move (Web 4.1).
9. **On a phone the pane covers the whole screen, header included**, as the comments sidebar
   does since M19; the operator closes it to reach the header's button. The mockup has no
   phone artboard.
10. **On a touch screen, Reopen and "Use this answer" are 44px high**, as the options and the
    card line are. Fixed in this item. The headless browsers are not touch screens
    (`hover: none` does not apply), so the screenshots show the mouse size; the rule is the
    one the card line uses.
11. **The disk question's ticket reads "on Free space TL-12"**, where the mockup's reads "on
    M21.7: file cache and disk check TL-80". The check asks it two levels below the M21.7 card
    on purpose, to show the card line counts tickets below. A difference in data, not in
    layout.
