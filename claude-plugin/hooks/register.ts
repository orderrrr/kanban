import type { Register } from 'claude-code'
import { movedTicket, ticketAfterMove } from './session-ticket.ts'

const sessionTicket = { plugin: 'kanban', key: 'sessionTicket' } as const

// How often a move's write is tried when another write came first.
const stateWriteTriesMax = 3

export const register: Register = (on) => {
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
}
