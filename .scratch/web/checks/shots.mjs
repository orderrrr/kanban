// Takes screenshots of the board in one browser, for comparing with the
// mockup. Each view is a name, a size and an address on the board.
// Usage: node shots.mjs chromium|zen <origin> <out dir> <views.json>
// views.json: [{ "name", "width", "height", "hash", "action"?: "<page JS run first>" }]
// It only reads the board. Profiles go in $CHECK_SCRATCH (default: a folder
// in the system's temp directory).
import { mkdirSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { openBrowser, page, pause } from './browser.mjs';

const [browserName, origin, out, viewsFile] = process.argv.slice(2);
const scratch = process.env.CHECK_SCRATCH ?? join(tmpdir(), 'kanban-shots');
const views = JSON.parse(readFileSync(viewsFile, 'utf8'));
mkdirSync(out, { recursive: true });

try {
	await openBrowser(browserName, scratch);
	for (const view of views) {
		await page.setViewport(view.width, view.height);
		await page.navigate('about:blank');
		await page.navigate(`${origin}/${view.hash}`);
		await pause(800);
		if (view.action) {
			await page.evaluate(view.action);
			await pause(500);
		}
		const file = join(out, `${browserName}-${view.name}.png`);
		await page.screenshot(file);
		console.log('shot', file);
	}
} catch (error) {
	console.log(`ERROR ${error.message}`);
} finally {
	page.close?.();
	process.exit();
}
