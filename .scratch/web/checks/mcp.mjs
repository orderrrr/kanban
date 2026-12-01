// The MCP call the checks make, as an agent would, at the server's pinned
// revision.
const version = '2026-07-28';

// Calls the MCP tool `name` with `args` on the server at `origin`, and gives
// its JSON result. A refusal or a transport error throws.
export async function callTool(origin, name, args) {
	const answer = await fetch(`${origin}/mcp`, {
		method: 'POST',
		headers: {
			'content-type': 'application/json',
			accept: 'application/json, text/event-stream',
			'mcp-protocol-version': version,
			'mcp-method': 'tools/call',
			'mcp-name': name
		},
		body: JSON.stringify({
			jsonrpc: '2.0',
			id: 1,
			method: 'tools/call',
			params: {
				name,
				arguments: args,
				_meta: {
					'io.modelcontextprotocol/protocolVersion': version,
					'io.modelcontextprotocol/clientCapabilities': {}
				}
			}
		})
	});
	const text = await answer.text();
	if (!answer.ok || text.includes('"isError":true') || text.includes('"error"')) {
		throw new Error(`MCP ${name}: ${answer.status} ${text.slice(0, 300)}`);
	}
	return JSON.parse(JSON.parse(text).result.content[0].text);
}
