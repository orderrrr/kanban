// Builds the server once before the tests, so the contract suite runs against
// the server's current code, never a stale binary. Zig reuses its cache, so a
// build with no change takes about a second.
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

export default function buildServer(): void {
	const server = fileURLToPath(new URL('../../server', import.meta.url));
	execFileSync('zig', ['build'], { cwd: server, stdio: 'inherit' });
}
