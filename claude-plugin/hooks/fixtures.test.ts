import { expect, test } from 'claude-code/testing'
import { allRecorded, longTexts } from './fixtures.ts'

// tsc checks that each fixture fits the tool's input and result types
// (`Recorded`); these tests check what the types cannot.

function chars(text: string): number {
  return Array.from(text).length
}

test('every answer is keyed by one of the asked questions', () => {
  for (const recorded of allRecorded) {
    if (recorded.result.isError === true) continue
    if (recorded.result.deny !== undefined) continue
    const asked = recorded.input.questions.map((question) => question.question)
    for (const key of Object.keys(recorded.result.result.answers)) {
      expect(asked).toContain(key)
    }
  }
})

test('the long call passes the board limits it is meant to test', () => {
  const question = longTexts.input.questions[0]!
  expect(chars(question.question)).toBeGreaterThan(500)
  const descriptions = question.options.map((option) => option.description)
  expect(descriptions.length).toBe(2)
  for (const description of descriptions) {
    expect(chars(description)).toBeGreaterThan(200)
  }
  const costPart = descriptions[0]!.split('Cost:')[1]!.trim()
  expect(chars(costPart)).toBeGreaterThan(0)
  expect(chars(costPart)).toBeLessThanOrEqual(200)
  expect(descriptions[1]).not.toContain('Cost:')
})
