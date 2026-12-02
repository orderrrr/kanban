import { describe, expect, mock, test } from 'claude-code/testing'
import type { HttpResponse, On, ToolCallResult } from 'claude-code'
import { toAsk } from './decision.ts'
import {
  cacheQuestion,
  labelAnswer,
  otherAnswer,
  rejected,
  rejectedUnstored,
  textAnswer,
  twoQuestions,
  type Recorded,
} from './fixtures.ts'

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

// Gives each ask a decision D-1, D-2, … and takes each answer.
function asking(): Reply {
  let count = 0
  return (sent) => {
    if (sent.method === 'PUT') return answer(200, { id: sent.url.split('/')[5] })
    count += 1
    return answer(201, { id: `D-${count}` })
  }
}

// The engine beneath the plugin, for one AskUserQuestion call: the session's
// ticket, the board, the dialog's result and the debug log.
function host(
  on: On,
  setting: { ticket: string | null; reply: Reply; dialog: ToolCallResult<'AskUserQuestion'> },
): { sent: Sent[]; logged: string[]; order: string[]; asks: () => Sent[] } {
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
  return { sent, logged, order, asks: () => sent.filter((each) => each.method === 'POST') }
}

function call(recorded: Recorded) {
  return { tool: 'AskUserQuestion', ...recorded.input } as const
}

describe('the AskUserQuestion hook: asking', () => {
  test("asks each question on the session's ticket", async ($, on) => {
    mock.clock(on)
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: labelAnswer.result })
    await $.tool.call(call(labelAnswer))
    expect(engine.asks()).toEqual([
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
    expect(engine.asks()).toEqual(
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
    expect(engine.logged).toEqual(['kanban: no session ticket and the inboxTicket option is empty'])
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
      expect(engine.asks().map((each) => each.url)).toEqual([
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
    expect(engine.logged).toEqual(['kanban: TL-12 refused it: not_found'])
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
      expect(engine.logged).toEqual(['kanban: TL-5 refused it: not_found'])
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
    expect(engine.logged).toEqual(['kanban: TL-12 refused it: bad_options'])
  })
})

describe('the AskUserQuestion hook: recording', () => {
  test('records each answer on its decision, and names them for the model', async ($, on) => {
    mock.clock(on)
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: twoQuestions.result })
    const result = await $.tool.call(call(twoQuestions))
    expect(engine.sent.filter((each) => each.method === 'PUT')).toEqual([
      {
        url: 'http://127.0.0.1:4180/api/decisions/D-1/answer',
        method: 'PUT',
        body: { answer: { option: 2 } },
      },
      {
        url: 'http://127.0.0.1:4180/api/decisions/D-2/answer',
        method: 'PUT',
        body: { answer: { option: 0 } },
      },
    ])
    expect(result.context).toEqual(['Board: D-1 on TL-12 answered; D-2 on TL-12 answered.'])
    expect(result.result).toEqual(twoQuestions.result.result)
  })

  test('records a typed answer as "other"', async ($, on) => {
    mock.clock(on)
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: otherAnswer.result })
    await $.tool.call(call(otherAnswer))
    expect(engine.sent[1]?.body).toEqual({ answer: { other: 'show me the numbers first.' } })
  })

  for (const [name, recorded] of [
    ['with its reason stored', rejected],
    ['with nothing stored', rejectedUnstored],
  ] as const) {
    test(`a rejected dialog, ${name}, leaves its decision open`, async ($, on) => {
      mock.clock(on)
      const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: recorded.result })
      const result = await $.tool.call(call(recorded))
      expect(engine.sent.map((each) => each.method)).toEqual(['POST'])
      expect(result.isError).toBe(true)
      expect(result.context).toEqual(['Board: D-1 on TL-12 left open.'])
    })
  }

  test('a dialog that closed itself leaves its decision open', async ($, on) => {
    mock.clock(on)
    const answered = labelAnswer.result
    if (answered.isError === true || answered.deny !== undefined) throw new Error('answered')
    const dialog = { ...answered, result: { ...answered.result, afkTimeoutMs: 60_000 } }
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog })
    await $.tool.call(call(labelAnswer))
    expect(engine.sent.map((each) => each.method)).toEqual(['POST'])
  })

  test('a dialog that asked for more questions leaves its decision open', async ($, on) => {
    mock.clock(on)
    const answered = labelAnswer.result
    if (answered.isError === true || answered.deny !== undefined) throw new Error('answered')
    const dialog = { ...answered, result: { ...answered.result, followUp: true } }
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog })
    await $.tool.call(call(labelAnswer))
    expect(engine.sent.map((each) => each.method)).toEqual(['POST'])
  })

  test('with the board down, gives the result and tells the model to record it', async ($, on) => {
    mock.clock(on)
    const reply: Reply = () => Promise.reject(new Error('connection refused'))
    const engine = host(on, { ticket: 'TL-12', reply, dialog: labelAnswer.result })
    const result = await $.tool.call(call(labelAnswer))
    expect(result.result).toEqual(labelAnswer.result.result)
    expect(result.context).toEqual([
      'Board: question 1 is not on the board. Record the answers that are not on the board with record_decision.',
    ])
    // A failing fetch beneath reaches the plugin as the engine's own error.
    expect(engine.logged.length).toBe(1)
    expect(engine.logged[0]!.startsWith('kanban: not reached: ')).toBe(true)
  })

  test('with the board hung, gives the result 2 s after the answer', async ($, on) => {
    const clock = mock.clock(on)
    host(on, { ticket: 'TL-12', reply: () => new Promise(() => {}), dialog: labelAnswer.result })
    let isDone = false
    const pending = $.tool.call(call(labelAnswer)).then((result) => {
      isDone = true
      return result
    })
    await clock.advance(1_999)
    expect(isDone).toBe(false)
    await clock.advance(1)
    const result = await pending
    expect(result.result).toEqual(labelAnswer.result.result)
    expect(result.context).toEqual([
      'Board: question 1 is not on the board. Record the answers that are not on the board with record_decision.',
    ])
  })

  test('an answer the board did not take leaves the decision open, and says so', async ($, on) => {
    mock.clock(on)
    const reply: Reply = (sent) =>
      sent.method === 'PUT' ? answer(409, { code: 'already_decided' }) : answer(201, { id: 'D-7' })
    const engine = host(on, { ticket: 'TL-12', reply, dialog: labelAnswer.result })
    const result = await $.tool.call(call(labelAnswer))
    expect(result.context).toEqual([
      'Board: D-7 on TL-12 left open, its answer not recorded. Record the answers that are not on the board with record_decision.',
    ])
    expect(engine.logged).toEqual(['kanban: D-7 refused the answer: already_decided'])
  })

  test('an answer the board takes too long to confirm says so, without asking for a second record', async ($, on) => {
    const clock = mock.clock(on)
    const reply: Reply = (sent) =>
      sent.method === 'PUT' ? new Promise(() => {}) : answer(201, { id: 'D-7' })
    host(on, { ticket: 'TL-12', reply, dialog: labelAnswer.result })
    const pending = $.tool.call(call(labelAnswer))
    await clock.advance(2_000)
    const result = await pending
    expect(result.context).toEqual([
      'Board: D-7 on TL-12 answered but not confirmed (check it with get_decision).',
    ])
  })

  test('with no ticket, tells the model nothing is on the board', async ($, on) => {
    mock.clock(on)
    host(on, { ticket: null, reply: asking(), dialog: labelAnswer.result })
    const result = await $.tool.call(call(labelAnswer))
    expect(result.context).toEqual([
      "Board: this session has no ticket and the plugin's inboxTicket option is empty, so nothing is on the board. Record the answers that are not on the board with record_decision.",
    ])
  })

  test('with no ticket and a rejected dialog, adds no line', async ($, on) => {
    mock.clock(on)
    host(on, { ticket: null, reply: asking(), dialog: rejected.result })
    const result = await $.tool.call(call(rejected))
    expect(result.context).toBeUndefined()
  })

  test('with no ticket and no question with options, adds no line', async ($, on) => {
    mock.clock(on)
    host(on, { ticket: null, reply: asking(), dialog: textAnswer.result })
    const result = await $.tool.call(call(textAnswer))
    expect(result.context).toBeUndefined()
  })

  test('a rejected dialog with the board down asks for no record', async ($, on) => {
    mock.clock(on)
    const reply: Reply = () => answer(500, {})
    host(on, { ticket: 'TL-12', reply, dialog: rejected.result })
    const result = await $.tool.call(call(rejected))
    expect(result.context).toEqual(['Board: question 1 is not on the board.'])
  })

  test('one question answered and one left blank', async ($, on) => {
    mock.clock(on)
    const answered = twoQuestions.result
    if (answered.isError === true || answered.deny !== undefined) throw new Error('answered')
    const first = twoQuestions.input.questions[0]!.question
    const dialog = {
      ...answered,
      result: { ...answered.result, answers: { [first]: 'No cache' } },
    }
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog })
    const result = await $.tool.call(call(twoQuestions))
    expect(engine.sent.filter((each) => each.method === 'PUT').length).toBe(1)
    expect(result.context).toEqual(['Board: D-1 on TL-12 answered; D-2 on TL-12 left open.'])
  })

  test('an ask that lands after the time is up sends no answer', async ($, on) => {
    const clock = mock.clock(on)
    const reply: Reply = async (sent) => {
      if (sent.method === 'POST') await clock.sleep(2_500)
      return asking()(sent)
    }
    const engine = host(on, { ticket: 'TL-12', reply, dialog: labelAnswer.result })
    const pending = $.tool.call(call(labelAnswer))
    await clock.advance(2_000)
    const result = await pending
    await clock.advance(1_000)
    expect(engine.sent.map((each) => each.method)).toEqual(['POST'])
    expect(result.context).toEqual([
      'Board: question 1 is not on the board. Record the answers that are not on the board with record_decision.',
    ])
  })

  test('adds no line when no question could be a decision', async ($, on) => {
    mock.clock(on)
    host(on, { ticket: 'TL-12', reply: asking(), dialog: textAnswer.result })
    const result = await $.tool.call(call(textAnswer))
    expect(result.context).toBeUndefined()
  })

  test('a denied call is given back as it was', async ($, on) => {
    mock.clock(on)
    const engine = host(on, { ticket: 'TL-12', reply: asking(), dialog: { deny: 'Not now.' } })
    const result = await $.tool.call(call(labelAnswer))
    expect(result.deny).toBe('Not now.')
    expect(engine.sent.map((each) => each.method)).toEqual(['POST'])
  })
})
