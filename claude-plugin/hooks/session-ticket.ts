import type { SessionTicket } from '../types'
import { boardFetch, parsedJson, type Fetch } from './board.ts'

// Which ticket the session works on, from the moves its main thread makes:
// agents move their ticket to In progress before they start (the operator's
// rule), and with it the tickets in its trail, in any order. When the
// ticket leaves In progress, the ticket above it takes over.

// A ticket as `move_ticket` gives it after the move.
export type Moved = { id: string; column: string; parent: string | null }

// The session ticket after `moved`. `trail` is the moved ticket's trail,
// nearest first; it is read only when the moved ticket takes over.
export function ticketAfterMove(
  current: SessionTicket | null,
  moved: Moved,
  trail: readonly string[],
): SessionTicket | null {
  if (moved.column === 'in_progress') {
    if (current === null) return { id: moved.id, trail: [...trail] }
    // The session ticket, or a ticket above it, keeps the session ticket.
    if (current.id === moved.id || current.trail.includes(moved.id)) return current
    return { id: moved.id, trail: [...trail] }
  }
  if (current === null || current.id !== moved.id) return current
  // The ticket is done or paused; the ticket above it, often still In
  // progress, takes the questions that come after it (a milestone's gate).
  const [above, ...rest] = current.trail
  if (above === undefined) return null
  return { id: above, trail: rest }
}

// The moved ticket's trail as the board gives it, nearest first, or its
// parent alone when the board does not give it.
export async function trailOf(fetch: Fetch, boardUrl: string, moved: Moved): Promise<string[]> {
  const parentOnly = moved.parent === null ? [] : [moved.parent]
  const reply = await boardFetch(fetch, boardUrl, {
    method: 'GET',
    path: `/api/tickets/${encodeURIComponent(moved.id)}`,
  })
  if (reply.kind !== 'done') return parentOnly
  const ids = trailIds(reply.body)
  if (ids === null) return parentOnly
  return ids.reverse() // The board gives it top first.
}

// The IDs in a ticket read's `trail`, or null when it has none.
function trailIds(body: unknown): string[] | null {
  if (typeof body !== 'object' || body === null) return null
  if (!('trail' in body) || !Array.isArray(body.trail)) return null
  const ids: string[] = []
  for (const step of body.trail) {
    if (typeof step !== 'object' || step === null) return null
    if (!('id' in step) || typeof step.id !== 'string') return null
    ids.push(step.id)
  }
  return ids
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
