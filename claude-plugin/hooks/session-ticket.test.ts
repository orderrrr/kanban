import { describe, expect, test } from 'claude-code/testing'
import { movedTicket, ticketAfterMove } from './session-ticket.ts'

const sessionTicket = { id: 'TL-12', parent: 'TL-10' }

describe('ticketAfterMove', () => {
  test('a move to In progress makes the ticket the session ticket', () => {
    const moved = { id: 'TL-12', column: 'in_progress', parent: 'TL-10' }
    expect(ticketAfterMove(null, moved)).toEqual(sessionTicket)
  })

  test('a later move of another ticket to In progress replaces it', () => {
    const moved = { id: 'TL-13', column: 'in_progress', parent: 'TL-10' }
    expect(ticketAfterMove(sessionTicket, moved)).toEqual({ id: 'TL-13', parent: 'TL-10' })
  })

  test("a move of the session ticket's parent to In progress keeps the ticket", () => {
    const moved = { id: 'TL-10', column: 'in_progress', parent: 'TL-2' }
    expect(ticketAfterMove(sessionTicket, moved)).toEqual(sessionTicket)
  })

  test('the session ticket moved to Done hands over to its parent', () => {
    const moved = { id: 'TL-12', column: 'done', parent: 'TL-10' }
    expect(ticketAfterMove(sessionTicket, moved)).toEqual({ id: 'TL-10', parent: null })
  })

  test('the session ticket moved back to To do hands over to its parent', () => {
    const moved = { id: 'TL-12', column: 'todo', parent: 'TL-10' }
    expect(ticketAfterMove(sessionTicket, moved)).toEqual({ id: 'TL-10', parent: null })
  })

  test('a top-level session ticket moved out of In progress clears it', () => {
    const moved = { id: 'TL-10', column: 'done', parent: null }
    expect(ticketAfterMove({ id: 'TL-10', parent: null }, moved)).toBeNull()
  })

  test('another ticket moved out of In progress keeps it', () => {
    const moved = { id: 'TL-10', column: 'todo', parent: 'TL-2' }
    expect(ticketAfterMove(sessionTicket, moved)).toEqual(sessionTicket)
  })

  test('a top-level ticket has no parent', () => {
    const moved = { id: 'TL-2', column: 'in_progress', parent: null }
    expect(ticketAfterMove(null, moved)).toEqual({ id: 'TL-2', parent: null })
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
