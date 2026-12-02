// The contract check: every ask and answer the plugin builds from the
// recorded calls, sent to a real kanban server, is accepted, and the board
// keeps what was sent. It starts its own server on its own port and file,
// never the live board, and stops only the process it started.
//
// Run from the plugin folder (Node strips the types of the .ts modules):
//   node checks/contract.mjs <path to the kanban server binary> [port]

import { spawn } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { boardFetch } from '../hooks/board.ts'
import { answersOf, toAnswer, toAsk } from '../hooks/decision.ts'
import { allRecorded } from '../hooks/fixtures.ts'
import { askOnBoard, recordAnswer } from '../hooks/mirror.ts'
import { trailOf } from '../hooks/session-ticket.ts'

const [serverPath, portText = '4211'] = process.argv.slice(2)
if (serverPath === undefined) {
  console.error('usage: node checks/contract.mjs <server binary> [port]')
  process.exit(2)
}
if (Number(portText) === 4180) {
  console.error('4180 is the live board; give another port.')
  process.exit(2)
}
const boardUrl = `http://127.0.0.1:${portText}`

// Node's fetch in the shape of the engine's fetch, which the plugin's
// modules take.
async function fetchLikeEngine(url, init) {
  const response = await fetch(url, init)
  return { status: response.status, ok: response.ok, headers: {}, text: await response.text() }
}

const failures = []
function check(isTrue, what) {
  if (!isTrue) failures.push(what)
}

// Waits until the scratch server answers. A server that exited (its port
// taken) is an error, so the check never writes to another board.
async function boardReady(server) {
  for (let tries = 0; tries < 100; tries += 1) {
    if (server.exitCode !== null || server.signalCode !== null)
      throw new Error('the scratch server exited: is the port taken?')
    try {
      await fetch(`${boardUrl}/api/levels/top`)
      return
    } catch {
      await new Promise((resolve) => setTimeout(resolve, 100)) // Not listening yet.
    }
  }
  throw new Error('the scratch server did not start')
}

async function createTicket(name, parent = null) {
  const reply = await boardFetch(fetchLikeEngine, boardUrl, {
    method: 'POST',
    path: '/api/tickets',
    body: { name, schedule: null, parent },
  })
  if (reply.kind !== 'done') throw new Error(`could not create a ticket: ${JSON.stringify(reply)}`)
  return reply.body.id
}

// The decision as the board keeps it. A decision just asked that cannot be
// read is a broken contract, so the check stops and names it.
async function decisionKept(id) {
  const response = await fetch(`${boardUrl}/api/decisions/${encodeURIComponent(id)}`)
  if (!response.ok) throw new Error(`could not read ${id}: ${response.status}`)
  return response.json()
}

// Asks the question on `ticket` (null: on the board) and records its answer
// with the hook's own functions, and checks what the board kept.
async function askAndAnswer(ticket, question, answers) {
  const ask = toAsk(question, 'claude-contract')
  if (ask === null) return
  const asked = await askOnBoard(fetchLikeEngine, boardUrl, ticket, ask)
  check(
    asked.kind === 'asked',
    `ask refused: ${question.question.slice(0, 40)}: ${JSON.stringify(asked)}`,
  )
  if (asked.kind !== 'asked') return
  const opened = await decisionKept(asked.decision)
  check(opened.ticketId === ticket, `kept on ${ticket ?? 'the board'}: ${opened.ticketId}`)
  check(opened.question === ask.question, `question kept: ${opened.question.slice(0, 40)}`)
  check(JSON.stringify(opened.options) === JSON.stringify(ask.options), 'options kept')
  const answer = answers === null ? null : toAnswer(question, answers)
  if (answer === null) return
  const outcome = await recordAnswer(fetchLikeEngine, boardUrl, asked, answer)
  check(outcome.kind === 'answered', `answer refused: ${JSON.stringify(outcome)}`)
  const decision = await decisionKept(asked.decision)
  check(decision.state.open === false, 'decided')
  check(
    JSON.stringify(decision.state.answer) === JSON.stringify(answer),
    `answer kept: ${JSON.stringify(answer)}`,
  )
  check(decision.state.decidedBy?.operator === true, 'decided by the operator')
}

// A port that already answers belongs to another server: never write there.
const isTaken = await fetch(`${boardUrl}/api/levels/top`).then(
  () => true,
  () => false, // Nothing listens: the port is free.
)
if (isTaken) {
  console.error(`port ${portText} is taken by another server; give a free port.`)
  process.exit(2)
}

const folder = mkdtempSync(join(tmpdir(), 'kanban-contract-'))
const server = spawn(serverPath, ['--db', join(folder, 'board.db'), '--port', portText], {
  stdio: ['ignore', 'ignore', 'inherit'],
})
const exited = new Promise((resolve) => {
  server.once('exit', resolve)
  server.once('error', resolve) // A wrong path: nothing to stop.
})
try {
  await boardReady(server)
  const ticket = await createTicket('Contract check')

  // These texts are cut to each limit: a question of 500, a label of 100, a
  // cost of 200 and an "other" answer of 2,000.
  const atLimits = {
    question: 'q'.repeat(600),
    header: 'Limits',
    multiSelect: false,
    options: [
      { label: 'l'.repeat(150), description: 'c'.repeat(300) },
      { label: 'Short', description: 'Cost: ' + 'k'.repeat(250) },
    ],
  }

  // On a ticket, and on the board for a session with no ticket.
  for (const ticketOrBoard of [ticket, null]) {
    for (const recorded of allRecorded) {
      const answered = answersOf(recorded.result)
      for (const question of recorded.input.questions) {
        await askAndAnswer(ticketOrBoard, question, answered)
      }
    }
    await askAndAnswer(ticketOrBoard, atLimits, { [atLimits.question]: 'o'.repeat(2_500) })
  }

  // The trail the move hook reads, nearest first.
  const middle = await createTicket('Middle', ticket)
  const bottom = await createTicket('Bottom', middle)
  const trail = await trailOf(fetchLikeEngine, boardUrl, {
    id: bottom,
    column: 'in_progress',
    parent: middle,
  })
  check(
    JSON.stringify(trail) === JSON.stringify([middle, ticket]),
    `trail read: ${JSON.stringify(trail)}`,
  )

  // A removed ticket: the ask goes to the board.
  const removed = await createTicket('Removed')
  const removal = await fetch(`${boardUrl}/api/tickets/${encodeURIComponent(removed)}`, {
    method: 'DELETE',
  })
  check(removal.ok, `ticket removed: ${removal.status}`)
  const limitsAsk = toAsk(atLimits, 'claude-contract')
  if (limitsAsk === null) throw new Error('the limits question has options, so it is asked')
  const asked = await askOnBoard(fetchLikeEngine, boardUrl, removed, limitsAsk)
  check(
    asked.kind === 'asked' && asked.ticket === null,
    `ask on a removed ticket goes to the board: ${JSON.stringify(asked)}`,
  )
  if (asked.kind === 'asked') {
    const decision = await decisionKept(asked.decision)
    check(decision.ticketId === null, `kept on the board: ${decision.ticketId}`)
  }
} catch (error) {
  // A throw skips the summary below, so print the failures recorded before it.
  if (failures.length > 0) console.error(`failed before the stop:\n${failures.join('\n')}`)
  throw error
} finally {
  server.kill('SIGTERM')
  await exited
  rmSync(folder, { recursive: true, force: true })
}

if (failures.length > 0) {
  console.error(`contract check failed:\n${failures.join('\n')}`)
  process.exit(1)
}
console.log('contract check passed')
