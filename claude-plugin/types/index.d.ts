// The ticket the session works on: the last one its main thread moved to In
// progress, or the ticket above it that took over when it left In progress.
// `trail` holds the tickets above it, nearest first, read from the board
// when the ticket moved to In progress, so a later move of one of them is
// not taken as a new ticket. When the board did not give the trail, it
// holds the parent alone.
export type SessionTicket = { id: string; trail: string[] }

declare module 'claude-code' {
  interface PluginState {
    // null once cleared, as `$.state.set` takes no undefined; unset and null
    // both mean the session works on no ticket. Named apart from the older
    // `sessionTicket` (`{ id, parent }`), so a session open across the
    // change starts again from its next move, not from the older shape.
    kanban: { sessionTicketWithTrail: SessionTicket | null }
  }
}
