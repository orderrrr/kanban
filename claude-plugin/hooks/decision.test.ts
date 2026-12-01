import { describe, expect, test } from 'claude-code/testing'
import { toAsk } from './decision.ts'
import { cacheQuestion, longTexts, textAnswer } from './fixtures.ts'

function chars(text: string): number {
  return Array.from(text).length
}

describe('toAsk: the question and the options', () => {
  test('keeps texts that fit, and names who asked', () => {
    const ask = toAsk(cacheQuestion, 'claude-1a2b3c4d')
    expect(ask?.question).toBe('Which cache should the report page use?')
    expect(ask?.options.map((option) => option.label)).toEqual([
      'Memory cache (Recommended)',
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
