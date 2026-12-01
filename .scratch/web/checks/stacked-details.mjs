// Checks a ticket's view at each layout width:
// - at 1440 px the details sit beside the board, with the resizer, and only
//   the panes scroll;
// - at 990 and 750 px the details sit above the board, with no resizer, the
//   board takes the whole width with its four columns, the description
//   folds, the progress bar and the trail stay in a one-line header, the
//   colour row is in the details, the page scrolls as a whole (not the
//   columns' lists and never sideways), and an open sidebar holds to the
//   window as the page scrolls;
// - at 390 px (a phone) the details sit above the board under stage tabs;
// - the view of all tickets at 750 px is as before: the page does not scroll.
// Usage: node stacked-details.mjs chromium|zen <origin>
// It makes a probe ticket with sub-tickets at the top level and removes them,
// so run it against a copy of the board, never the operator's. Profiles and
// screenshots go in $CHECK_SCRATCH.
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';
import { refuseOperatorBoard } from './guard.mjs';

const [browserName, origin] = process.argv.slice(2);
refuseOperatorBoard(origin);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-stacked-details');

async function call(method, path, body) {
	const answer = await fetch(origin + path, {
		method,
		headers: body === undefined ? {} : { 'content-type': 'application/json' },
		body: body === undefined ? undefined : JSON.stringify(body)
	});
	if (!answer.ok) throw new Error(`${method} ${path}: ${answer.status}`);
	const text = await answer.text();
	return text ? JSON.parse(text) : null;
}

const report = [];
const check = (what, ok, detail = '') => {
	report.push(`${ok ? 'PASS' : 'FAIL'} ${what}${detail ? ` (${detail})` : ''}`);
};

// What the page shows, measured in one go.
const measure = () =>
	page.evaluate(`(() => {
		const box = (element) => {
			if (element === null) return null;
			const rect = element.getBoundingClientRect();
			return { left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom, height: rect.height };
		};
		const details = document.querySelector('section[aria-label="Ticket details"]');
		const header = document.querySelector('header');
		const lists = [...document.querySelectorAll('[data-column] > ul')];
		const page = document.documentElement;
		return {
			// The window's width less a scroll bar, which shows once the page scrolls.
			width: page.clientWidth,
			details: box(details),
			board: box(document.querySelector('.board')),
			header: box(header),
			trail: box(document.querySelector('nav[aria-label="Where you are"]')),
			resizer: document.querySelector('[role="separator"]') !== null,
			columns: document.querySelectorAll('[data-column]').length,
			tabs: document.querySelector('[role="tablist"]') !== null,
			folded: [...(details?.querySelectorAll('button') ?? [])].some((button) => button.textContent.trim() === 'Show all'),
			headerProgress: header?.querySelector('[role="progressbar"]') !== null,
			colourInDetails: details?.querySelector('fieldset input[type="radio"]') !== null,
			pageScrolls: page.scrollHeight > innerHeight,
			pageSideways: page.scrollWidth > innerWidth,
			listsScroll: lists.some((list) => list.scrollHeight > list.clientHeight + 1)
		};
	})()`);

async function openAt(path, width, height) {
	await page.setViewport(width, height);
	await page.navigate('about:blank');
	await page.navigate(`${origin}/${path}`);
	await pause(1000);
}

const made = [];

try {
	const description = Array.from(
		{ length: 12 },
		(_, at) => `Paragraph ${at + 1} of a description long enough to fold.`
	).join('\n\n');
	const probe = await call('POST', '/api/tickets', {
		name: 'Stacked details probe',
		schedule: { start: '2026-12-01', due: '2026-12-19' },
		parent: null
	});
	made.push(probe.id);
	await call('PUT', `/api/tickets/${probe.id}/description`, { description });
	await call('PUT', `/api/tickets/${probe.id}/colour`, { colour: 'blue' });
	// 16 in each stage: more than a window of each.
	for (const column of ['backlog', 'todo', 'in_progress', 'done']) {
		for (let index = 0; index < 16; index++) {
			const ticket = await call('POST', '/api/tickets', {
				name: `${column} ${index + 1}`,
				schedule: null,
				parent: probe.id
			});
			made.unshift(ticket.id);
			await call('PUT', `/api/tickets/${ticket.id}/place`, { column, index });
		}
	}
	await openBrowser(browserName, scratch);

	// 1440 px: beside the board, as before.
	await openAt(`#${probe.id}`, 1440, 900);
	const wide = await measure();
	check('1440: the details sit beside the board', wide.details.right <= wide.board.left, `${wide.details.right} / ${wide.board.left}`);
	check('1440: the resizer shows', wide.resizer);
	check('1440: the description does not fold', !wide.folded);
	check('1440: the page does not scroll, the lists do', !wide.pageScrolls && wide.listsScroll, `page ${wide.pageScrolls}, lists ${wide.listsScroll}`);
	const headerHeight = wide.header.height;

	for (const width of [990, 750]) {
		await openAt(`#${probe.id}`, width, 900);
		const mid = await measure();
		check(`${width}: the details sit above the board`, mid.details.bottom <= mid.board.top, `${mid.details.bottom} / ${mid.board.top}`);
		check(`${width}: the details take the whole width`, mid.details.left === 0 && mid.details.right === mid.width, `${mid.details.left} to ${mid.details.right}`);
		check(`${width}: no resizer`, !mid.resizer);
		check(`${width}: the board has four columns and no stage tabs`, mid.columns === 4 && !mid.tabs, `${mid.columns} columns`);
		check(`${width}: the board takes the width, inside the margin`, mid.board.left <= 20 && mid.board.right >= mid.width - 20, `${mid.board.left} to ${mid.board.right}`);
		check(`${width}: the description folds`, mid.folded);
		check(`${width}: the progress bar stays in the header`, mid.headerProgress);
		check(`${width}: the colour row is in the details`, mid.colourInDetails);
		check(`${width}: the header is one line, as high as at 1440`, mid.header.height === headerHeight, `${mid.header.height} / ${headerHeight}`);
		check(`${width}: the page scrolls as a whole, not the lists`, mid.pageScrolls && !mid.listsScroll);
		check(`${width}: the page does not scroll sideways`, !mid.pageSideways);
		await page.screenshot(join(scratch, `mid-fixture-${width}-${browserName}.png`));

		// The sidebar holds to the window when the page scrolls under it.
		const opened = await page.evaluate(`(() => { const button = document.querySelector('header button[aria-label="Decisions"]'); button?.click(); return button !== null; })()`);
		if (!opened) throw new Error('no Decisions button in the header');
		await pause(800);
		await page.evaluate('scrollTo(0, 600)');
		await pause(300);
		const sidebar = await page.evaluate(`(() => { const aside = document.querySelector('aside'); if (aside === null) return null; const rect = aside.getBoundingClientRect(); return { top: rect.top, bottom: rect.bottom, left: rect.left, scrollY }; })()`);
		check(
			`${width}: the decisions sidebar holds to the window after a scroll`,
			sidebar !== null && sidebar.top === 0 && sidebar.bottom === 900 && sidebar.scrollY > 0,
			JSON.stringify(sidebar)
		);
		await page.screenshot(join(scratch, `mid-decisions-${width}-${browserName}.png`));
	}

	// 390 px: a phone, as before.
	await openAt(`#${probe.id}`, 390, 844);
	const phone = await measure();
	check('390: the details sit above the board', phone.details.bottom <= phone.board.top);
	check('390: stage tabs, one column', phone.tabs && phone.columns === 1, `${phone.columns} columns`);
	check('390: the progress bar is not in the header', !phone.headerProgress);
	check('390: the description folds', phone.folded);
	check('390: the page scrolls, not sideways', phone.pageScrolls && !phone.pageSideways);

	// All tickets at 750 px: as before, the page does not scroll.
	await call('PUT', `/api/tickets/${probe.id}/place`, { column: 'todo', index: 0 });
	await openAt('', 750, 400);
	const top = await measure();
	check('750, all tickets: the page does not scroll', !top.pageScrolls, `page scrolls: ${top.pageScrolls}`);
} catch (error) {
	report.push(`ERROR ${error.message}`);
} finally {
	// A ticket already gone is what the clean-up wants, so a refused remove is fine.
	for (const id of made) await call('DELETE', `/api/tickets/${id}`).catch(() => {});
	console.log(`[${browserName}]\n` + report.join('\n'));
	page.close?.();
	process.exit();
}
