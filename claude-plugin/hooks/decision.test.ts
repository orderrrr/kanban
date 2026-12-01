import { describe, expect, test } from 'claude-code/testing'
import { toAnswer, toAsk, type Question } from './decision.ts'
import {
  cacheQuestion,
  labelAnswer,
  longTexts,
  multiSelectAnswer,
  noRecommended,
  otherAnswer,
  recommendedAnswer,
  textAnswer,
  twoQuestions,
  type Recorded,
} from './fixtures.ts'

function chars(text: string): number {
  return Array.from(text).length
}

describe('toAsk: the question and the options', () => {
  test('keeps texts that fit, and names who asked', () => {
    const ask = toAsk(cacheQuestion, 'claude-1a2b3c4d')
    expect(ask?.question).toBe('Which cache should the report page use?')
    expect(ask?.options.map((option) => option.label)).toEqual([
      'Memory cache',
      'Disk cache',
      'No cache',
    ])
    expect(ask?.askedBy).toBe('claude-1a2b3c4d')
  })

  test('cuts a question over 500 characters to 500, ending in an ellipsis', () => {
    const question = longTexts.input.questions[0]
    if (question === undefined) throw new Error('the fixture has a question')
    const ask = toAsk(question, 'claude-1a2b3c4d')
    expect(ask).not.toBeNull()
    expect(chars(ask!.question)).toBe(500)
    expect(ask!.question.endsWith('…')).toBe(true)
    expect(question.question.startsWith(ask!.question.slice(0, -1))).toBe(true)
  })

  test('keeps a question of exactly 500 characters whole', () => {
    const text = 'a'.repeat(499) + '?'
    const ask = toAsk({ ...cacheQuestion, question: text }, 'claude-1a2b3c4d')
    expect(ask?.question).toBe(text)
  })

  test('trims before it counts, as the board does', () => {
    const text = 'a'.repeat(500)
    const ask = toAsk({ ...cacheQuestion, question: '  ' + text + '\n' }, 'claude-1a2b3c4d')
    expect(ask!.question).toBe(text)
  })

  test('keeps a label of exactly 100 characters whole', () => {
    const label = 'b'.repeat(100)
    const options = [{ label, description: 'Long.' }, ...cacheQuestion.options.slice(1)]
    const ask = toAsk({ ...cacheQuestion, options }, 'claude-1a2b3c4d')
    expect(ask!.options[0]!.label).toBe(label)
  })

  test('cuts a label over 100 characters to 100', () => {
    const label = 'b'.repeat(120)
    const options = [{ label, description: 'Long.' }, ...cacheQuestion.options.slice(1)]
    const ask = toAsk({ ...cacheQuestion, options }, 'claude-1a2b3c4d')
    expect(chars(ask!.options[0]!.label)).toBe(100)
    expect(ask!.options[0]!.label.endsWith('…')).toBe(true)
  })

  test('counts characters, not UTF-16 units', () => {
    const text = '🙂'.repeat(500)
    const ask = toAsk({ ...cacheQuestion, question: text }, 'claude-1a2b3c4d')
    expect(ask?.question).toBe(text)
  })

  test('skips a question without options', () => {
    const question = textAnswer.input.questions[0]
    if (question === undefined) throw new Error('the fixture has a question')
    expect(toAsk(question, 'claude-1a2b3c4d')).toBeNull()
  })
})

describe('toAsk: the recommended option', () => {
  function recommended(question: Question): boolean[] {
    return toAsk(question, 'claude-1a2b3c4d')!.options.map((option) => option.recommended)
  }

  test('marks the option whose label ends in "(Recommended)"', () => {
    expect(recommended(cacheQuestion)).toEqual([true, false, false])
  })

  test('marks a later option that ends in "(Recommended)"', () => {
    const options = [
      { label: 'Disk cache', description: 'Files.' },
      { label: 'Memory cache (Recommended)', description: 'Memory.' },
    ]
    expect(recommended({ ...cacheQuestion, options })).toEqual([false, true])
  })

  test('marks the first option when none ends in "(Recommended)"', () => {
    expect(recommended(noRecommended.input.questions[0]!)).toEqual([true, false])
  })

  test('drops the "(Recommended)" ending, as the board marks the option itself', () => {
    const ask = toAsk(cacheQuestion, 'claude-1a2b3c4d')
    expect(ask!.options[0]!.label).toBe('Memory cache')
  })

  test('marks only the first of two that end in "(Recommended)"', () => {
    const options = [
      { label: 'Disk (Recommended)', description: 'Files.' },
      { label: 'Memory (Recommended)', description: 'Memory.' },
    ]
    expect(recommended({ ...cacheQuestion, options })).toEqual([true, false])
  })
})

describe('toAsk: the cost', () => {
  function costs(question: Question): string[] {
    return toAsk(question, 'claude-1a2b3c4d')!.options.map((option) => option.cost)
  }

  test('takes a short description whole', () => {
    expect(costs(noRecommended.input.questions[0]!)).toEqual([
      'Easier to read on paper.',
      'Matches the screen.',
    ])
  })

  test('takes the "Cost:" part of a description', () => {
    expect(costs(cacheQuestion)[0]).toBe('a restart empties it.')
  })

  test('takes the "Cost:" part of a long description, which fits', () => {
    const cost = costs(longTexts.input.questions[0]!)[0]!
    expect(cost).toBe('more files to keep, and a moved card is in two files until the next run.')
  })

  test('cuts a long description without a "Cost:" part to 200', () => {
    const question = longTexts.input.questions[0]!
    const cost = costs(question)[1]!
    expect(chars(cost)).toBe(200)
    expect(cost.endsWith('…')).toBe(true)
    expect(question.options[1]!.description.startsWith(cost.slice(0, -1))).toBe(true)
  })

  test('takes the whole description when "Cost:" ends it with nothing after', () => {
    const options = [
      { label: 'A', description: 'Fast. Cost:' },
      { label: 'B', description: 'Slow.' },
    ]
    expect(costs({ ...cacheQuestion, options })).toEqual(['Fast. Cost:', 'Slow.'])
  })

  test('gives a blank description a cost, as the board refuses a blank one', () => {
    const options = [
      { label: 'A', description: '  ' },
      { label: 'B', description: 'Slow.' },
    ]
    expect(costs({ ...cacheQuestion, options })).toEqual(['Not given.', 'Slow.'])
  })
})

describe('toAnswer', () => {
  // The answer to the call's question at `index`, as the board takes it.
  function answerOf(recorded: Recorded, index = 0) {
    if (recorded.result.isError === true || recorded.result.deny !== undefined) {
      throw new Error('the fixture is not answered')
    }
    return toAnswer(recorded.input.questions[index]!, recorded.result.result.answers)
  }

  test('a label gives its option', () => {
    expect(answerOf(labelAnswer)).toEqual({ option: 1 })
  })

  test('the recommended label, with its ending, gives its option', () => {
    expect(answerOf(recommendedAnswer)).toEqual({ option: 0 })
  })

  test('typed text gives "other"', () => {
    expect(answerOf(otherAnswer)).toEqual({ other: 'show me the numbers first.' })
  })

  test('a multi-select answer gives "other" with the labels', () => {
    expect(answerOf(multiSelectAnswer)).toEqual({ other: 'Unit tests (Recommended), Load test' })
  })

  test('each of two questions gets its own answer', () => {
    expect(answerOf(twoQuestions, 0)).toEqual({ option: 2 })
    expect(answerOf(twoQuestions, 1)).toEqual({ option: 0 })
  })

  test('a question with no answer gives none', () => {
    expect(toAnswer(cacheQuestion, {})).toBeNull()
    expect(toAnswer(cacheQuestion, { [cacheQuestion.question]: '  ' })).toBeNull()
  })

  test('an answer that is not text gives none', () => {
    expect(toAnswer(cacheQuestion, { [cacheQuestion.question]: 3 })).toBeNull()
  })

  test('keeps "other" text of exactly 2,000 characters whole', () => {
    const text = 'c'.repeat(2_000)
    expect(toAnswer(cacheQuestion, { [cacheQuestion.question]: text })).toEqual({ other: text })
  })

  test('cuts "other" text over 2,000 characters to 2,000', () => {
    const answer = toAnswer(cacheQuestion, { [cacheQuestion.question]: 'c'.repeat(2_100) })
    expect(answer).toEqual({ other: 'c'.repeat(1_999) + '…' })
  })

  test('a multi-select answer of one label gives its option', () => {
    const question = multiSelectAnswer.input.questions[0]!
    expect(toAnswer(question, { [question.question]: 'Load test' })).toEqual({ option: 2 })
  })

  test('a question without options gives none, as it has no decision', () => {
    expect(answerOf(textAnswer)).toBeNull()
  })
})
