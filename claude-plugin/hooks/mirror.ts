import { boardFetch, type BoardReply, type BoardRequest, type Fetch } from './board.ts'
import type { Ask } from './decision.ts'

// Puts one question on the board as an open decision, and says what became
// of each question for the model's context line.

// One question's decision on the board, or why it is not there.
export type Asked =
  { kind: 'asked'; decision: string; ticket: string } | { kind: 'failed'; reason: string }

// Asks on `ticket`, and once more on the Inbox when that ticket is gone
// (removed since the session moved it).
export async function askOnBoard(
  fetch: Fetch,
  boardUrl: string,
  ticket: string,
  inbox: string | null,
  ask: Ask,
): Promise<Asked> {
  const reply = await boardFetch(fetch, boardUrl, askRequest(ticket, ask))
  const isGone = reply.kind === 'refused' && reply.code === 'not_found'
  if (isGone && inbox !== null && inbox !== ticket) {
    return askedFrom(await boardFetch(fetch, boardUrl, askRequest(inbox, ask)), inbox)
  }
  return askedFrom(reply, ticket)
}

function askRequest(ticket: string, ask: Ask): BoardRequest {
  return {
    method: 'POST',
    path: `/api/tickets/${encodeURIComponent(ticket)}/decisions`,
    body: ask,
  }
}

function askedFrom(reply: BoardReply, ticket: string): Asked {
  if (reply.kind === 'failed') return reply
  if (reply.kind === 'refused')
    return { kind: 'failed', reason: `${ticket} refused it: ${reply.code}` }
  const decision = decisionId(reply.body)
  if (decision === null) return { kind: 'failed', reason: 'an answer with no decision ID' }
  return { kind: 'asked', decision, ticket }
}

function decisionId(body: unknown): string | null {
  if (typeof body !== 'object' || body === null) return null
  if (!('id' in body) || typeof body.id !== 'string') return null
  return body.id
}
