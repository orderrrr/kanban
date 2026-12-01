// The ticket the session works on: the last one its main thread moved to In
// progress. `parent` is kept so a later move of that parent is not taken as
// a new ticket; it is null for a ticket at the top level.
export type SessionTicket = { id: string; parent: string | null }

declare module 'claude-code' {
  interface PluginState {
    // null once cleared, as `$.state.set` takes no undefined; unset and null
    // both mean the session works on no ticket.
    kanban: { sessionTicket: SessionTicket | null }
  }
}
