// The page is laid out for a phone in a window up to 699px wide: the details
// panel sits above the board, and the board shows one stage at a time. This
// is the one media query the script asks, through Svelte's `MediaQuery`, so
// it agrees with the style sheets' `@media (max-width: 699px)` rules at every
// width, fractional ones under zoom included. CSS cannot import it, so those
// rules repeat it.
export const phoneQuery = '(max-width: 699px)';
