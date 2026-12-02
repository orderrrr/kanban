import type { BuiltinToolInputs, ToolCallResult } from 'claude-code'

// Turns AskUserQuestion's questions and answers into the board's decision
// requests. Pure: no calls on `$`.

export type Question = BuiltinToolInputs['AskUserQuestion']['questions'][number]

// The body of `POST /api/tickets/{id}/decisions`, and of `POST /api/decisions`
// for a decision on the board.
export type Ask = { question: string; options: AskOption[]; askedBy: string }
export type AskOption = { label: string; cost: string; recommended: boolean }

// The body's `answer` in `PUT /api/decisions/{id}/answer`.
export type Answer = { option: number } | { other: string }

// The board's limits, in characters (code points) after a trim, as the
// server's `board.limits` sets them; the contract check sends texts at them.
const questionCharsMax = 500
const optionLabelCharsMax = 100
const optionCostCharsMax = 200
const otherAnswerCharsMax = 2_000

// Whether the board can hold the question as a decision: only a question
// with options can.
export function isDecision(question: Question): boolean {
  return question.options.length > 0
}

// The operator's answers (question text to answer text), or null when the
// operator did not choose: the call was refused, the dialog rejected, closed
// by itself after the operator was away, or turned into another round of
// questions.
export function answersOf(result: ToolCallResult<'AskUserQuestion'>): object | null {
  if (result.deny !== undefined) return null
  if (result.isError === true) return null
  if (result.result.afkTimeoutMs !== undefined) return null
  if (result.result.followUp === true) return null
  return result.result.answers
}

// The board's decision for one question, or null for a question it cannot
// hold.
export function toAsk(question: Question, askedBy: string): Ask | null {
  if (!isDecision(question)) return null

  const recommendedAt = recommendedIndex(question.options)
  const options = question.options.map((option, index) => ({
    label: cut(withoutMark(option.label), optionLabelCharsMax),
    cost: cut(costOf(option.description), optionCostCharsMax),
    recommended: index === recommendedAt,
  }))
  return { question: cut(question.question, questionCharsMax), options, askedBy }
}

// The board's answer to one question, from the tool's `answers` (question
// text to answer text), or null when it has no answer, or no options and so
// no decision. A label is its option; any other text (typed, or several
// labels from a multi-select) is "other".
export function toAnswer(question: Question, answers: object): Answer | null {
  if (!isDecision(question)) return null
  // The tool types `answers` as {}: this reads one value without a cast, and
  // only the object's own keys, so a question such as "constructor" is safe.
  const answer: unknown = Object.getOwnPropertyDescriptor(answers, question.question)?.value
  if (typeof answer !== 'string' || answer.trim() === '') return null
  const option = question.options.findIndex((each) => each.label.trim() === answer.trim())
  if (option !== -1) return { option }
  return { other: cut(answer, otherAnswerCharsMax) }
}

// The board takes exactly one recommended option. The tool asks the model to
// end the recommended label in "(Recommended)" and to put it first, so the
// first such label wins, and with none the first option is the one.
function recommendedIndex(options: Question['options']): number {
  const marked = options.findIndex((option) => option.label.trim().endsWith(recommendedMark))
  return marked === -1 ? 0 : marked
}

const recommendedMark = '(Recommended)'

// The label without its "(Recommended)" ending: the board shows its own
// mark on the recommended option.
function withoutMark(label: string): string {
  const trimmed = label.trim()
  if (!trimmed.endsWith(recommendedMark)) return trimmed
  return trimmed.slice(0, -recommendedMark.length)
}

// The board's cost is one line on what choosing the option costs. Questions
// asked by the operator's rules end each description with "Cost: …", which
// nearly always fits the field (`cut` handles the rest); a description
// without one is the cost whole. The board refuses a blank cost.
function costOf(description: string): string {
  const costAt = description.lastIndexOf(costMark)
  const costPart = costAt === -1 ? '' : description.slice(costAt + costMark.length).trim()
  if (costPart !== '') return costPart
  if (description.trim() !== '') return description.trim()
  return costNotGiven
}

const costMark = 'Cost:'
const costNotGiven = 'Not given.'

// The text trimmed and, when it is longer than `charsMax`, cut to that many
// characters with an ellipsis last, so the board takes it whole.
function cut(text: string, charsMax: number): string {
  const characters = Array.from(text.trim())
  if (characters.length <= charsMax) return characters.join('')
  return characters.slice(0, charsMax - 1).join('') + '…'
}
