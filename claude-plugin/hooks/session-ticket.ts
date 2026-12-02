import type { SessionTicket } from '../types'
import { parsedJson } from './board.ts'

// Which ticket the session works on, from the moves its main thread makes:
// agents move their ticket to In progress before they start (the operator's
// rule), and with it, at times, the ticket's parent. When the ticket leaves
// In progress, its parent takes over, with its own parent not known.

// A ticket as `move_ticket` gives it after the move.
export type Moved = SessionTicket & { column: string }

export function ticketAfterMove(current: SessionTicket | null, moved: Moved): SessionTicket | null {
  if (moved.column === 'in_progress') {
    if (current !== null && current.parent === moved.id) return current
    return { id: moved.id, parent: moved.parent }
  }
  if (current === null || current.id !== moved.id) return current
  // The sub-ticket is done or paused; its parent, often still In progress, takes
  // the questions that come after it (a milestone's gate), not the board.
  if (current.parent === null) return null
  return { id: current.parent, parent: null }
}

// The moved ticket in `move_ticket`'s result text (its structured content as
// JSON), or null when the text is not a ticket.
export function movedTicket(text: string): Moved | null {
  const value = parsedJson(text) // Undefined for a refusal's sentence.
  if (typeof value !== 'object' || value === null) return null
  if (!('id' in value) || typeof value.id !== 'string') return null
  if (!('column' in value) || typeof value.column !== 'string') return null
  if (!('parent' in value)) return null
  const parent = value.parent
  if (parent !== null && typeof parent !== 'string') return null
  return { id: value.id, column: value.column, parent }
}
