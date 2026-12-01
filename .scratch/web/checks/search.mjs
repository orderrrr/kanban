// Checks the search and the ticket colours on the real server and a real
// build. On a phone the search fills the screen with its Close button and no
// line about keys; on a desktop it sits near the top, 640px wide, with no
// Close button. It finds by part word, by a word with one letter wrong, by ID
// and in a comment, and opens each; a comment on an older page opens with
// the comment marked and in sight. A search that stops at its cap says so
// under its results. A colour picked in the ticket's details
// tints its card in a second window, through `changed`, and None clears it.
// It saves screenshots of the tinted cards and the search at each size.
// Usage: node search.mjs chromium|zen <server binary> <build> <shots dir>
// It starts its own server on port $CHECK_PORT (4197 by default; a worker that
// runs checks beside others sets its own), on a new board in $CHECK_SCRATCH,
// never the operator's, and stops only that server.
// It exits with 1 when a check fails.
import { spawn } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, binary, build, shots] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-search');
const port = process.env.CHECK_PORT ?? '4197';
const origin = `http://localhost:${port}`;
refuseOperatorBoard(origin);
// The proposal the screenshots go beside: artboards A (the search) and C (the tints).
const mockup = pathToFileURL(join(import.meta.dirname, '../mockups/Search-and-colours.html')).href;

const report = [];
const check = (what, passed) => report.push(`${passed ? 'PASS' : 'FAIL'} ${what}`);

// An evaluate during a navigation throws; it counts as not yet true.
async function within(test) {
	const started = Date.now();
	while (Date.now() - started < 5000) {
		if (await page.evaluate(test).catch(() => false)) return true;
		await pause(50);
	}
	return false;
}

// Waits for what a step needs before it goes on, and ends the check when it
// does not come.
async function waitFor(test, what) {
	if (!(await within(test))) throw new Error(`no ${what}`);
}

// Sends one change to the server, as another client would, and gives its answer.
async function call(method, path, body) {
	const response = await fetch(`${origin}${path}`, {
		method,
		headers: { 'content-type': 'application/json' },
		body: JSON.stringify(body)
	});
	if (!response.ok) throw new Error(`${method} ${path}: ${response.status}`);
	return response.json();
}

// Seeds the board the checks search: a comment on an older page of comments
// (a page holds 50, so 11 more than a page are written), and tickets with
// colours for the screenshots.
async function seed() {
	const create = (name) => call('POST', '/api/tickets', { name, schedule: null, parent: null });
	await create('Nightly Backup script');
	await create('Paper tray');
	const notes = await create('Release notes');
	await call('POST', `/api/tickets/${notes.id}/comments`, {
		text: 'The walrus backup log is in the shared folder.'
	});
	for (let number = 1; number <= 60; number += 1) {
		await call('POST', `/api/tickets/${notes.id}/comments`, { text: `Note ${number}` });
	}
	const described = await create('Disk plan');
	await call('PUT', `/api/tickets/${described.id}/description`, {
		description: 'Keep one backup copy off site, and test a restore each month.'
	});
	await call('PUT', `/api/tickets/${described.id}/colour`, { colour: 'green' });
	const offsite = await create('Team offsite');
	await call('PUT', `/api/tickets/${offsite.id}/colour`, { colour: 'purple' });
}

// This finds the search box, in page JS.
const box = `document.getElementById('search-box')`;

// This finds the search's Close button, in page JS.
const closeButton = `document.querySelector('#search-dialog button[aria-label="Close the search"]')`;

// Opens the search with the Search button and types `query` in it; says
// whether results came.
async function search(query) {
	await page.evaluate(`document.querySelector('header button[aria-controls="search-dialog"]').click()`);
	if (!(await within(`!!document.getElementById('search-dialog')?.open`))) return false;
	await page.evaluate(
		`(() => { const box = ${box}; box.value = ${JSON.stringify(query)}; box.dispatchEvent(new Event('input', { bubbles: true })); })()`
	);
	return within(`document.querySelectorAll('#search-results [role="option"]').length > 0`);
}

// This gives what the first result shows: its ID, and the part and text of
// its first mark.
const firstResult = `(() => {
	const option = document.querySelector('#search-results [role="option"]');
	const marked = option.querySelector('mark');
	return JSON.stringify({
		id: option.querySelector('.id').textContent.trim(),
		where: marked === null ? '' : marked.closest('.name, .id, .where').classList[0],
		marked: marked?.textContent ?? ''
	});
})()`;

// This gives what the page shows of the open search, measured in the page.
const measure = `(() => {
	const dialog = document.getElementById('search-dialog');
	const shown = (element) => element !== null && element.getClientRects().length > 0;
	const box = dialog.getBoundingClientRect();
	const close = ${closeButton};
	return JSON.stringify({
		x: box.x, y: box.y, width: box.width, height: box.height,
		viewport: { width: innerWidth, height: innerHeight },
		close: shown(close ?? null),
		keys: shown(dialog.querySelector('.keys')),
		focus: document.activeElement?.id ?? ''
	});
})()`;

// This gives the focused box's ring and each box around it that clips it,
// measured in the page. The ring's outer edge lies `grow` outside the box,
// with the box's corner radii grown by as much. A headless Zen draws no ring
// (its window has no focus), so there the box's own edge is measured.
const ringClip = `(() => {
	const box = ${box};
	const style = getComputedStyle(box);
	const drawn = box.matches(':focus-visible') && style.outlineStyle !== 'none';
	const grow = drawn ? parseFloat(style.outlineOffset) + parseFloat(style.outlineWidth) : 0;
	const corners = ['TopLeft', 'TopRight', 'BottomRight', 'BottomLeft'];
	const radii = (element) => {
		const shape = getComputedStyle(element);
		return corners.map((corner) => parseFloat(shape['border' + corner + 'Radius']));
	};
	const bounds = box.getBoundingClientRect();
	const ring = {
		left: bounds.left - grow, top: bounds.top - grow,
		right: bounds.right + grow, bottom: bounds.bottom + grow,
		radii: radii(box).map((radius) => Math.max(0, radius + grow))
	};
	const clips = [];
	for (let element = box.parentElement; element !== null; element = element.parentElement) {
		if (getComputedStyle(element).overflow === 'visible') continue;
		const edge = element.getBoundingClientRect();
		clips.push({
			name: element.tagName.toLowerCase(),
			left: edge.left, top: edge.top, right: edge.right, bottom: edge.bottom,
			radii: radii(element)
		});
	}
	return JSON.stringify({ drawn, ring, clips });
})()`;

// Says whether the ring lies inside each clip: within its edges, and, at a
// corner the two share, rounded at least as much as the clip's corner.
function ringFits({ ring, clips }) {
	const near = (first, second) => Math.abs(first - second) < 0.5;
	return clips.every((clip) => {
		const inside = ring.left >= clip.left - 0.5 && ring.top >= clip.top - 0.5 &&
			ring.right <= clip.right + 0.5 && ring.bottom <= clip.bottom + 0.5;
		const shared = [
			near(ring.left, clip.left) && near(ring.top, clip.top),
			near(ring.right, clip.right) && near(ring.top, clip.top),
			near(ring.right, clip.right) && near(ring.bottom, clip.bottom),
			near(ring.left, clip.left) && near(ring.bottom, clip.bottom)
		];
		return inside && shared.every((corner, index) => !corner || ring.radii[index] >= clip.radii[index] - 0.5);
	});
}

// Brings what `selector` finds in the page into sight, and gives its centre
// as [x, y].
async function centreOf(selector) {
	const bounds = JSON.parse(
		await page.evaluate(`(() => {
			const element = document.querySelector(${JSON.stringify(selector)});
			element.scrollIntoView({ block: 'center' });
			return JSON.stringify(element.getBoundingClientRect());
		})()`)
	);
	return [bounds.x + bounds.width / 2, bounds.y + bounds.height / 2];
}

// This gives a card's background in the second window, in page JS.
const secondBackground = (id) => `(() => {
	const card = window.second?.document.querySelector('article[aria-label^="${id} "]');
	return card ? window.second.getComputedStyle(card).backgroundColor : '';
})()`;

mkdirSync(scratch, { recursive: true });
mkdirSync(shots, { recursive: true });
const database = join(scratch, `${browserName}-search.db`);
for (const suffix of ['', '-wal', '-shm']) rmSync(database + suffix, { force: true });
// A search reads at most this many rows of the index: low enough that "note"
// (the 60 notes on TL-3, in each pass) reaches it, and high enough that no
// other search here does.
const searchRows = 40;
const server = spawn(
	binary,
	['--db', database, '--port', port, '--web', build, '--search-rows', String(searchRows)],
	{ stdio: ['ignore', 'ignore', 'pipe'] }
);
try {
	await new Promise((resolve, reject) => {
		let text = '';
		const slow = setTimeout(() => reject(new Error('the server did not start in 10 s')), 10000);
		server.stderr.on('data', (chunk) => {
			text += chunk;
			if (!text.includes('listening on')) return;
			clearTimeout(slow);
			resolve();
		});
		server.once('exit', (code) => reject(new Error(`the server exited ${code}: ${text}`)));
	});
	await seed();
	await openBrowser(browserName, scratch);

	await page.setViewport(1440, 900);
	await page.navigate(mockup);
	for (const [artboard, heading] of [['search', 'A.'], ['tints', 'C.']]) {
		await page.evaluate(
			`[...document.querySelectorAll('h2')].find((h) => h.textContent.startsWith('${heading}')).scrollIntoView()`
		);
		await page.screenshot(join(shots, `${browserName}-mockup-${artboard}.png`));
	}

	for (const [size, width, height] of [
		['phone', 390, 844],
		['desktop', 1440, 900]
	]) {
		await page.setViewport(width, height);
		await page.navigate('about:blank');
		await page.navigate(`${origin}/`);
		await waitFor(`!!document.querySelector('header button[aria-controls="search-dialog"]')`, 'Search button');
		await page.screenshot(join(shots, `${browserName}-tints-${size}.png`));
		const found = await search('backup');
		check(`${size}: the Search button opens the search, and "backup" finds results`, found);
		if (!found) continue;
		await pause(300);
		const seen = JSON.parse(await page.evaluate(measure));
		check(`${size}: focus is in the box (${seen.focus})`, seen.focus === 'search-box');
		const clip = JSON.parse(await page.evaluate(ringClip));
		check(
			`${size}: the focused box's ${clip.drawn ? 'ring' : 'edge (no ring drawn)'} fits inside what clips it (${JSON.stringify(clip)})`,
			ringFits(clip)
		);
		if (width < 700) {
			check(
				`phone: the search fills the screen (${seen.width}x${seen.height} at ${seen.x},${seen.y})`,
				seen.x === 0 && seen.y === 0 && Math.abs(seen.width - seen.viewport.width) < 1 &&
					Math.abs(seen.height - seen.viewport.height) < 1
			);
			check('phone: it has its Close button', seen.close);
			check('phone: it has no line about keys', !seen.keys);
		} else {
			check(`desktop: it is 640px wide (${seen.width})`, Math.abs(seen.width - 640) < 1);
			check('desktop: it has no Close button', !seen.close);
			check('desktop: it has the line about keys', seen.keys);
		}
		await page.screenshot(join(shots, `${browserName}-search-${size}.png`));
		if (width < 700) {
			await page.evaluate(`${closeButton}.click()`);
			check('phone: Close closes it', await within(`!document.getElementById('search-dialog')`));
		}
	}

	// Each kind of match in a name or an ID is found, and Enter opens it.
	for (const [what, query, id, where, marked] of [
		['a part word', 'ackup', 'TL-1', 'name', 'ackup'],
		['a word with one letter wrong', 'nightky', 'TL-1', 'name', 'Nightly'],
		['an ID', 'TL-2', 'TL-2', 'id', 'TL-2']
	]) {
		await page.evaluate(`document.getElementById('search-dialog')?.close()`);
		await waitFor(`!document.getElementById('search-dialog')`, 'closed search');
		await page.evaluate(`location.hash = ''`);
		const found = await search(query);
		const first = found ? JSON.parse(await page.evaluate(firstResult)) : null;
		check(
			`${what}: "${query}" finds ${id} first, "${marked}" marked in its ${where} (${JSON.stringify(first)})`,
			first?.id === id && first.where === where && first.marked === marked
		);
		if (!found) continue;
		await page.evaluate(
			`${box}.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))`
		);
		check(
			`${what}: Enter opens ${id} and closes the search`,
			await within(`location.hash === '#${id}' && !document.getElementById('search-dialog')`)
		);
	}

	// A real click on its result opens a comment on an older page.
	await page.evaluate(`location.hash = ''`);
	const foundComment = await search('walrus');
	const comment = foundComment ? JSON.parse(await page.evaluate(firstResult)) : null;
	check(
		`a comment: "walrus" finds TL-3 first, marked in the comment (${JSON.stringify(comment)})`,
		comment?.id === 'TL-3' && comment.where === 'where' && comment.marked === 'walrus'
	);
	if (foundComment) {
		await page.clickAt(...(await centreOf('#search-results [role="option"]')));
		check(
			'a comment: a click opens TL-3 with its comments, reads the older page and marks the comment',
			await within(
				`location.hash === '#TL-3' && !!document.querySelector('.comment.marked') && document.querySelectorAll('.comment').length > 50`
			)
		);
		await pause(600);
		// The comments open at their newest end, so a list that overflows and
		// is not at that end has scrolled to the marked comment.
		const inSight = await page.evaluate(`(() => {
			const comment = document.querySelector('.comment.marked');
			if (comment === null) return false;
			const list = comment.closest('.list');
			const listBounds = list.getBoundingClientRect();
			const bounds = comment.getBoundingClientRect();
			const scrolled = list.scrollHeight > list.clientHeight &&
				list.scrollHeight - list.scrollTop - list.clientHeight > 1;
			return scrolled && bounds.top >= listBounds.top && bounds.bottom <= listBounds.bottom;
		})()`);
		check('a comment: the list scrolled to the marked comment, and it is in sight', inSight);
		check('a comment: its mark goes again', await within(`!document.querySelector('.comment.marked')`));
	}

	// A search that reaches the cap shows what it found, and one quiet line
	// under it; one that does not reach it has no such line.
	const cappedLine = `[...document.querySelectorAll('#search-dialog .note')].some((note) => note.textContent.trim() === 'Showing the newest matches only')`;
	await page.evaluate(`document.getElementById('search-dialog')?.close()`);
	await waitFor(`!document.getElementById('search-dialog')`, 'closed search');
	const foundNotes = await search('note');
	const notes = foundNotes ? JSON.parse(await page.evaluate(firstResult)) : null;
	check(
		`the cap: "note" finds TL-3 first (${JSON.stringify(notes)}), and says "Showing the newest matches only"`,
		notes?.id === 'TL-3' && (await within(cappedLine))
	);
	await page.screenshot(join(shots, `${browserName}-search-capped.png`));
	await page.evaluate(
		`(() => { const box = ${box}; box.value = 'walrus'; box.dispatchEvent(new Event('input', { bubbles: true })); })()`
	);
	check(
		'the cap: "walrus" does not reach it, and has no such line',
		await within(`${firstResult}.includes('TL-3') && !(${cappedLine})`)
	);
	await page.evaluate(`document.getElementById('search-dialog')?.close()`);

	// A real click opens a second window, as a page may open a window only on
	// a click; the click does nothing else.
	await page.evaluate(`location.hash = '#TL-1'`);
	await waitFor(`!!document.querySelector('input[aria-label="Blue"]')`, 'colour row on TL-1');
	await page.evaluate(`window.addEventListener('click', (event) => {
		event.preventDefault();
		event.stopPropagation();
		window.second = open('${origin}/', 'second', 'width=1000,height=700');
	}, { capture: true, once: true })`);
	await page.clickAt(...(await centreOf('fieldset.colours legend')));
	check(
		'a second window shows the top level',
		await within(`!!window.second?.document.querySelector('article[aria-label^="TL-1 "]')`)
	);
	// A change from another client that the second window shows says its
	// event stream is open, so what it shows after this comes through `changed`.
	await call('PUT', '/api/tickets/TL-2/name', { name: 'Paper trays' });
	await waitFor(
		`!!window.second?.document.querySelector('article[aria-label^="TL-2 Paper trays"]')`,
		'rename in the second window'
	);

	// Blue and then None are picked in the details, and the second window
	// shows each.
	await page.clickAt(...(await centreOf('label:has(input[aria-label="Blue"])')));
	check(
		'colour: Blue tints TL-1 in the second window through `changed` (#ddf4ff)',
		await within(`${secondBackground('TL-1')} === 'rgb(221, 244, 255)'`)
	);
	await page.clickAt(...(await centreOf('label:has(input[aria-label="None"])')));
	check(
		'colour: None clears it in the second window through `changed` (#fff)',
		await within(`${secondBackground('TL-1')} === 'rgb(255, 255, 255)'`)
	);
	await page.evaluate(`window.second?.close()`);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	console.log(`[${browserName}]\n` + report.join('\n'));
	if (report.some((line) => !line.startsWith('PASS'))) process.exitCode = 1;
	page.close?.();
	server.kill();
	process.exit();
}
