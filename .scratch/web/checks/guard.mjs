// The checks that write make and remove tickets, so they refuse the
// operator's board, which the server serves on port 4180.
export function refuseOperatorBoard(origin) {
	if (new URL(origin).port === '4180') {
		throw new Error(`refused: ${origin} is the operator's board; use a copy`);
	}
}
