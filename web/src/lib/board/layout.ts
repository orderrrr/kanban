// The page's layout changes at two widths. The script asks these media
// queries through Svelte's `MediaQuery`, so it agrees with the style sheets'
// `@media` rules at every width, fractional ones under zoom included. CSS
// cannot import them, so those rules repeat them.

// Up to 699px the page is laid out for a phone: the board shows one stage at
// a time under its stage tabs, the page scrolls as a whole on every view, the
// progress bar sits under the ticket's name, and the buttons are 44px targets.
export const phoneQuery = '(max-width: 699px)';

// Up to 999px a ticket's details sit above its board, with no resizer, and
// the page scrolls as a whole, not each column's list; the description folds
// to three lines, and the sidebars hold to the window. From 700px the board
// keeps its four columns, and the view of all tickets does not change.
export const stackedQuery = '(max-width: 999px)';
