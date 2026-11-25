// Loads the page again from the server. It is a module of its own so tests
// can stand in for it, as jsdom cannot load a page again.
export function reloadPage(): void {
	location.reload();
}
