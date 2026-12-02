import type { Register, ToolCallResult } from 'claude-code'
import { withinTime, type Fetch } from './board.ts'
import { answersOf, toAnswer, toAsk } from './decision.ts'
import {
  askOnBoard,
  boardLine,
  isNotOnBoard,
  notAnsweredInTime,
  outcomeOfAsk,
  recordAnswer,
  type Outcome,
} from './mirror.ts'
import { movedTicket, parentOnly, takesOver, ticketAfterMove, trailOf } from './session-ticket.ts'

const sessionTicketKey = { plugin: 'kanban', key: 'sessionTicketWithTrail' } as const

// How often a move's write is tried when another write came first.
const stateWriteTriesMax = 3

// How long a hook waits for the board: for the trail after a move, and for
// the answers once the operator has answered. The dialog itself never
// waits for the board.
const boardWaitMsMax = 2_000

export const register: Register = (on, options) => {
  const boardUrl = String(options.boardUrl).replace(/\/+$/, '') // Paths start with a slash.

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
    // A ticket that takes over needs its trail, so a later move of a
    // ticket above it keeps the session ticket. It is read from the board
    // once, and only when needed; without it, the parent alone.
    let trail: string[] | null = null
    const readTrail = async (): Promise<string[]> => {
      const fetch: Fetch = (url, init) => $.http.fetch(url, init)
      const read = await withinTime(
        (ms, sleepOptions) => $.clock.sleep(ms, sleepOptions),
        boardWaitMsMax,
        trailOf(fetch, boardUrl, moved.id),
        { kind: 'failed', reason: 'the board did not answer in time' },
      )
      if (read.kind === 'read') return read.trail
      $.ui.log(
        `kanban: the trail of ${moved.id} is not known, so its parent alone: ${read.reason}`,
        {
          to: 'debug',
        },
      )
      return parentOnly(moved)
    }
    // Moves sent in one message may run at once: write only over the value
    // read, and read again when another move wrote first. That move may
    // change whether this one takes over, so each try decides again.
    let isSaved = false
    for (let tries = 0; tries < stateWriteTriesMax && !isSaved; tries += 1) {
      const { value: current = null, version } = await $.state.get(sessionTicketKey)
      if (takesOver(current, moved) && trail === null) trail = await readTrail()
      const after = ticketAfterMove(current, moved, trail ?? parentOnly(moved))
      const written = await $.state.set(sessionTicketKey, after, { ifVersion: version })
      isSaved = written.isSet
    }
    if (!isSaved) {
      $.ui.log(`kanban: the session ticket was not saved after ${stateWriteTriesMax} tries`, {
        to: 'debug',
      })
    }
    return result
  })

  // Each question becomes an open decision on the session's ticket, or on
  // the board when the session has none or its ticket is gone, while the
  // dialog is open; the operator's answers are then recorded on them.
  on('tool.call', { tool: 'AskUserQuestion' }, async ($, e, next) => {
    const { value: current = null } = await $.state.get(sessionTicketKey)
    const ticket = current?.id ?? null
    const askedBy = `claude-${(await $.session.id()).slice(0, 8)}`
    const fetch: Fetch = (url, init) => $.http.fetch(url, init)
    // Started, not awaited: the dialog opens at once. A question without
    // options is not asked (its ask is null).
    const asks = e.questions.map((question) => {
      const ask = toAsk(question, askedBy)
      const asking = ask === null ? null : askOnBoard(fetch, boardUrl, ticket, ask)
      return { question, asking }
    })

    const result = await next(e)
    const answers = answersOf(result)
    const outcomes: Outcome[] = asks.map(({ asking }) =>
      asking === null ? { kind: 'skipped' } : notAnsweredInTime,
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
      if (isNotOnBoard(outcome)) {
        $.ui.log(`kanban: ${outcome.reason}`, { to: 'debug' })
      }
    }
    const line = boardLine(outcomes, answers !== null)
    return line === null ? result : withContext(result, line)
  })
}

type AskResult = ToolCallResult<'AskUserQuestion'>

// The result with one more line for the model; a refused call takes none.
function withContext(result: AskResult, line: string): AskResult {
  if (result.deny !== undefined) return result
  return { ...result, context: [...(result.context ?? []), line] }
}
