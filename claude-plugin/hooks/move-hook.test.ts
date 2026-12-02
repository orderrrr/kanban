import { describe, expect, mock, test } from 'claude-code/testing'
import type { HttpResponse, On } from 'claude-code'

// The board's answer to a move, as the kanban MCP tool gives it.
function movedText(id: string, column: string, parent: string | null): string {
  return JSON.stringify({
    id,
    name: 'A ticket',
    column,
    schedule: null,
    parent,
    description: '',
    colour: null,
  })
}

type MoveResult = { text: string; isError?: true } | { deny: string }

// Each ticket's trail as the board gives it, top first: TL-12 and TL-13
// under TL-10 under TL-2.
const trails: Record<string, string[]> = {
  'TL-12': ['TL-2', 'TL-10'],
  'TL-13': ['TL-2', 'TL-10'],
  'TL-10': ['TL-2'],
  'TL-2': [],
}

// The board beneath the plugin: it answers a ticket read with its trail,
// or `board` says it is down, hung, or slow (answers after 1,999 ms).
type Board = 'up' | 'down' | 'hung' | 'slow'

async function boardAnswer(
  url: string,
  board: Board,
  clock: ReturnType<typeof mock.clock>,
): Promise<HttpResponse> {
  if (board === 'hung') return new Promise(() => {})
  if (board === 'slow') await clock.sleep(1_999)
  if (board === 'down') return Promise.reject(new Error('connection refused'))
  const id = url.split('/').at(-1)!
  const trail = trails[id]!.map((each) => ({ id: each, name: 'A ticket' }))
  return Promise.resolve({
    status: 200,
    ok: true,
    headers: {},
    text: JSON.stringify({ id, trail }),
  })
}

// The engine beneath the plugin: each `move_ticket` call takes the next
// answer; `$.state` lives in memory with a version, from `race.initial`
// when given. `race.value`, when given, is written by another move right
// after each of the hook's first `reads` state reads. The board answers as
// `board` says, and the clock is mocked. The debug log is kept.
function host(
  on: On,
  answers: MoveResult[],
  race?: { value: unknown; reads: number; initial?: unknown },
  board: Board = 'up',
): {
  stored: () => unknown
  tries: () => number
  logged: string[]
  boardReads: string[]
  clock: ReturnType<typeof mock.clock>
} {
  const clock = mock.clock(on)
  let stored: unknown = race?.initial
  let version = 0
  let racesLeft = race?.reads ?? 0
  let tries = 0
  const logged: string[] = []
  const boardReads: string[] = []
  on('ui.log', (_, e) => {
    logged.push(e.text)
    return { value: undefined }
  })
  on('http.fetch', async (_, e) => {
    boardReads.push(e.url)
    return { value: await boardAnswer(e.url, board, clock) }
  })
  on('tool.call', () => {
    const answer = answers.shift()!
    if ('deny' in answer) return answer
    if (answer.isError === true) return { result: answer.text, text: answer.text, isError: true }
    return { result: answer.text, text: answer.text }
  })
  on('state.get', () => {
    const read = { value: { value: stored, version } }
    if (race !== undefined && racesLeft > 0) {
      stored = race.value
      version += 1
      racesLeft -= 1
    }
    return read
  })
  on('state.set', (_, e) => {
    tries += 1
    if (e.ifVersion !== undefined && e.ifVersion !== version) {
      return { value: { isSet: false, version } }
    }
    stored = e.value
    version += 1
    return { value: { isSet: true, version } }
  })
  return { stored: () => stored, tries: () => tries, logged, boardReads, clock }
}

function move(id: string, column: string, agentId?: string) {
  const call = { tool: 'mcp__kanban__move_ticket', id, column } as const
  return agentId === undefined ? call : { ...call, agentId }
}

describe('the move hook', () => {
  test('a move to In progress becomes the session ticket', async ($, on) => {
    const engine = host(on, [{ text: movedText('TL-12', 'in_progress', 'TL-10') }])
    await $.tool.call(move('TL-12', 'in_progress'))
    expect(engine.stored()).toEqual({ id: 'TL-12', trail: ['TL-10', 'TL-2'] })
  })

  test('keeps the sub-ticket when its grandparent and then its parent move', async ($, on) => {
    const engine = host(on, [
      { text: movedText('TL-12', 'in_progress', 'TL-10') },
      { text: movedText('TL-2', 'in_progress', null) },
      { text: movedText('TL-10', 'in_progress', 'TL-2') },
    ])
    await $.tool.call(move('TL-12', 'in_progress'))
    await $.tool.call(move('TL-2', 'in_progress'))
    await $.tool.call(move('TL-10', 'in_progress'))
    expect(engine.stored()).toEqual({ id: 'TL-12', trail: ['TL-10', 'TL-2'] })
  })

  test('does not read the board for a move of a ticket above it', async ($, on) => {
    const engine = host(on, [
      { text: movedText('TL-12', 'in_progress', 'TL-10') },
      { text: movedText('TL-10', 'in_progress', 'TL-2') },
    ])
    await $.tool.call(move('TL-12', 'in_progress'))
    await $.tool.call(move('TL-10', 'in_progress'))
    expect(engine.boardReads).toEqual(['http://127.0.0.1:4180/api/tickets/TL-12'])
  })

  test('does not read the board for a move out of In progress', async ($, on) => {
    const engine = host(on, [{ text: movedText('TL-12', 'done', 'TL-10') }])
    await $.tool.call(move('TL-12', 'done'))
    expect(engine.boardReads).toEqual([])
  })

  test('with the board down, knows only the parent, and logs why', async ($, on) => {
    const engine = host(
      on,
      [{ text: movedText('TL-12', 'in_progress', 'TL-10') }],
      undefined,
      'down',
    )
    await $.tool.call(move('TL-12', 'in_progress'))
    expect(engine.stored()).toEqual({ id: 'TL-12', trail: ['TL-10'] })
    // A failing fetch beneath reaches the plugin as the engine's own error.
    expect(engine.logged.length).toBe(1)
    expect(
      engine.logged[0]!.startsWith(
        'kanban: the trail of TL-12 is not known, so its parent alone: the board was not reached: ',
      ),
    ).toBe(true)
  })

  test('with the board slow, takes a trail that comes just inside 2 s', async ($, on) => {
    const engine = host(
      on,
      [{ text: movedText('TL-12', 'in_progress', 'TL-10') }],
      undefined,
      'slow',
    )
    const pending = $.tool.call(move('TL-12', 'in_progress'))
    await engine.clock.advance(1_999)
    await pending
    expect(engine.stored()).toEqual({ id: 'TL-12', trail: ['TL-10', 'TL-2'] })
  })

  test('with the board hung, knows only the parent after 2 s', async ($, on) => {
    const engine = host(
      on,
      [{ text: movedText('TL-12', 'in_progress', 'TL-10') }],
      undefined,
      'hung',
    )
    const pending = $.tool.call(move('TL-12', 'in_progress'))
    await engine.clock.advance(2_000)
    await pending
    expect(engine.stored()).toEqual({ id: 'TL-12', trail: ['TL-10'] })
    expect(engine.logged).toEqual([
      'kanban: the trail of TL-12 is not known, so its parent alone: ' +
        'the board did not answer in time',
    ])
  })

  test('reads the session ticket it holds: the sub-ticket done hands over to its parent', async ($, on) => {
    const engine = host(on, [
      { text: movedText('TL-12', 'in_progress', 'TL-10') },
      { text: movedText('TL-12', 'done', 'TL-10') },
    ])
    await $.tool.call(move('TL-12', 'in_progress'))
    await $.tool.call(move('TL-12', 'done'))
    expect(engine.stored()).toEqual({ id: 'TL-10', trail: ['TL-2'] })
  })

  test('a refused move changes nothing, even when its text reads as a ticket', async ($, on) => {
    const engine = host(on, [{ text: movedText('TL-12', 'in_progress', 'TL-10'), isError: true }])
    await $.tool.call(move('TL-12', 'in_progress'))
    expect(engine.stored()).toBeUndefined()
  })

  test('a denied move changes nothing', async ($, on) => {
    const engine = host(on, [{ deny: 'Not now.' }])
    await $.tool.call(move('TL-12', 'in_progress'))
    expect(engine.stored()).toBeUndefined()
  })

  test("a subagent's move changes nothing", async ($, on) => {
    const engine = host(on, [{ text: movedText('TL-12', 'in_progress', 'TL-10') }])
    await $.tool.call(move('TL-12', 'in_progress', 'a1'))
    expect(engine.stored()).toBeUndefined()
  })

  test('a write that lost to another move reads the state again, and the trail once', async ($, on) => {
    const engine = host(on, [{ text: movedText('TL-13', 'in_progress', 'TL-10') }], {
      value: { id: 'TL-12', trail: ['TL-10'] },
      reads: 1,
    })
    await $.tool.call(move('TL-13', 'in_progress'))
    expect(engine.tries()).toBe(2)
    expect(engine.stored()).toEqual({ id: 'TL-13', trail: ['TL-10', 'TL-2'] })
    expect(engine.boardReads).toEqual(['http://127.0.0.1:4180/api/tickets/TL-13'])
  })

  test('reads the trail when another move makes this one take over', async ($, on) => {
    const engine = host(on, [{ text: movedText('TL-12', 'in_progress', 'TL-10') }], {
      initial: { id: 'TL-14', trail: ['TL-12', 'TL-10', 'TL-2'] },
      value: { id: 'TL-20', trail: [] },
      reads: 1,
    })
    await $.tool.call(move('TL-12', 'in_progress'))
    expect(engine.stored()).toEqual({ id: 'TL-12', trail: ['TL-10', 'TL-2'] })
    expect(engine.boardReads).toEqual(['http://127.0.0.1:4180/api/tickets/TL-12'])
  })

  test('a write that loses three times stops and logs it', async ($, on) => {
    const racing = { id: 'TL-12', trail: ['TL-10'] }
    const engine = host(on, [{ text: movedText('TL-13', 'in_progress', 'TL-10') }], {
      value: racing,
      reads: 3,
    })
    await $.tool.call(move('TL-13', 'in_progress'))
    expect(engine.tries()).toBe(3)
    expect(engine.stored()).toEqual(racing)
    expect(engine.logged).toEqual(['kanban: the session ticket was not saved after 3 tries'])
  })

  test("gives the tool's result back unchanged", async ($, on) => {
    host(on, [{ text: movedText('TL-12', 'in_progress', 'TL-10') }])
    const result = await $.tool.call(move('TL-12', 'in_progress'))
    expect(result.text).toBe(movedText('TL-12', 'in_progress', 'TL-10'))
    expect(result.result).toBe(movedText('TL-12', 'in_progress', 'TL-10'))
  })
})
