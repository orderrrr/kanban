// The server accepts only this MCP revision.
const version = '2026-07-28';

// Calls the MCP tool `name` with `toolArguments` on the server at `origin`,
// as an agent would, and gives its JSON result. It is only for a tool that
// gives a value; a removal gives a sentence, which does not parse. A refusal
// or a transport error throws.
export async function callTool(origin, name, toolArguments) {
	// The revision wants the method, the tool and the revision in the headers
	// as well as in the body, and the server refuses a request whose two
	// copies differ.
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
				arguments: toolArguments,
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
