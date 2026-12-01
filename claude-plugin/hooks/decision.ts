import type { BuiltinToolInputs } from 'claude-code'

// Turns AskUserQuestion's questions and answers into the board's decision
// requests. Pure: no calls on `$`.

export type Question = BuiltinToolInputs['AskUserQuestion']['questions'][number]

// The body of `POST /api/tickets/{id}/decisions`.
export type Ask = { question: string; options: AskOption[]; askedBy: string }
export type AskOption = { label: string; cost: string; recommended: boolean }

// The board's limits, in characters (code points) after a trim, as the
// server's `board.limits` sets them; the contract check sends texts at them.
const questionCharsMax = 500
const optionLabelCharsMax = 100
const optionCostCharsMax = 200

// The board's decision for one question, or null for a question it cannot
// hold: one without options.
export function toAsk(question: Question, askedBy: string): Ask | null {
  if (question.options.length === 0) return null

  const recommendedAt = recommendedIndex(question.options)
  const options = question.options.map((option, index) => ({
    label: cut(withoutMark(option.label), optionLabelCharsMax),
    cost: cut(option.description, optionCostCharsMax),
    recommended: index === recommendedAt,
  }))
  return { question: cut(question.question, questionCharsMax), options, askedBy }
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

// The text trimmed and, when it is longer than `charsMax`, cut to that many
// characters with an ellipsis last, so the board takes it whole.
function cut(text: string, charsMax: number): string {
  const characters = Array.from(text.trim())
  if (characters.length <= charsMax) return characters.join('')
  return characters.slice(0, charsMax - 1).join('') + '…'
}
