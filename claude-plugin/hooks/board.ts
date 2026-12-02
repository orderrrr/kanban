import type { EngineInterface, HttpResponse, JsonValue } from 'claude-code'

// One request to the board's HTTP API, a time limit for waiting on the
// board, and the JSON parse that this file and `session-ticket.ts` use.
// The engine's calls come in as parameters, so tests pass fakes.

export type Fetch = EngineInterface['http']['fetch']
export type Sleep = EngineInterface['clock']['sleep']

export type BoardRequest =
  { method: 'GET'; path: string } | { method: 'POST' | 'PUT'; path: string; body: JsonValue }

// What the board did with a request: done with its answer's body, refused
// with the board's error code, or failed (not reached, or an answer that is
// not the API's), with a reason for the debug log.
export type BoardReply =
  | { kind: 'done'; body: unknown }
  | { kind: 'refused'; code: string }
  | { kind: 'failed'; reason: string }

export async function boardFetch(
  fetch: Fetch,
  boardUrl: string,
  request: BoardRequest,
): Promise<BoardReply> {
  const init =
    request.method === 'GET'
      ? { method: request.method }
      : {
          method: request.method,
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(request.body),
        }
  let response: HttpResponse
  try {
    response = await fetch(boardUrl + request.path, init)
  } catch (error) {
    return { kind: 'failed', reason: `the board was not reached: ${String(error)}` }
  }
  return replyOf(response)
}

// What `work` resolves to, or `late` once `ms` have passed first. The board's
// fetch cannot be stopped, so a late answer is dropped, not cancelled. One
// limit covers several requests: the hook waits on the board once, not once
// for each request.
export async function withinTime<T>(
  sleep: Sleep,
  ms: number,
  work: Promise<T>,
  late: T,
): Promise<T> {
  const timer = new AbortController()
  const deadline = sleep(ms, { signal: timer.signal }).then(
    () => late,
    () => late, // Aborted because `work` won the race; the value is not read.
  )
  try {
    return await Promise.race([work, deadline])
  } finally {
    timer.abort()
  }
}

// The value of a JSON text, or undefined when the text is not JSON.
export function parsedJson(text: string): unknown {
  try {
    const value: unknown = JSON.parse(text)
    return value
  } catch {
    return undefined // Not JSON: the caller says what that means.
  }
}

// The API answers 404, 409 and 422 with `{ code }` (its design, "Errors").
// Any other answer is a fault, the plugin's (a 400 is a request it built
// wrong) or the server's; neither may stop the dialog, so both are `failed`.
function replyOf(response: HttpResponse): BoardReply {
  const body = parsedJson(response.text)
  if (response.ok) {
    if (body === undefined) {
      return {
        kind: 'failed',
        reason: `the board answered ${response.status} with a body that is not JSON`,
      }
    }
    return { kind: 'done', body }
  }
  const isRefusal = response.status === 404 || response.status === 409 || response.status === 422
  if (isRefusal && isCoded(body)) return { kind: 'refused', code: body.code }
  return { kind: 'failed', reason: `the board answered ${response.status}` }
}

function isCoded(body: unknown): body is { code: string } {
  if (typeof body !== 'object' || body === null) return false
  return 'code' in body && typeof body.code === 'string'
}
