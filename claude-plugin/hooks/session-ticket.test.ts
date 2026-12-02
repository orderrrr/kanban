import { describe, expect, test } from 'claude-code/testing'
import type { HttpResponse } from 'claude-code'
import type { SessionTicket } from '../types'
import type { Fetch } from './board.ts'
import { movedTicket, takesOver, ticketAfterMove, trailOf, type Moved } from './session-ticket.ts'

// Three levels: TL-12 under TL-10 under TL-2, at the top. Each with its
// trail nearest first, as `trailOf` gives it.
const sub = { id: 'TL-12', parent: 'TL-10', trail: ['TL-10', 'TL-2'] }
const parent = { id: 'TL-10', parent: 'TL-2', trail: ['TL-2'] }
const grandparent = { id: 'TL-2', parent: null, trail: [] }
type Known = typeof sub | typeof parent | typeof grandparent

const sessionTicket: SessionTicket = { id: 'TL-12', trail: ['TL-10', 'TL-2'] }

function moved(ticket: Known, column: string): Moved {
  return { id: ticket.id, column, parent: ticket.parent }
}

// The session ticket after each move in turn, from none.
function afterMoves(...steps: [Known, string][]): SessionTicket | null {
  return steps.reduce<SessionTicket | null>(
    (current, [ticket, column]) => ticketAfterMove(current, moved(ticket, column), ticket.trail),
    null,
  )
}

describe('ticketAfterMove', () => {
  test('a move to In progress makes the ticket the session ticket, with its trail', () => {
    expect(afterMoves([sub, 'in_progress'])).toEqual(sessionTicket)
  })

  test('a later move of another ticket to In progress replaces it', () => {
    const other = { id: 'TL-13', column: 'in_progress', parent: 'TL-10' }
    expect(ticketAfterMove(sessionTicket, other, ['TL-10', 'TL-2'])).toEqual({
      id: 'TL-13',
      trail: ['TL-10', 'TL-2'],
    })
  })

  test('a move of the session ticket again keeps it', () => {
    expect(afterMoves([sub, 'in_progress'], [sub, 'in_progress'])).toEqual(sessionTicket)
  })

  test('another ticket moved out of In progress keeps it', () => {
    const other = { id: 'TL-13', column: 'todo', parent: 'TL-10' }
    expect(ticketAfterMove(sessionTicket, other, [])).toEqual(sessionTicket)
  })

  test('a top-level ticket has an empty trail', () => {
    expect(afterMoves([grandparent, 'in_progress'])).toEqual({ id: 'TL-2', trail: [] })
  })
})

describe('ticketAfterMove, three levels', () => {
  const orders: [string, Known[]][] = [
    ['sub-ticket, parent, grandparent', [sub, parent, grandparent]],
    ['sub-ticket, grandparent, parent', [sub, grandparent, parent]],
    ['grandparent, parent, sub-ticket', [grandparent, parent, sub]],
    ['parent, grandparent, sub-ticket', [parent, grandparent, sub]],
    ['parent, sub-ticket, grandparent', [parent, sub, grandparent]],
    ['grandparent, sub-ticket, parent', [grandparent, sub, parent]],
  ]
  for (const [name, order] of orders) {
    test(`moved to In progress in the order ${name}: the sub-ticket is the session ticket`, () => {
      const after = afterMoves(...order.map((ticket): [Known, string] => [ticket, 'in_progress']))
      expect(after).toEqual(sessionTicket)
    })
  }

  test('a move of a ticket above it keeps it after a hand-over too', () => {
    const atParent = afterMoves([sub, 'in_progress'], [sub, 'done'])
    expect(ticketAfterMove(atParent, moved(grandparent, 'in_progress'), [])).toEqual({
      id: 'TL-10',
      trail: ['TL-2'],
    })
  })

  test('each ticket that leaves In progress hands over to the next one up, then clears', () => {
    const atParent = afterMoves([sub, 'in_progress'], [sub, 'done'])
    expect(atParent).toEqual({ id: 'TL-10', trail: ['TL-2'] })
    const atGrandparent = ticketAfterMove(atParent, moved(parent, 'todo'), parent.trail)
    expect(atGrandparent).toEqual({ id: 'TL-2', trail: [] })
    expect(ticketAfterMove(atGrandparent, moved(grandparent, 'todo'), [])).toBeNull()
  })
})

// A board that answers every request with `status` and `body`.
function answering(status: number, body: unknown): { fetch: Fetch; urls: string[] } {
  const urls: string[] = []
  const fetch: Fetch = async (url) => {
    urls.push(url)
    const response: HttpResponse = {
      status,
      ok: status >= 200 && status < 300,
      headers: {},
      text: JSON.stringify(body),
    }
    return response
  }
  return { fetch, urls }
}

const boardUrl = 'http://127.0.0.1:4211'

describe('trailOf', () => {
  test("reads the ticket's trail from the board, nearest first", async () => {
    const board = answering(200, {
      id: 'TL-12',
      parent: 'TL-10',
      trail: [
        { id: 'TL-2', name: 'Top' },
        { id: 'TL-10', name: 'Milestone' },
      ],
    })
    expect(await trailOf(board.fetch, boardUrl, 'TL-12')).toEqual({
      kind: 'read',
      trail: ['TL-10', 'TL-2'],
    })
    expect(board.urls).toEqual(['http://127.0.0.1:4211/api/tickets/TL-12'])
  })

  test('says why when the board is not reached', async () => {
    const fetch: Fetch = async () => {
      throw new Error('connection refused')
    }
    expect(await trailOf(fetch, boardUrl, 'TL-12')).toEqual({
      kind: 'failed',
      reason: 'the board was not reached: Error: connection refused',
    })
  })

  test('says why when the board refuses', async () => {
    const board = answering(404, { code: 'not_found' })
    expect(await trailOf(board.fetch, boardUrl, 'TL-12')).toEqual({
      kind: 'failed',
      reason: 'the board refused to read TL-12: not_found',
    })
  })

  test('says why when the answer has no trail', async () => {
    const board = answering(200, { id: 'TL-12', trail: [{ name: 'No ID' }] })
    expect(await trailOf(board.fetch, boardUrl, 'TL-12')).toEqual({
      kind: 'failed',
      reason: 'the board gave TL-12 with no trail',
    })
  })
})

describe('takesOver', () => {
  test('a move to In progress of a ticket the session does not know takes over', () => {
    expect(takesOver(sessionTicket, { id: 'TL-13', column: 'in_progress', parent: 'TL-10' })).toBe(
      true,
    )
    expect(takesOver(null, moved(sub, 'in_progress'))).toBe(true)
  })

  test('the session ticket, a ticket above it, or a move to another column does not', () => {
    expect(takesOver(sessionTicket, moved(sub, 'in_progress'))).toBe(false)
    expect(takesOver(sessionTicket, moved(grandparent, 'in_progress'))).toBe(false)
    expect(takesOver(null, moved(sub, 'done'))).toBe(false)
  })
})

describe('movedTicket', () => {
  test('reads the ticket from the result text', () => {
    const text =
      '{"id":"TL-12","name":"Item","column":"in_progress","schedule":null,"parent":"TL-10","description":"","colour":null}'
    expect(movedTicket(text)).toEqual({ id: 'TL-12', column: 'in_progress', parent: 'TL-10' })
  })

  test("gives null for a refusal's sentence", () => {
    expect(movedTicket("TL-99 isn't on the board.")).toBeNull()
  })

  test('gives null for JSON that is not a ticket', () => {
    expect(movedTicket('{"code":"not_found"}')).toBeNull()
    expect(movedTicket('{"id":"TL-1","column":"done","parent":7}')).toBeNull()
    expect(movedTicket('{"id":"TL-1","column":"done"}')).toBeNull()
    expect(movedTicket('null')).toBeNull()
    expect(movedTicket('42')).toBeNull()
  })
})
