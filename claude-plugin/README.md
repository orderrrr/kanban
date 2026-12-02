# kanban: decisions on the board

A Claude Code plugin for the kanban board. It has two parts:

- **A mod (hooks).** Each question an agent asks the operator with the
  AskUserQuestion tool also becomes an open decision on the board, on the
  ticket the session works on, or on the board itself when there is none.
  When the operator answers in the terminal, the answer is recorded on
  that decision. The board keeps every decision.
- **A skill, `kanban`.** It teaches an agent how to use the board: find or
  create its ticket, move it through the columns, comment with commits and
  reviews, decide or ask, search, and the board's limits.

## What the mod does

1. The session's ticket is the last ticket the main thread moved to In
   progress with the kanban MCP tool `move_ticket`. The board's MCP server
   must be connected under the name `kanban` (tools `mcp__kanban__*`), or
   the mod never sees the moves. A move of a ticket in its trail (its
   parent, the parent's parent, and so on) does not replace it, in any
   order of moves: the mod reads the trail from the board when the ticket
   moves to In progress (when the board does not give it, for example no
   answer in 2 seconds, it knows only the parent). When the ticket leaves
   In progress, the ticket above it takes over (a top-level ticket clears
   it).
2. When the model calls AskUserQuestion, the mod starts one ask for each
   question with options, on the session's ticket. When the session has
   no ticket, the decision goes on the board itself, with no ticket: it
   shows in the top-level Decisions panel, marked "on the board". It does
   not wait: the dialog opens at once. If the ticket is gone, the ask goes
   to the board.
3. After the operator answers, the mod records each answer: a label is that
   option, any other text is an "Other" answer. The result waits for the
   board at most 2 seconds; an ask that lands later sends no answer.
4. The model's result ends with one line, such as
   `Board: D-41 on TL-12 answered.` or
   `Board: D-42 on the board answered.` The skill tells the agent not to
   record that decision again. A rejected dialog, or one that closed itself,
   leaves its decisions open.
5. When the board is down or slow, the dialog and the operator's answers do
   not change; the result gains one line. The line says what is not on the
   board and, when the operator answered, asks the agent to record those
   answers with `record_decision`. An answer sent but not confirmed in time
   is named "answered but not confirmed", and the agent checks it with
   `get_decision`. The debug log (`claude --debug`) says why.

A call refused before the dialog opens (a deny rule, a hook) still leaves
its decisions open on the board, because the mod asks before the
permission check. Use a scratch `boardUrl`, or do not load the plugin, for
runs that must not write to the live board.

Questions and texts are fitted to the board's limits: a question of 500
characters, a label of 100, a cost of 200 (the text after "Cost:" in the
option's description, when it has one) and an "Other" answer of 2,000. A
longer text is cut and ends in "…".

Answering from the board while the dialog is open is not part of this
plugin yet (TL-243).

## Options

| Option | Default | What it is |
|---|---|---|
| `boardUrl` | `http://127.0.0.1:4180` | Where the board's HTTP API answers. |

Set it in the `/config` menu, or in `~/.claude/settings.json` under
`pluginConfigs.kanban.options`. Put the value under `options`. The
plugin does not read a value placed directly under `pluginConfigs.kanban`,
and the option keeps its default:

```json
"pluginConfigs": {
  "kanban": { "options": { "boardUrl": "http://127.0.0.1:4211" } }
}
```

## Install

The operator installs it once, for every session:

1. Connect the board's MCP server under the name `kanban`, if it is not
   connected already.
2. Name the folder, as an absolute path, in `CLAUDE_CODE_PLUGIN_DIRS` in
   the `env` of `~/.claude/settings.json`, for example
   `"CLAUDE_CODE_PLUGIN_DIRS": "/abs/path/to/kanban/claude-plugin"`. To try
   it in one session first, start `claude --plugin-dir <that path>`.
3. In a session, move a ticket to In progress, ask one question, and
   answer it. Check that the decision shows as answered on that ticket,
   and that the session shows a `Board: … answered.` line.
4. In a new session, before it moves any ticket, ask one question and
   answer it. Check that it shows in the top-level Decisions panel, marked
   "on the board".

The skill loads as `kanban:kanban`.

## Develop

From this folder:

- Types: the engine lays them in `.claude-plugin/types/` when it hot-reloads
  the plugin from a folder. Otherwise copy the plugin-authoring skill's
  `types/claude-code.d.ts` to `.claude-plugin/types/claude-code/index.d.ts`.
  The folder is git-ignored.
- `../web/node_modules/.bin/tsc -p .`, `claude plugin validate .` and
  `claude plugin test .`. The tests feed recorded AskUserQuestion calls
  (`hooks/fixtures.ts`) and fake the board. Validate warns (TS5097) about
  the `.ts` endings of local imports: they stay, as Node needs them for the
  contract check.
- Prettier with `.prettierrc`.
- The contract check sends every ask and answer the fixtures give to a real
  server on a scratch port and file, never the live board, once on a
  ticket and once on the board, asks once on a removed ticket, and reads
  a ticket's trail as the move hook does:
  `node checks/contract.mjs <server binary> 4211`.
- The skill's eval cases are in `skills/kanban/evals/`. Each has the board
  it starts from in `files/board.json`: a runner (not in this repo) creates
  those tickets in
  order on a fresh scratch server (so the first is TL-1), points the kanban
  MCP at it (`claude -p --strict-mcp-config --mcp-config …`), and copies the
  skill alone into the run's folder, without the plugin's hooks. Never run
  them against the live board.
