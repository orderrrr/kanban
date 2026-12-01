import type { Register, ToolCallResult } from 'claude-code'
import { withinTime, type Fetch } from './board.ts'
import { toAnswer, toAsk } from './decision.ts'
import {
  askOnBoard,
  boardLine,
  noTicketLine,
  outcomeOfAsk,
  recordAnswer,
  type Outcome,
} from './mirror.ts'
import { movedTicket, ticketAfterMove } from './session-ticket.ts'

const sessionTicket = { plugin: 'kanban', key: 'sessionTicket' } as const

// How often a move's write is tried when another write came first.
const stateWriteTriesMax = 3

// How long the tool's result may wait for the board once the operator has
// answered. The dialog itself never waits for the board.
const boardWaitMsMax = 2_000

export const register: Register = (on, options) => {
  const boardUrl = String(options.boardUrl).replace(/\/+$/, '') // Paths start with a slash.
  const inboxText = String(options.inboxTicket).trim()
  const inbox = inboxText === '' ? null : inboxText // The option has no "unset" but empty.

  // The main thread's moves say which ticket the session works on; a
  // subagent's work is its own and does not move the session's questions.
  on('tool.call', { tool: 'mcp__kanban__move_ticket' }, async ($, e, next) => {
    if (e.agentId !== undefined) return next(e)
    const result = await next(e)
    if (result.deny !== undefined) return result
    if (result.isError === true) return result
    if (result.text === undefined) return result
    const moved = movedTicket(result.text)
    if (moved === null) return result
    // Moves sent in one message may run at once: write only over the value
    // read, and read again when another move wrote first.
    for (let tries = 0; tries < stateWriteTriesMax; tries += 1) {
      const { value: current = null, version } = await $.state.get(sessionTicket)
      const written = await $.state.set(sessionTicket, ticketAfterMove(current, moved), {
        ifVersion: version,
      })
      if (written.isSet) break
    }
    return result
  })

  // Each question becomes an open decision on the session's ticket, or on
  // the Inbox, while the dialog is open; the operator's answers are then
  // recorded on them.
  on('tool.call', { tool: 'AskUserQuestion' }, async ($, e, next) => {
    const { value: current = null } = await $.state.get(sessionTicket)
    const ticket = current?.id ?? inbox
    if (ticket === null) {
      $.ui.log('kanban: no session ticket and no Inbox ticket', { to: 'debug' })
      const result = await next(e)
      const hasChoice = e.questions.some((question) => question.options.length > 0)
      if (answersOf(result) === null || !hasChoice) return result
      return withContext(result, noTicketLine)
    }
    const askedBy = `claude-${(await $.session.id()).slice(0, 8)}`
    const fetch: Fetch = (url, init) => $.http.fetch(url, init)
    // Started, not awaited: the dialog opens at once. A question without
    // options is not asked (its ask is null).
    const asks = e.questions.map((question) => {
      const ask = toAsk(question, askedBy)
      const asking = ask === null ? null : askOnBoard(fetch, boardUrl, ticket, inbox, ask)
      return { question, asking }
    })

    const result = await next(e)
    const answers = answersOf(result)
    const outcomes: Outcome[] = asks.map(({ asking }) =>
      asking === null
        ? { kind: 'skipped' }
        : { kind: 'missing', reason: 'the board did not answer in time' },
    )
    // Once the time is up the line is written: an ask that lands later
    // stays open and sends no answer, so the board matches the line.
    let isLate = false
    const recording = asks.map(async ({ question, asking }, index) => {
      if (asking === null) return
      const answer = answers === null ? null : toAnswer(question, answers)
      const asked = await asking
      if (isLate) return
      outcomes[index] = outcomeOfAsk(asked, answer)
      if (asked.kind === 'failed' || answer === null) return
      outcomes[index] = await recordAnswer(fetch, boardUrl, asked, answer)
    })
    // Waits for the board, not for a value: the outcomes are already filled.
    await withinTime(
      (ms, sleepOptions) => $.clock.sleep(ms, sleepOptions),
      boardWaitMsMax,
      Promise.all(recording),
      [],
    )
    isLate = true
    for (const outcome of outcomes) {
      if (outcome.kind === 'missing' || outcome.kind === 'unrecorded') {
        $.ui.log(`kanban: ${outcome.reason}`, { to: 'debug' })
      }
    }
    const line = boardLine(outcomes, answers !== null)
    return line === null ? result : withContext(result, line)
  })
}

type AskResult = ToolCallResult<'AskUserQuestion'>

// The operator's answers, or null when the operator did not choose: the
// dialog was refused or rejected, closed itself after the operator was away,
// or asked for another round of questions.
function answersOf(result: AskResult): object | null {
  if (result.deny !== undefined) return null
  if (result.isError === true) return null
  if (result.result.afkTimeoutMs !== undefined) return null
  if (result.result.followUp === true) return null
  return result.result.answers
}

// The result with one more line for the model; a refused call takes none.
function withContext(result: AskResult, line: string): AskResult {
  if (result.deny !== undefined) return result
  return { ...result, context: [...(result.context ?? []), line] }
}
