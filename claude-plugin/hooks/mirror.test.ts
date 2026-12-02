import { describe, expect, test } from 'claude-code/testing'
import type { HttpResponse } from 'claude-code'
import type { Fetch } from './board.ts'
import type { Ask } from './decision.ts'
import { askOnBoard, boardLine } from './mirror.ts'

const boardUrl = 'http://127.0.0.1:4211'
const ask: Ask = {
  question: 'Q?',
  options: [{ label: 'A', cost: '', recommended: true }],
  askedBy: 'claude-test',
}

// A board that answers each request by its path, and records the paths.
function board(answers: Record<string, { status: number; body: unknown }>): {
  fetch: Fetch
  paths: string[]
} {
  const paths: string[] = []
  const fetch: Fetch = async (url) => {
    const path = url.slice(boardUrl.length)
    paths.push(path)
    const answer = answers[path]
    if (answer === undefined) throw new Error(`the fake board has no answer for ${path}`)
    const { status, body } = answer
    const response: HttpResponse = {
      status,
      ok: status >= 200 && status < 300,
      headers: {},
      text: JSON.stringify(body),
    }
    return response
  }
  return { fetch, paths }
}

const takenOnTicket = { status: 201, body: { id: 'D-1' } }
const takenOnBoard = { status: 201, body: { id: 'D-2' } }
const gone = { status: 404, body: { code: 'not_found' } }

describe('askOnBoard', () => {
  test('asks on the ticket', async () => {
    const fake = board({ '/api/tickets/TL-12/decisions': takenOnTicket })
    expect(await askOnBoard(fake.fetch, boardUrl, 'TL-12', ask)).toEqual({
      kind: 'asked',
      decision: 'D-1',
      ticket: 'TL-12',
    })
  })

  test('asks on the board with no ticket', async () => {
    const fake = board({ '/api/decisions': takenOnBoard })
    expect(await askOnBoard(fake.fetch, boardUrl, null, ask)).toEqual({
      kind: 'asked',
      decision: 'D-2',
      ticket: null,
    })
    expect(fake.paths).toEqual(['/api/decisions'])
  })

  test('asks once more on the board when the ticket is gone', async () => {
    const fake = board({ '/api/tickets/TL-12/decisions': gone, '/api/decisions': takenOnBoard })
    expect(await askOnBoard(fake.fetch, boardUrl, 'TL-12', ask)).toEqual({
      kind: 'asked',
      decision: 'D-2',
      ticket: null,
    })
    expect(fake.paths).toEqual(['/api/tickets/TL-12/decisions', '/api/decisions'])
  })

  test('does not ask again on another refusal of the ticket', async () => {
    const fake = board({
      '/api/tickets/TL-12/decisions': { status: 422, body: { code: 'bad_options' } },
    })
    expect(await askOnBoard(fake.fetch, boardUrl, 'TL-12', ask)).toEqual({
      kind: 'failed',
      reason: 'TL-12 refused it: bad_options',
    })
    expect(fake.paths.length).toBe(1)
  })

  test('says the ticket is gone when the board refuses too', async () => {
    const fake = board({
      '/api/tickets/TL-12/decisions': gone,
      '/api/decisions': { status: 422, body: { code: 'bad_options' } },
    })
    expect(await askOnBoard(fake.fetch, boardUrl, 'TL-12', ask)).toEqual({
      kind: 'failed',
      reason: 'TL-12 is gone; the board refused it: bad_options',
    })
  })

  test('says the ticket is gone when the board is not reached', async () => {
    const fake = board({ '/api/tickets/TL-12/decisions': gone })
    const fetch: Fetch = async (url, init) => {
      if (url.endsWith('/api/decisions')) throw new Error('connection refused')
      return fake.fetch(url, init)
    }
    expect(await askOnBoard(fetch, boardUrl, 'TL-12', ask)).toEqual({
      kind: 'failed',
      reason: 'TL-12 is gone; the board was not reached: Error: connection refused',
    })
  })

  test('does not ask again when the board itself answers not_found', async () => {
    const fake = board({ '/api/decisions': gone })
    expect(await askOnBoard(fake.fetch, boardUrl, null, ask)).toEqual({
      kind: 'failed',
      reason: 'the board refused it: not_found',
    })
    expect(fake.paths).toEqual(['/api/decisions'])
  })

  test('names the board when the board refuses', async () => {
    const fake = board({ '/api/decisions': { status: 422, body: { code: 'bad_options' } } })
    expect(await askOnBoard(fake.fetch, boardUrl, null, ask)).toEqual({
      kind: 'failed',
      reason: 'the board refused it: bad_options',
    })
  })
})

describe('boardLine', () => {
  test('says "on the board" for a decision with no ticket', () => {
    const line = boardLine(
      [
        { kind: 'answered', decision: 'D-41', ticket: null },
        { kind: 'open', decision: 'D-42', ticket: null },
        { kind: 'unconfirmed', decision: 'D-43', ticket: null },
        { kind: 'unrecorded', decision: 'D-44', ticket: null, reason: 'refused' },
      ],
      true,
    )
    expect(line).toBe(
      'Board: D-41 on the board answered; D-42 on the board left open; ' +
        'D-43 on the board answered but not confirmed (check it with get_decision); ' +
        'D-44 on the board left open, its answer not recorded. ' +
        'Record the answers that are not on the board with record_decision.',
    )
  })

  test('names the ticket of a decision on a ticket', () => {
    const line = boardLine([{ kind: 'answered', decision: 'D-41', ticket: 'TL-12' }], true)
    expect(line).toBe('Board: D-41 on TL-12 answered.')
  })
})
