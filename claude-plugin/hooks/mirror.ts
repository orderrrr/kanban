import { boardFetch, type BoardReply, type BoardRequest, type Fetch } from './board.ts'
import type { Answer, Ask } from './decision.ts'

// Puts one question on the board as an open decision, records the
// operator's answer on it, and says what became of each question in one
// line for the model.

// A decision's ticket ID, or null for a decision on the board itself, with
// no ticket (as the board's `ticketId`).
export type TicketOrBoard = string | null

// One question's decision on the board, or why it is not there.
export type Asked =
  { kind: 'asked'; decision: string; ticket: TicketOrBoard } | { kind: 'failed'; reason: string }

// Asks on `ticket`, or on the board with none, and once more on the board
// when that ticket is gone (removed since the session moved it).
export async function askOnBoard(
  fetch: Fetch,
  boardUrl: string,
  ticket: TicketOrBoard,
  ask: Ask,
): Promise<Asked> {
  const reply = await boardFetch(fetch, boardUrl, askRequest(ticket, ask))
  const isGone = reply.kind === 'refused' && reply.code === 'not_found'
  if (isGone && ticket !== null) {
    const asked = askedFrom(await boardFetch(fetch, boardUrl, askRequest(null, ask)), null)
    if (asked.kind === 'asked') return asked
    return { kind: 'failed', reason: `${ticket} is gone, and ${asked.reason}` }
  }
  return askedFrom(reply, ticket)
}

function askRequest(ticket: TicketOrBoard, ask: Ask): BoardRequest {
  const path =
    ticket === null ? '/api/decisions' : `/api/tickets/${encodeURIComponent(ticket)}/decisions`
  return { method: 'POST', path, body: ask }
}

function askedFrom(reply: BoardReply, ticket: TicketOrBoard): Asked {
  if (reply.kind === 'failed') return reply
  if (reply.kind === 'refused')
    return { kind: 'failed', reason: `${ticketOrBoardName(ticket)} refused it: ${reply.code}` }
  const decision = decisionId(reply.body)
  if (decision === null) return { kind: 'failed', reason: 'an answer with no decision ID' }
  return { kind: 'asked', decision, ticket }
}

function decisionId(body: unknown): string | null {
  if (typeof body !== 'object' || body === null) return null
  if (!('id' in body) || typeof body.id !== 'string') return null
  return body.id
}

// What became of one question by the time the tool's result goes back.
export type Outcome =
  | { kind: 'skipped' } // No options, so no decision.
  | { kind: 'missing'; reason: string } // Not on the board: failed, or no answer in time.
  | { kind: 'open'; decision: string; ticket: TicketOrBoard }
  | { kind: 'unrecorded'; decision: string; ticket: TicketOrBoard; reason: string }
  | { kind: 'unconfirmed'; decision: string; ticket: TicketOrBoard } // Answer sent, no reply in time.
  | { kind: 'answered'; decision: string; ticket: TicketOrBoard }

// What a question is before its answer is recorded: not on the board, open,
// or open with its answer sent but not yet confirmed (the board may still
// take it after the time is up).
export function outcomeOfAsk(asked: Asked, answer: Answer | null): Outcome {
  if (asked.kind === 'failed') return { kind: 'missing', reason: asked.reason }
  const { decision, ticket } = asked
  if (answer === null) return { kind: 'open', decision, ticket }
  return { kind: 'unconfirmed', decision, ticket }
}

// Records `answer` on the asked question's decision.
export async function recordAnswer(
  fetch: Fetch,
  boardUrl: string,
  asked: Extract<Asked, { kind: 'asked' }>,
  answer: Answer,
): Promise<Outcome> {
  const { decision, ticket } = asked
  const reply = await boardFetch(fetch, boardUrl, {
    method: 'PUT',
    path: `/api/decisions/${encodeURIComponent(decision)}/answer`,
    body: { answer },
  })
  if (reply.kind === 'done') return { kind: 'answered', decision, ticket }
  const reason =
    reply.kind === 'refused' ? `${decision} refused the answer: ${reply.code}` : reply.reason
  return { kind: 'unrecorded', decision, ticket, reason }
}

// Whether the question's decision, or its answer, is not on the board.
export function isNotOnBoard(
  outcome: Outcome,
): outcome is Extract<Outcome, { kind: 'missing' | 'unrecorded' }> {
  return outcome.kind === 'missing' || outcome.kind === 'unrecorded'
}

// A question whose ask the board has not answered yet.
export const notAnsweredInTime: Outcome = {
  kind: 'missing',
  reason: 'the board did not answer in time',
}

const recordAdvice = 'Record the answers that are not on the board with record_decision.'

export const noTicketLine = `Board: this session has no ticket and the plugin's inboxTicket option is empty, so nothing is on the board. ${recordAdvice}`

// The line the model reads after the tool's result, or null when no
// question could be a decision. It names each decision, so the agent does
// not record it again. When the operator answered and an answer is not on
// the board, it says so; with no answer there is nothing to record.
export function boardLine(outcomes: readonly Outcome[], isAnswered: boolean): string | null {
  const said = outcomes.flatMap((outcome, index) => phrase(outcome, index + 1))
  if (said.length === 0) return null
  const isIncomplete = outcomes.some(isNotOnBoard)
  const advice = isAnswered && isIncomplete ? ' ' + recordAdvice : ''
  return `Board: ${said.join('; ')}.${advice}`
}

function phrase(outcome: Outcome, number: number): string[] {
  if (outcome.kind === 'skipped') return []
  if (outcome.kind === 'missing') return [`question ${number} is not on the board`]
  const named = `${outcome.decision} on ${ticketOrBoardName(outcome.ticket)}`
  switch (outcome.kind) {
    case 'open':
      return [`${named} left open`]
    case 'unrecorded':
      return [`${named} left open, its answer not recorded`]
    case 'unconfirmed':
      return [`${named} answered but not confirmed (check it with get_decision)`]
    case 'answered':
      return [`${named} answered`]
  }
}

// The ticket's ID, or "the board" for a decision with no ticket.
function ticketOrBoardName(ticket: TicketOrBoard): string {
  return ticket ?? 'the board'
}
