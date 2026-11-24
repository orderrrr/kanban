// Fills an empty board, through the HTTP API, with the approved mockup's
// content: Kanban TL-2, its ticket TL-3 "M19: level reads" and TL-3's
// sub-tickets in the mockup's stages, with their progress and comments.
// Usage: node mockup-board.mjs <origin of a server with an empty board>
import { refuseOperatorBoard } from './guard.mjs';

const [origin] = process.argv.slice(2);
refuseOperatorBoard(origin);

async function call(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	if (!answer.ok) throw new Error(`${method} ${path}: ${answer.status} ${await answer.text()}`);
	const text = await answer.text();
	return text ? JSON.parse(text) : null;
}

// Makes a ticket under `parent` and puts it at the end of `column`.
async function make(name, parent, column = 'backlog') {
	const ticket = await call('POST', '/api/tickets', { name, schedule: null, parent });
	if (column !== 'backlog') {
		const level = await call('GET', `/api/levels/${parent ?? 'top'}`);
		const index = level.columns[column].cards.length;
		await call('PUT', `/api/tickets/${ticket.id}/place`, { column, index });
	}
	return ticket.id;
}

const top = await call('GET', '/api/levels/top');
if (Object.values(top.columns).some((column) => column.cards.length > 0)) {
	throw new Error(`refused: the board at ${origin} is not empty`);
}

await make('Ticket board', null, 'done');
const kanban = await make('Kanban', null, 'in_progress');
const reads = await make('M19: level reads', kanban, 'in_progress');
await call('PUT', `/api/tickets/${reads}/description`, {
	description:
		'The page reads only the level it shows, a page at a time, so a board of 1,000,000 tickets opens as fast as a small one. `Api` gains `getLevel`, `listColumn` and a paged `listComments`, in the fake and over HTTP.\n\nDone when `npm run check`, `npm test` and `zig build test` pass. A level with **5,000 tickets** in one column opens with 50 cards and the count 5,000. Scrolling loads further pages to the end.'
});
const done = ['M19.1: new limits', 'M19.2: seed cleanup', 'M19.3: page types'];
const ids = {};
for (const name of done) ids[name] = await make(name, reads, 'done');
ids.getLevel = await make('M19.4: getLevel in fake', reads, 'in_progress');
await make('M19.5: listColumn in fake', reads, 'done');
ids.paged = await make('M19.6: paged comments', reads, 'todo');
await make('M19.7: HTTP level reads', reads, 'todo');
ids.contract = await make('M19.8: contract reads', reads, 'todo');
for (const name of [
	'M19.9: comment pages',
	'M19.10: level state',
	'M19.11: board on cards',
	'M19.12: page reads level',
	'M19.13: load on scroll'
]) {
	await make(name, reads);
}
// Progress under two cards, as the mockup shows: 3/8 and 1/4 done.
const stages = (spread) => Object.entries(spread).flatMap(([column, count]) => Array(count).fill(column));
let part = 1;
for (const column of stages({ done: 3, in_progress: 1, todo: 2, backlog: 2 })) {
	await make(`Part ${part++}`, ids.getLevel, column);
}
for (const column of stages({ done: 1, todo: 2, backlog: 1 })) {
	await make(`Part ${part++}`, ids.contract, column);
}
await call('POST', `/api/tickets/${ids['M19.1: new limits']}/comments`, { text: 'Limits agreed.' });
await call('POST', `/api/tickets/${ids.paged}/comments`, { text: 'Pages of 50, newest first.' });
await call('POST', `/api/tickets/${ids.getLevel}/comments`, { text: 'Started on the shapes.' });
await call('POST', `/api/tickets/${ids.getLevel}/comments`, { text: 'Counts match the **fake**.' });
console.log(`filled: Kanban ${kanban}, level reads ${reads}`);
