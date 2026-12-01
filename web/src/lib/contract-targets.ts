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
import { createHttpApi, idNotText, streamClosed, streamConnecting, streamOpen } from './http-api';
import { searchRowsMax } from './types';

// A stand-in for the browser's `EventSource`, as Node has none, built on
// `fetch`. Like a browser, it reports `open` each time it connects, gives an
// event its name from its `event:` line, and after a lost connection tries
// again by itself; an answer other than 200 ends it for good.
class FetchEventStream implements EventStream {
	readyState: number = streamConnecting;
	private readonly listeners = new Map<string, (() => void)[]>();
	private readonly stopping = new AbortController();

	private readonly url: string;

	constructor(url: string) {
		this.url = url;
		void this.connect();
	}

	addEventListener(type: string, listener: () => void): void {
		this.listeners.set(type, [...(this.listeners.get(type) ?? []), listener]);
	}

	close(): void {
		this.readyState = streamClosed;
		this.stopping.abort();
	}

	private emit(type: string): void {
		for (const listener of this.listeners.get(type) ?? []) listener();
	}

	private async connect(): Promise<void> {
		const closed = () => this.stopping.signal.aborted;
		while (!closed()) {
			try {
				const response = await fetch(this.url, { signal: this.stopping.signal });
				if (closed()) return;
				if (response.status !== 200 || response.body === null) {
					this.readyState = streamClosed;
					this.emit('error');
					return;
				}
				this.readyState = streamOpen;
				this.emit('open');
				await this.read(response.body);
			} catch {
				// A lost connection or a close ends up here; the loop tries again unless the stream is closed.
			}
			if (closed()) return;
			this.readyState = streamConnecting;
			this.emit('error');
			await new Promise((resolve) => setTimeout(resolve, retryMilliseconds));
		}
	}

	// Reads events until the stream ends: lines up to a blank line make one
	// event, named by its `event:` line; a line starting with `:` is a comment.
	private async read(body: ReadableStream<Uint8Array>): Promise<void> {
		const decoder = new TextDecoder();
		let text = '';
		for await (const chunk of body) {
			text += decoder.decode(chunk, { stream: true }).replaceAll('\r\n', '\n');
			let end = text.indexOf('\n\n');
			while (end !== -1) {
				const lines = text.slice(0, end).split('\n');
				text = text.slice(end + 2);
				const name = lines
					.find((line) => line.startsWith('event:'))
					?.slice(6)
					.trim();
				if (lines.some((line) => line.startsWith('data:'))) this.emit(name ?? 'message');
				end = text.indexOf('\n\n');
			}
		}
	}
}

// How long the stand-in waits before it connects again, as a browser does.
const retryMilliseconds = 200;

// An event stream that never opens, for an `Api` whose watching is not tested.
export function noEvents(): EventStream {
	return { readyState: streamConnecting, addEventListener: () => {}, close: () => {} };
}

export interface StartedBoard {
	api: Api;
	// The same board after a reload: for the server, after a restart.
	reload(): Promise<Api>;
}

// A board on a real server, with the address its MCP clients reach it at.
export interface StartedServer extends StartedBoard {
	address: string;
}

export interface ContractTarget {
	name: string;
	// Starts an empty board whose searches read at most `searchRows` rows of
	// the index: the cap, or fewer for a test to reach it.
	start(searchRows?: number): Promise<StartedBoard>;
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
	async start(searchRows = searchRowsMax) {
		const storage = new MemoryStorage();
		const empty = { tickets: [], generatedNumberNext: 1, comments: [], commentNumberNext: 1 };
		storage.items.set(storageKey, JSON.stringify(empty));
		const open = () => createFakeApi(storage, '2026-11-03', () => new Date(), searchRows);
		return { api: open(), reload: async () => open() };
	}
};

// The server as a contract target: `startServer` starts it.
export const serverTarget: ContractTarget = {
	name: 'the server',
	// An ID that is not text never reaches the server (see `http-api.ts`).
	isMalformed: (error) =>
		error instanceof Error && (error.message.endsWith(': 400') || error.message === idNotText),
	start: startServer
};

// Starts the server on a new file and a free port, stopped after the test,
// with its searches capped at `searchRows` rows of the index. One reader
// thread is enough for one test's requests, and keeps each process small.
export async function startServer(searchRows = searchRowsMax): Promise<StartedServer> {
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
			[
				'--db',
				database,
				'--port',
				String(port),
				'--readers',
				'1',
				'--search-rows',
				String(searchRows)
			],
			{
				stdio: ['ignore', 'ignore', 'pipe']
			}
		);
		server = started;
		await listening(started, address);
	}
	await launch();
	const open = () =>
		createHttpApi(
			(path, options) => fetch(`${address}${path}`, options),
			(path) => new FetchEventStream(`${address}${path}`),
			'contract'
		);
	return {
		api: open(),
		address,
		async reload() {
			if (server !== null) await stopServer(server);
			await launch();
			return open();
		}
	};
}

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
