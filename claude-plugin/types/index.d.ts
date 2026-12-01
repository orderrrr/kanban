// The ticket the session works on: the last one its main thread moved to In
// progress, or the parent it handed over to when that ticket left In
// progress. `parent` is kept so a later move of that parent is not taken as
// a new ticket; it is null at the top level, or when not known (a parent
// taken over from its sub-ticket).
export type SessionTicket = { id: string; parent: string | null }

declare module 'claude-code' {
  interface PluginState {
    // null once cleared, as `$.state.set` takes no undefined; unset and null
    // both mean the session works on no ticket.
    kanban: { sessionTicket: SessionTicket | null }
  }
}
