import adapter from '@sveltejs/adapter-static';
import { sveltekit } from '@sveltejs/kit/vite';
import { vitePreprocess } from '@sveltejs/vite-plugin-svelte';
import { svelteTesting } from '@testing-library/svelte/vite';
import type { ProxyOptions } from 'vite';
import { defineConfig } from 'vitest/config';

// The dev and preview servers pass `/api` and `/mcp` to the kanban server, so
// the page can run against it.
const serverOrigin = 'http://127.0.0.1:4180';

// The server refuses a Host or Origin that is not its own, so the proxy sends
// its own Host, and its own Origin in place of this page's. An Origin from any
// other page goes through as it came, and the server refuses it. This check is
// safe only because Vite refuses a Host it does not know before the proxy
// runs, so a page that rebinds a name to this machine never gets here: never
// set `allowedHosts`.
const toServer: ProxyOptions = {
	target: serverOrigin,
	changeOrigin: true,
	configure(proxy) {
		proxy.on('proxyReq', (proxyRequest, request) => {
			const page = `http://${request.headers.host}`;
			if (request.headers.origin === page) proxyRequest.setHeader('origin', serverOrigin);
		});
	}
};
const proxy = { '/api': toServer, '/mcp': toServer };

export default defineConfig({
	server: { proxy },
	preview: { proxy },
	plugins: [
		sveltekit({
			// Writes the prerendered site to `build/`, which the Zig server serves.
			adapter: adapter({ pages: 'build', assets: 'build', strict: true }),
			preprocess: vitePreprocess()
		}),
		// In tests only, this uses Svelte's browser build and cleans the DOM after each test.
		svelteTesting()
	],
	test: {
		// Logic tests run in Node; a component test opts into a browser-like DOM
		// with `// @vitest-environment jsdom` at its top.
		environment: 'node',
		// The time zone is fixed so date tests behave the same on every machine.
		// Etc/GMT-2 is UTC+2 (the Etc sign is reversed), with no daylight saving.
		env: { TZ: 'Etc/GMT-2' },
		// Node 26's own `localStorage` global would hide jsdom's in component tests.
		execArgv: ['--no-experimental-webstorage'],
		include: ['src/**/*.test.ts'],
		// Fills the one gap in jsdom that Svelte's list animations reach.
		setupFiles: ['src/test-setup.ts'],
		// The contract suite runs against the server binary, built first.
		globalSetup: ['src/test-server-build.ts']
	}
});
