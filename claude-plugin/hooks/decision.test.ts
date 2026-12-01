import { describe, expect, test } from 'claude-code/testing'
import { toAsk, type Question } from './decision.ts'
import { cacheQuestion, longTexts, noRecommended, textAnswer } from './fixtures.ts'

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
