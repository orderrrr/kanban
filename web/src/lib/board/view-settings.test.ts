import { describe, expect, it } from 'vitest';
import type { ViewSettingsStorage } from './view-settings';
import { readPanelWidth, savePanelWidth, viewSettingsKey } from './view-settings';

// A stand-in for `localStorage`, which can be told to throw.
class MemoryStorage implements ViewSettingsStorage {
	items = new Map<string, string>();
	failing = false;

	getItem(key: string): string | null {
		if (this.failing) throw new Error('storage is off');
		return this.items.get(key) ?? null;
	}

	setItem(key: string, value: string): void {
		if (this.failing) throw new Error('storage is full');
		this.items.set(key, value);
	}
}

describe('the saved panel width', () => {
	it('reads back what was saved', () => {
		const storage = new MemoryStorage();
		savePanelWidth(520, () => storage);
		expect(readPanelWidth(() => storage)).toBe(520);
	});

	it('gives 400px when nothing is saved', () => {
		expect(readPanelWidth(() => new MemoryStorage())).toBe(400);
	});

	it.each([
		['not JSON', 'nope'],
		['not an object', '7'],
		['a width that is not a number', '{"panelWidth":"wide"}'],
		['a width that is not a whole number', '{"panelWidth":400.5}'],
		['a width below the narrowest', '{"panelWidth":100}'],
		['no width', '{}']
	])('gives 400px for a saved value that is %s', (_why, saved) => {
		const storage = new MemoryStorage();
		storage.items.set(viewSettingsKey, saved);
		expect(readPanelWidth(() => storage)).toBe(400);
	});

	it('gives 400px when storage cannot be read, and saves nothing when it cannot be written', () => {
		const storage = new MemoryStorage();
		storage.failing = true;
		expect(readPanelWidth(() => storage)).toBe(400);
		expect(() => savePanelWidth(520, () => storage)).not.toThrow();
	});

	it('gives 400px when the browser blocks storage outright', () => {
		const blocked = (): ViewSettingsStorage => {
			throw new Error('storage is blocked');
		};
		expect(readPanelWidth(blocked)).toBe(400);
		expect(() => savePanelWidth(520, blocked)).not.toThrow();
	});

	it('takes the narrowest width, and gives 400px for one below it', () => {
		const storage = new MemoryStorage();
		storage.items.set(viewSettingsKey, '{"panelWidth":280}');
		expect(readPanelWidth(() => storage)).toBe(280);
		storage.items.set(viewSettingsKey, '{"panelWidth":279}');
		expect(readPanelWidth(() => storage)).toBe(400);
	});
});
