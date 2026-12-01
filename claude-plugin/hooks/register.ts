import type { Register } from 'claude-code'
import { withinTime, type Fetch } from './board.ts'
import { toAsk } from './decision.ts'
import { askOnBoard } from './mirror.ts'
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
  // the Inbox, while the dialog is open.
  on('tool.call', { tool: 'AskUserQuestion' }, async ($, e, next) => {
    const { value: current = null } = await $.state.get(sessionTicket)
    const ticket = current?.id ?? inbox
    if (ticket === null) {
      $.ui.log(
        'kanban: no session ticket and no Inbox ticket, so the questions are not on the board',
        {
          to: 'debug',
        },
      )
      return next(e)
    }
    const askedBy = `claude-${(await $.session.id()).slice(0, 8)}`
    const fetch: Fetch = (url, init) => $.http.fetch(url, init)
    // Started, not awaited: the dialog opens at once. A question without
    // options is not asked and stays null, so each ask lines up with its
    // question.
    const asks = e.questions.map((question) => {
      const ask = toAsk(question, askedBy)
      return ask === null ? null : askOnBoard(fetch, boardUrl, ticket, inbox, ask)
    })

    const result = await next(e)
    const asked = await withinTime(
      (ms, sleepOptions) => $.clock.sleep(ms, sleepOptions),
      boardWaitMsMax,
      Promise.all(asks),
      null,
    )
    if (asked === null) {
      $.ui.log('kanban: the board did not answer in time', { to: 'debug' })
      return result
    }
    for (const each of asked) {
      if (each?.kind === 'failed') {
        $.ui.log(`kanban: a question is not on the board: ${each.reason}`, { to: 'debug' })
      }
    }
    return result
  })
}
