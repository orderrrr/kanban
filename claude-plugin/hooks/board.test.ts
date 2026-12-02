import { describe, expect, test } from 'claude-code/testing'
import type { HttpResponse } from 'claude-code'
import { boardFetch, withinTime, type Fetch, type Sleep } from './board.ts'

const boardUrl = 'http://127.0.0.1:4211'
const ask = {
  method: 'POST',
  path: '/api/tickets/TL-1/decisions',
  body: { question: 'Q?' },
} as const

function answering(
  status: number,
  text: string,
): { fetch: Fetch; sent: { url: string; init: unknown }[] } {
  const sent: { url: string; init: unknown }[] = []
  const fetch: Fetch = async (url, init) => {
    sent.push({ url, init })
    const response: HttpResponse = { status, ok: status >= 200 && status < 300, headers: {}, text }
    return response
  }
  return { fetch, sent }
}

describe('boardFetch', () => {
  test('sends JSON to the path and gives the body of a 201', async () => {
    const board = answering(201, '{"id":"D-1"}')
    expect(await boardFetch(board.fetch, boardUrl, ask)).toEqual({
      kind: 'done',
      body: { id: 'D-1' },
    })
    expect(board.sent).toEqual([
      {
        url: 'http://127.0.0.1:4211/api/tickets/TL-1/decisions',
        init: {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: '{"question":"Q?"}',
        },
      },
    ])
  })

  test('sends a GET with no body', async () => {
    const board = answering(200, '{"id":"TL-1"}')
    const reply = await boardFetch(board.fetch, boardUrl, {
      method: 'GET',
      path: '/api/tickets/TL-1',
    })
    expect(reply).toEqual({ kind: 'done', body: { id: 'TL-1' } })
    expect(board.sent).toEqual([
      { url: 'http://127.0.0.1:4211/api/tickets/TL-1', init: { method: 'GET' } },
    ])
  })

  test('gives the code of a refusal', async () => {
    const board = answering(422, '{"code":"bad_options"}')
    expect(await boardFetch(board.fetch, boardUrl, ask)).toEqual({
      kind: 'refused',
      code: 'bad_options',
    })
  })

  test('gives not_found as a refusal', async () => {
    const board = answering(404, '{"code":"not_found"}')
    expect(await boardFetch(board.fetch, boardUrl, ask)).toEqual({
      kind: 'refused',
      code: 'not_found',
    })
  })

  test('gives already_decided on a 409 as a refusal', async () => {
    const board = answering(409, '{"code":"already_decided"}')
    expect(await boardFetch(board.fetch, boardUrl, ask)).toEqual({
      kind: 'refused',
      code: 'already_decided',
    })
  })

  test('fails on a 404 without a code, as from a wrong board URL', async () => {
    const board = answering(404, '')
    expect(await boardFetch(board.fetch, boardUrl, ask)).toEqual({
      kind: 'failed',
      reason: 'the board answered 404',
    })
  })

  test('fails on a 422 whose body is not JSON', async () => {
    const board = answering(422, '<html>')
    expect(await boardFetch(board.fetch, boardUrl, ask)).toEqual({
      kind: 'failed',
      reason: 'the board answered 422',
    })
  })

  test('fails on a 400 with no body', async () => {
    const board = answering(400, '')
    expect(await boardFetch(board.fetch, boardUrl, ask)).toEqual({
      kind: 'failed',
      reason: 'the board answered 400',
    })
  })

  test('fails on a 2xx answer that is not JSON', async () => {
    const board = answering(200, '<html>')
    expect(await boardFetch(board.fetch, boardUrl, ask)).toEqual({
      kind: 'failed',
      reason: 'the board answered 200 with a body that is not JSON',
    })
  })

  test('fails when the board is not reached', async () => {
    const fetch: Fetch = async () => {
      throw new Error('connection refused')
    }
    const reply = await boardFetch(fetch, boardUrl, ask)
    expect(reply).toEqual({
      kind: 'failed',
      reason: 'the board was not reached: Error: connection refused',
    })
  })
})

// A sleep the test ends by hand, and whether it was aborted.
function heldSleep(): { sleep: Sleep; end: () => void; aborted: () => boolean } {
  let end = () => {}
  let signal: AbortSignal | undefined
  const sleep: Sleep = (_ms, options) => {
    signal = options?.signal
    return new Promise<void>((resolve, reject) => {
      end = resolve
      options?.signal?.addEventListener('abort', () => reject(new Error('aborted')))
    })
  }
  return { sleep, end: () => end(), aborted: () => signal?.aborted === true }
}

describe('withinTime', () => {
  test('gives the work when it ends first, and stops the timer', async () => {
    const timer = heldSleep()
    expect(await withinTime(timer.sleep, 2000, Promise.resolve('done'), 'late')).toBe('done')
    expect(timer.aborted()).toBe(true)
  })

  test('gives the late value when the time passes first', async () => {
    const timer = heldSleep()
    const never = new Promise<string>(() => {})
    const result = withinTime(timer.sleep, 2000, never, 'late')
    timer.end()
    expect(await result).toBe('late')
  })
})
