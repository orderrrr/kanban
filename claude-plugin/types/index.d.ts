// The ticket the session works on: the last one its main thread moved to In
// progress, or the ticket above it that took over when it left In progress.
// `trail` holds the tickets above it that the session's moves have shown,
// nearest first, so a later move of one of them is not taken as a new
// ticket. It may stop short of the top: a ticket's own parent is known only
// from its own move.
export type SessionTicket = { id: string; trail: string[] }

declare module 'claude-code' {
  interface PluginState {
    // null once cleared, as `$.state.set` takes no undefined; unset and null
    // both mean the session works on no ticket. Named apart from the older
    // `sessionTicket` (`{ id, parent }`), so a session open across the
    // change starts again from its next move, not from the older shape.
    kanban: { sessionTrail: SessionTicket | null }
  }
}
