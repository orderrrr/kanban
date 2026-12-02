---
name: kanban
description: How to work with the kanban board through its MCP tools (get_level, create_ticket, move_ticket, add_comment, ask_decision, record_decision, search_tickets and the rest). Use this skill whenever a task involves the board: starting, pausing or finishing work that has a ticket, making a ticket or sub-ticket, moving a ticket between Backlog, To do, In progress and Done, writing a comment with a commit and its reviews, asking the operator a question or recording a choice you made, or finding a ticket. Use it also when a prompt names a ticket ID such as TL-12, even if it does not say "board".
---

# Working on the kanban board

The board is the operator's record of all work. The operator reads it to
see what is happening, what is waiting and what they must decide. So it
must show the truth at every moment. These rules keep it that way. Use the
board's MCP tools (named `kanban`). Never edit the board's file or call its
HTTP API directly: the MCP tools check the limits and keep the record
whole.

## 1. Every piece of work is a ticket

This includes fixes and side tasks. Before work starts:

1. Search for the ticket first: `search_tickets` (3 to 100 characters), or
   `get_level` on the parent you expect it under. Do not make a second
   ticket for work that has one.
2. If there is none, `create_ticket` under the parent the work belongs to
   (a milestone, a feature). A new ticket goes to the bottom of Backlog.
3. Give it a name of 32 characters or fewer, in plain words: `CSV export
   button`, not `Implement the CSV export button for the reports page`.
   Put the detail in the description (`set_description`, 4,000
   characters).

## 2. The columns mean something

| Column | What it holds |
|---|---|
| Backlog | Ideas not yet approved, or deferred. |
| To do | Approved work waiting its turn, and paused work. |
| In progress | Only what someone works on right now. |
| Done | Committed work, or finished work with nothing to commit. |

- **Move your ticket to In progress when you start it.** Reading, planning,
  preparing the repo and preparing the board for the work you do next all
  count as starting, not only the first edit. Work on one ticket at a
  time. With the kanban plugin, this move also tells
  the plugin which ticket your questions go on, so move first, then ask.
- A parent (a milestone, a feature) is In progress only while one of its
  sub-tickets is. When you start a sub-ticket, move each ticket in its
  trail (its parent, the parent's parent, and so on) to In progress too,
  if it is not there already.
- When work pauses or waits (on the operator, on another agent, on a
  review), move the ticket back to To do. Add a comment that says why and
  when it starts again. Then check each ticket in its trail, as below.
- When the work is committed, comment (section 3), then move the ticket to
  Done. Then check each ticket in its trail, from the parent up:
  - If none of its sub-tickets is In progress, move it to To do.
  - If all its sub-tickets are Done and the operator has approved it, move
    it to Done.
- Do not leave a ticket In progress when nobody works on it. The operator
  reads an idle In progress ticket as work that is happening.

## 3. Comments say what happened

Use `add_comment` (2,000 characters). At each commit, comment on the
ticket with:

- the commit (short hash and subject);
- the result of each review (pass, or its findings), and what was applied
  or deferred;
- anything deferred, and where it went (a new ticket's ID).

Keep it short and factual. A comment on a sub-ticket also shows on every
ticket above it, so the operator sees it from the parent.

## 4. Plans before big work

- For work the size of a milestone, write a plan on its ticket: the goal,
  when it is done, small items, decided points and real decisions. Get the
  operator's approval before you write code. Approval of one plan does not
  apply to the next.
- For a small ticket, write a short plan in a comment, then do the work.
- Once a plan is approved, work through its items without ending your turn
  between them. Write a one-line progress note after each commit. Stop
  only at the gate (the review at the end of a milestone) or at a real
  decision. An agent that stops leaves its ticket In progress with nobody
  on it.
- If you give a ticket to another agent, check that the agent is busy
  before you leave the ticket In progress.
- Do not move a milestone to Done until the operator approves it. Report
  "gate passed" and wait.

## 5. Decisions: decide, or ask

Sort every open question first.

- **Decide it yourself** when one answer is clearly best for a reason in
  this project: a review finding with a clear fix, a contract detail,
  wording. Then record it with `record_decision`, so the operator sees it
  and can reopen it. Give:
  - the question;
  - 2 to 6 options, each with a one-line cost, exactly one `recommended`;
  - `answer`: an option's index from 0, or `other` text;
  - `note`: why;
  - `agent`: your name (32 characters);
  - `ticket_id`: your ticket. Every piece of work has a ticket (section
    1). Leave `ticket_id` out only for a question that belongs to no
    ticket: the decision then goes on the board itself.
- **Ask the operator** only for real decisions: scope, behaviour the
  operator would notice, a real trade-off, or work beyond the approved
  plan.
  - At the terminal, ask with the AskUserQuestion tool, one question at a
    time. Put the recommended option first, with "(Recommended)" at the
    end of its label. In each option's description, say what it does, then
    "Cost: …" in one line.
  - With the kanban plugin, the question also goes on a ticket as a
    decision: the ticket you moved to In progress (section 2), or a
    ticket above it after yours leaves In progress. When the plugin
    follows no ticket for this session, the question goes on the board
    itself. The operator's answer is recorded there. The tool result then
    ends with a line that names where it went, such as
    `Board: D-41 on TL-12 answered.` or
    `Board: D-42 on the board answered.` Act on it like this:
    - "answered", or "left open" with nothing after it: do not record it.
      The plugin already did.
    - "is not on the board" with no request to record after it: the
      operator gave no answer, so there is nothing to record.
    - "answered but not confirmed": read it with `get_decision` first.
      Record it only if it is still open.
    - "left open, its answer not recorded", a line that asks you to record
      answers, or no line at all: record the operator's answer with
      `record_decision`. If the line also names a decision left open for
      that same question, name it in your note, so the operator can see
      both.
  - When the operator is not at the terminal, or the question can wait,
    use `ask_decision` on your ticket, with `asked_by` set to your name.
    Every piece of work has a ticket (section 1). Leave `ticket_id` out
    only for a question that belongs to no ticket: the decision then goes
    on the board itself.
    Continue with other work, and read the answer later with
    `get_decision` or `list_decisions`.

## 6. Reading the board

- `get_level` (no `parent` for the top): the parent, its trail (the chain
  of parents up to the top), and the first 50 tickets of each column with
  counts.
- `list_column` with the `next` cursor: 100 more tickets.
- `get_ticket`: one ticket and its trail.
- `list_comments`: 50 at a time, newest first, with the sub-tickets'
  comments.
- `list_decisions` (`open` or `decided`, 20 at a time) and `get_decision`.
- `search_tickets`: names, IDs, descriptions and comments; at most 50
  results, best first.

## 7. Limits

| What | Limit |
|---|---|
| Ticket name, agent name | 32 characters |
| Description | 4,000 |
| Comment, "Other" answer, decision note | 2,000 |
| Question | 500 |
| Option label | 100 |
| Option cost | 200, not blank |
| Options | 2 to 6, exactly one recommended, no two labels the same |
| Search | 3 to 100 characters; at most 50 results |

A refused call says why in its text (for example `too_long`,
`bad_options`, `has_sub_tickets`). Fix the input and call again.

## 8. Do no harm to the live board

- Tests, checks and experiments never write to the live board. Start a
  scratch board server on its own port and file. Stop only the process you
  started, by its PID, never by a name pattern: a name pattern can stop
  other agents' servers.
- `remove_ticket` and `remove_comment` cannot be undone. Remove only what
  you made by mistake, never the operator's tickets.
