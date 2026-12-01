import { describe, expect, mock, test } from 'claude-code/testing'
import type { HttpResponse, On, ToolCallResult } from 'claude-code'
import { toAsk } from './decision.ts'
import { cacheQuestion, labelAnswer, textAnswer, twoQuestions, type Recorded } from './fixtures.ts'

const sessionId = '1a2b3c4d-0000-4000-8000-000000000000'

type Sent = { url: string; method: string; body: unknown }

// The board beneath the plugin: it records each request and answers with
// `reply(sent)`, which may never settle (a hung board).
type Reply = (sent: Sent) => Promise<HttpResponse>

function answer(status: number, body: unknown): Promise<HttpResponse> {
  return Promise.resolve({
    status,
    ok: status >= 200 && status < 300,
    headers: {},
    text: JSON.stringify(body),
  })
}

// Gives each ask a decision D-1, D-2, … on the ticket it was asked on.
function asking(): Reply {
  let count = 0
  return (sent) => {
    count += 1
    const ticketId = sent.url.split('/tickets/')[1]?.split('/')[0]
    return answer(201, { id: `D-${count}`, ticketId })
  }
}

// The engine beneath the plugin, for one AskUserQuestion call: the session's
// ticket, the board, the dialog's result and the debug log.
function host(
  on: On,
  setting: { ticket: string | null; reply: Reply; dialog: ToolCallResult<'AskUserQuestion'> },
): { sent: Sent[]; logged: string[]; order: string[] } {
  const sent: Sent[] = []
  const logged: string[] = []
  const order: string[] = []
  const ticket = setting.ticket === null ? null : { id: setting.ticket, parent: null }
  on('state.get', () => ({ value: { value: ticket, version: 1 } }))
  on('session.id', () => ({ value: sessionId }))
  on('ui.log', (_, e) => {
    logged.push(e.text)
    return { value: undefined }
  })
  on('http.fetch', async (_, e) => {
    const request = {
      url: e.url,
      method: e.init?.method ?? 'GET',
      body: JSON.parse(String(e.init?.body)),
    }
    sent.push(request)
    order.push(`board ${request.method}`)
    return { value: await setting.reply(request) }
  })
  on('tool.call', () => {
    order.push('dialog')
    return setting.dialog
  })
  return { sent, logged, order }
}

function call(recorded: Recorded) {
  return { tool: 'AskUserQuestion', ...recorded.input } as const
}

describe('the AskUserQuestion hook: asking', () => {
  test("asks each question on the session's ticket", async ($, on) => {
    mock.clock(on)
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: labelAnswer.result })
    await $.tool.call(call(labelAnswer))
    expect(engine.sent).toEqual([
      {
        url: 'http://127.0.0.1:4180/api/tickets/TL-12/decisions',
        method: 'POST',
        body: toAsk(cacheQuestion, 'claude-1a2b3c4d'),
      },
    ])
  })

  test('asks each of two questions once', async ($, on) => {
    mock.clock(on)
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: twoQuestions.result })
    await $.tool.call(call(twoQuestions))
    expect(engine.sent).toEqual(
      twoQuestions.input.questions.map((question) => ({
        url: 'http://127.0.0.1:4180/api/tickets/TL-12/decisions',
        method: 'POST',
        body: toAsk(question, 'claude-1a2b3c4d'),
      })),
    )
  })

  test('skips a question without options', async ($, on) => {
    mock.clock(on)
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: textAnswer.result })
    await $.tool.call(call(textAnswer))
    expect(engine.sent).toEqual([])
  })

  test(
    'asks on the Inbox when the session has no ticket',
    { options: { inboxTicket: 'TL-5' } },
    async ($, on) => {
      mock.clock(on)
      const engine = host(on, { ticket: null, reply: asking(), dialog: labelAnswer.result })
      await $.tool.call(call(labelAnswer))
      expect(engine.sent[0]?.url).toBe('http://127.0.0.1:4180/api/tickets/TL-5/decisions')
    },
  )

  test(
    "asks on the session's ticket, not the Inbox, when there are both",
    { options: { inboxTicket: 'TL-5' } },
    async ($, on) => {
      mock.clock(on)
      const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: labelAnswer.result })
      await $.tool.call(call(labelAnswer))
      expect(engine.sent[0]?.url).toBe('http://127.0.0.1:4180/api/tickets/TL-12/decisions')
    },
  )

  test(
    'drops a slash at the end of the board URL',
    { options: { boardUrl: 'http://127.0.0.1:4211/' } },
    async ($, on) => {
      mock.clock(on)
      const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: labelAnswer.result })
      await $.tool.call(call(labelAnswer))
      expect(engine.sent[0]?.url).toBe('http://127.0.0.1:4211/api/tickets/TL-12/decisions')
    },
  )

  test('asks nothing, and logs why, with no ticket and no Inbox', async ($, on) => {
    mock.clock(on)
    const engine = host(on, { ticket: null, reply: asking(), dialog: labelAnswer.result })
    const result = await $.tool.call(call(labelAnswer))
    expect(engine.sent).toEqual([])
    expect(engine.logged).toEqual([
      'kanban: no session ticket and no Inbox ticket, so the questions are not on the board',
    ])
    expect(result.result).toEqual(labelAnswer.result.result)
  })

  test(
    'asks once more on the Inbox when the ticket is gone',
    { options: { inboxTicket: 'TL-5' } },
    async ($, on) => {
      mock.clock(on)
      const reply: Reply = (sent) =>
        sent.url.includes('/TL-12/')
          ? answer(404, { code: 'not_found' })
          : answer(201, { id: 'D-1' })
      const engine = host(on, { ticket: 'TL-12', reply, dialog: labelAnswer.result })
      await $.tool.call(call(labelAnswer))
      expect(engine.sent.map((each) => each.url)).toEqual([
        'http://127.0.0.1:4180/api/tickets/TL-12/decisions',
        'http://127.0.0.1:4180/api/tickets/TL-5/decisions',
      ])
    },
  )

  test('does not ask again when the ticket is gone and there is no Inbox', async ($, on) => {
    mock.clock(on)
    const reply: Reply = () => answer(404, { code: 'not_found' })
    const engine = host(on, { ticket: 'TL-12', reply, dialog: labelAnswer.result })
    await $.tool.call(call(labelAnswer))
    expect(engine.sent.length).toBe(1)
    expect(engine.logged).toEqual([
      'kanban: a question is not on the board: TL-12 refused it: not_found',
    ])
  })

  test(
    'does not ask again when the gone ticket is the Inbox',
    { options: { inboxTicket: 'TL-5' } },
    async ($, on) => {
      mock.clock(on)
      const reply: Reply = () => answer(404, { code: 'not_found' })
      const engine = host(on, { ticket: null, reply, dialog: labelAnswer.result })
      await $.tool.call(call(labelAnswer))
      expect(engine.sent.length).toBe(1)
      expect(engine.logged).toEqual([
        'kanban: a question is not on the board: TL-5 refused it: not_found',
      ])
    },
  )

  test('opens the dialog before the board answers', async ($, on) => {
    const clock = mock.clock(on)
    let release = () => {}
    const held = new Promise<void>((resolve) => {
      release = resolve
    })
    const reply: Reply = async (sent) => {
      await held
      return asking()(sent)
    }
    const engine = host(on, { ticket: 'TL-12', reply, dialog: labelAnswer.result })
    const result = $.tool.call(call(labelAnswer))
    await clock.settle()
    expect(engine.order).toEqual(['board POST', 'dialog'])
    release()
    await result
  })

  test('opens the dialog and gives its result when the board never answers', async ($, on) => {
    const clock = mock.clock(on)
    const engine = host(on, {
      ticket: 'TL-12',
      reply: () => new Promise(() => {}),
      dialog: labelAnswer.result,
    })
    const pending = $.tool.call(call(labelAnswer))
    await clock.settle()
    expect(engine.order).toEqual(['board POST', 'dialog'])
    await clock.advance(2_000)
    const result = await pending
    expect(result.result).toEqual(labelAnswer.result.result)
    expect(engine.logged).toEqual(['kanban: the board did not answer in time'])
  })

  test('logs a refused ask', async ($, on) => {
    mock.clock(on)
    const reply: Reply = () => answer(422, { code: 'bad_options' })
    const engine = host(on, { ticket: 'TL-12', reply, dialog: labelAnswer.result })
    await $.tool.call(call(labelAnswer))
    expect(engine.logged).toEqual([
      'kanban: a question is not on the board: TL-12 refused it: bad_options',
    ])
  })
})
