import type { BuiltinToolInputs, ToolCallResult } from 'claude-code'
import type { Question } from './decision.ts'

// AskUserQuestion calls with the shapes recorded from real sessions (01/12/2026)
// and every text the operator or the model wrote replaced by neutral text;
// core's own texts are as recorded. The last one is made from the
// result's type, as no recorded call had a question without options. The
// file also holds the tests' own character count, separate from the code's,
// so a test does not check the code against itself.

// The length of a text in characters (code points), as the board counts.
export function chars(text: string): number {
  return Array.from(text).length
}

// One call: what the model asked, and what the tool gave back.
export type Recorded = {
  input: BuiltinToolInputs['AskUserQuestion']
  result: ToolCallResult<'AskUserQuestion'>
}

function pairsOf(answers: Record<string, string>): string {
  return Object.entries(answers)
    .map(([question, answer]) => `"${question}"="${answer}"`)
    .join(', ')
}

// The text core gives the model when every answer is a label, as recorded.
function labelsText(answers: Record<string, string>): string {
  return `Your questions have been answered: ${pairsOf(answers)}. You can now continue with these answers in mind.`
}

// The text core gives the model when an answer was typed, as recorded.
function typedText(answers: Record<string, string>): string {
  return `The user answered: ${pairsOf(answers)}. Read the answers carefully — they may request clarification, changes, or that you not proceed — and follow what they actually say.`
}

function answered(
  questions: Question[],
  answers: Record<string, string>,
  text: (answers: Record<string, string>) => string = labelsText,
): Recorded {
  return {
    input: { questions },
    result: { result: { questions, answers, annotations: {} }, text: text(answers) },
  }
}

export const cacheQuestion: Question = {
  question: 'Which cache should the report page use?',
  header: 'Cache',
  multiSelect: false,
  options: [
    {
      label: 'Memory cache (Recommended)',
      description: 'Keeps the last 100 reports in memory. Cost: a restart empties it.',
    },
    { label: 'Disk cache', description: 'Keeps reports in files. Cost: a folder to clean.' },
    { label: 'No cache', description: 'Reads every report again. Cost: slower pages.' },
  ],
}

// The answer is a label that is not the recommended one.
export const labelAnswer = answered([cacheQuestion], { [cacheQuestion.question]: 'Disk cache' })

// The answer is the recommended label, with its "(Recommended)" ending.
export const recommendedAnswer = answered([cacheQuestion], {
  [cacheQuestion.question]: 'Memory cache (Recommended)',
})

// The operator typed an answer under "Other".
export const otherAnswer = answered(
  [cacheQuestion],
  { [cacheQuestion.question]: 'show me the numbers first.' },
  typedText,
)

const checksQuestion: Question = {
  question: 'Which checks should run before each release?',
  header: 'Checks',
  multiSelect: true,
  options: [
    { label: 'Unit tests (Recommended)', description: 'Fast, and they catch most breaks.' },
    { label: 'Browser checks', description: 'Slow, and they catch layout breaks.' },
    { label: 'Load test', description: 'Ten minutes, and it catches slow pages.' },
  ],
}

// A multi-select answer: the chosen labels joined with ", ".
export const multiSelectAnswer = answered([checksQuestion], {
  [checksQuestion.question]: 'Unit tests (Recommended), Load test',
})

const rejectedText =
  "The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). STOP what you are doing and wait for the user to tell you how to proceed."

// The operator rejected the dialog, and core stored its reason.
export const rejected: Recorded = {
  input: { questions: [cacheQuestion] },
  result: { isError: true, result: 'User rejected tool use', text: rejectedText },
}

// The operator rejected the dialog, and core stored nothing (about half the
// recorded rejections).
export const rejectedUnstored: Recorded = {
  input: { questions: [cacheQuestion] },
  result: { isError: true, result: undefined, text: rejectedText },
}

const colourQuestion: Question = {
  question: 'Which colour should a late card get?',
  header: 'Colour',
  multiSelect: false,
  options: [
    { label: 'Red (Recommended)', description: 'Stands out. Cost: red also marks errors.' },
    { label: 'Orange', description: 'Softer. Cost: less easy to see.' },
  ],
}

// Two questions in one call, both answered.
export const twoQuestions = answered([cacheQuestion, colourQuestion], {
  [cacheQuestion.question]: 'No cache',
  [colourQuestion.question]: 'Red (Recommended)',
})

// Over the board's limits: a question of 555 characters, and descriptions of
// 251 and 223, the first with a "Cost:" part that fits on its own.
const longQuestion: Question = {
  question: [
    'Should the export job write one file for each team, or one file for the whole board?',
    'Today the job writes one file, and a team that wants only its own cards must filter it by hand.',
    'One file for each team means more files to keep, and a card that moves between teams shows in two files until the next run.',
    'One file for the whole board keeps a single place to look, but the file grows with every team, and a slow reader holds it open for longer.',
    'The job runs at night, so its time is not the question here; the readers are.',
    'Which shape should the job write?',
  ].join(' '),
  header: 'Export',
  multiSelect: false,
  options: [
    {
      label: 'One file per team (Recommended)',
      description: [
        'The job writes one file for each team, named after the team, in the same folder as today.',
        'A team reads only its own cards, and a new team gets its own file on the next run.',
        'Cost: more files to keep, and a moved card is in two files until the next run.',
      ].join(' '),
    },
    {
      label: 'One file for the board',
      description: [
        'The job keeps writing one file for the whole board, as it does today, with no change to its readers.',
        'Each team filters the file by hand, which takes a few minutes each morning, and the file grows with every team that joins.',
      ].join(' '),
    },
  ],
}

export const longTexts = answered([longQuestion], {
  [longQuestion.question]: 'One file per team (Recommended)',
})

const fontQuestion: Question = {
  question: 'Which font should the printed board use?',
  header: 'Font',
  multiSelect: false,
  options: [
    { label: 'Serif', description: 'Easier to read on paper.' },
    { label: 'Sans serif', description: 'Matches the screen.' },
  ],
}

// No option ends in "(Recommended)".
export const noRecommended = answered([fontQuestion], { [fontQuestion.question]: 'Serif' })

// Made from the result's type: a question with no options ("text" kind).
const nameQuestion: Question = {
  question: 'What should the new column be called?',
  header: 'Name',
  multiSelect: false,
  options: [],
}

const nameAnswers = { [nameQuestion.question]: 'Waiting' }

export const textAnswer: Recorded = {
  input: { questions: [nameQuestion] },
  result: {
    result: {
      questions: [{ ...nameQuestion, kind: 'text' }],
      answers: nameAnswers,
      annotations: {},
    },
    text: typedText(nameAnswers),
  },
}

export const allRecorded: readonly Recorded[] = [
  labelAnswer,
  recommendedAnswer,
  otherAnswer,
  multiSelectAnswer,
  rejected,
  rejectedUnstored,
  twoQuestions,
  longTexts,
  noRecommended,
  textAnswer,
]
