// Test-only: the two `Api`s the contract suite runs against. Each target
// starts an empty board and can reload it, as a page reload or a server
// restart would. Nothing in the page imports this file.
import { spawn, type ChildProcess } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { onTestFinished } from 'vitest';
import type { Api } from './api';
import type { BoardStorage } from './fake-api';
import { MalformedRequest, createFakeApi, storageKey } from './fake-api';
import type { EventStream } from './http-api';
import { createHttpApi, idNotText } from './http-api';

// An event stream that never opens, for an `Api` whose watching is not tested.
export function noEvents(): EventStream {
	return { readyState: 0, addEventListener: () => {}, close: () => {} };
}

export interface StartedBoard {
	api: Api;
	// The same board after a reload: for the server, after a restart.
	reload(): Promise<Api>;
}

export interface ContractTarget {
	name: string;
	start(): Promise<StartedBoard>;
	// Tells whether `error` is how this `Api` fails a malformed request: the fake
	// throws its own error, and the HTTP `Api` passes on the server's 400, or
	// fails an ID that is not text before it sends anything.
	isMalformed(error: unknown): boolean;
}

// The server binary that the global setup builds.
const serverBinary = fileURLToPath(new URL('../../../server/zig-out/bin/server', import.meta.url));

// `localStorage` for one test.
class MemoryStorage implements BoardStorage {
	items = new Map<string, string>();

	getItem(key: string): string | null {
		return this.items.get(key) ?? null;
	}

	setItem(key: string, value: string): void {
		this.items.set(key, value);
	}
}

// The fake on an empty saved board, so it starts where the server does.
export const fakeTarget: ContractTarget = {
	name: 'the fake Api',
	isMalformed: (error) => error instanceof MalformedRequest,
	async start() {
		const storage = new MemoryStorage();
		const empty = { tickets: [], generatedNumberNext: 1, comments: [], commentNumberNext: 1 };
		storage.items.set(storageKey, JSON.stringify(empty));
		const open = () => createFakeApi(storage, '2026-11-03', () => new Date());
		return { api: open(), reload: async () => open() };
	}
};

// The server on a new file and a free port, stopped after the test. One
// reader thread is enough for one test's requests, and keeps each process
// small.
export const serverTarget: ContractTarget = {
	name: 'the server',
	// An ID that is not text never reaches the server (see `http-api.ts`).
	isMalformed: (error) =>
		error instanceof Error && (error.message.endsWith(': 400') || error.message === idNotText),
	async start() {
		const directory = await mkdtemp(join(tmpdir(), 'kanban-contract-'));
		let server: ChildProcess | null = null;
		// Registered before anything starts, so a server that never gets ready
		// is still stopped, and the folder still removed.
		onTestFinished(async () => {
			if (server !== null) await stopServer(server);
			await rm(directory, { recursive: true, force: true });
		});
		const database = join(directory, 'board.db');
		const port = await freePort();
		const address = `http://127.0.0.1:${port}`;
		async function launch(): Promise<void> {
			const started = spawn(
				serverBinary,
				['--db', database, '--port', String(port), '--readers', '1'],
				{
					stdio: ['ignore', 'ignore', 'pipe']
				}
			);
			server = started;
			await listening(started, address);
		}
		await launch();
		// The contract does not watch the board here; the test of the server's
		// event stream does, with a stream reader of its own.
		const open = () =>
			createHttpApi((path, options) => fetch(`${address}${path}`, options), noEvents);
		return {
			api: open(),
			async reload() {
				if (server !== null) await stopServer(server);
				await launch();
				return open();
			}
		};
	}
};

// A port nothing listens on now. Another program could take it before the
// server starts; the server then fails to listen and the test fails with its
// log, which is rare enough not to retry.
async function freePort(): Promise<number> {
	return new Promise((resolve, reject) => {
		const probe = createServer();
		probe.once('error', reject);
		probe.listen(0, '127.0.0.1', () => {
			const address = probe.address();
			if (address === null || typeof address === 'string') {
				reject(new Error('no port from the probe'));
				return;
			}
			probe.close(() => resolve(address.port));
		});
	});
}

// How long a server may take to start before the test fails with its log.
const startTimeoutMilliseconds = 3000;

// Waits until `server` logs that it listens at `address`. Its log goes to
// stderr.
async function listening(server: ChildProcess, address: string): Promise<void> {
	return new Promise((resolve, reject) => {
		let log = '';
		const timer = setTimeout(
			() => reject(new Error(`the server did not start:\n${log}`)),
			startTimeoutMilliseconds
		);
		server.stderr?.on('data', (chunk: Buffer) => {
			log += chunk.toString();
			if (!log.includes(`listening on ${address}`)) return;
			clearTimeout(timer);
			resolve();
		});
		server.once('error', (error) => {
			clearTimeout(timer);
			reject(error);
		});
		server.once('exit', (code) => {
			clearTimeout(timer);
			reject(new Error(`the server stopped (${code}):\n${log}`));
		});
	});
}

async function stopServer(server: ChildProcess): Promise<void> {
	if (server.exitCode !== null || server.signalCode !== null) return;
	await new Promise((resolve) => {
		server.once('exit', resolve);
		server.kill();
	});
}
