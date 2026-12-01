import { describe, expect, test } from 'claude-code/testing'
import type { On } from 'claude-code'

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

// The engine beneath the plugin: each `move_ticket` call takes the next
// answer; `$.state` lives in memory with a version. `race`, when given, is
// written by another move right after each of the hook's first `reads`
// reads. The debug log is kept.
function host(
  on: On,
  answers: MoveResult[],
  race?: { value: unknown; reads: number },
): { stored: () => unknown; tries: () => number; logged: string[] } {
  let stored: unknown
  let version = 0
  let racesLeft = race?.reads ?? 0
  let tries = 0
  const logged: string[] = []
  on('ui.log', (_, e) => {
    logged.push(e.text)
    return { value: undefined }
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
  return { stored: () => stored, tries: () => tries, logged }
}

function move(id: string, column: string, agentId?: string) {
  const call = { tool: 'mcp__kanban__move_ticket', id, column } as const
  return agentId === undefined ? call : { ...call, agentId }
}

describe('the move hook', () => {
  test('a move to In progress becomes the session ticket', async ($, on) => {
    const engine = host(on, [{ text: movedText('TL-12', 'in_progress', 'TL-10') }])
    await $.tool.call(move('TL-12', 'in_progress'))
    expect(engine.stored()).toEqual({ id: 'TL-12', parent: 'TL-10' })
  })

  test('reads the session ticket it holds: the sub-ticket done hands over to its parent', async ($, on) => {
    const engine = host(on, [
      { text: movedText('TL-12', 'in_progress', 'TL-10') },
      { text: movedText('TL-12', 'done', 'TL-10') },
    ])
    await $.tool.call(move('TL-12', 'in_progress'))
    await $.tool.call(move('TL-12', 'done'))
    expect(engine.stored()).toEqual({ id: 'TL-10', parent: null })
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

  test('a write that lost to another move reads again', async ($, on) => {
    const engine = host(on, [{ text: movedText('TL-13', 'in_progress', 'TL-10') }], {
      value: { id: 'TL-12', parent: 'TL-10' },
      reads: 1,
    })
    await $.tool.call(move('TL-13', 'in_progress'))
    expect(engine.stored()).toEqual({ id: 'TL-13', parent: 'TL-10' })
  })

  test('a write that loses three times stops and logs it', async ($, on) => {
    const racing = { id: 'TL-12', parent: 'TL-10' }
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
