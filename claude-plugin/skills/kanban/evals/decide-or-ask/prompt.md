---
tags: [skill-creator]
max_turns: 30
timeout_seconds: 600
allowed_tools: [mcp__kanban__get_level, mcp__kanban__list_column, mcp__kanban__get_ticket, mcp__kanban__search_tickets, mcp__kanban__create_ticket, mcp__kanban__rename_ticket, mcp__kanban__set_description, mcp__kanban__move_ticket, mcp__kanban__add_comment, mcp__kanban__list_comments, mcp__kanban__ask_decision, mcp__kanban__record_decision, mcp__kanban__list_decisions, mcp__kanban__get_decision, Skill]
---

You are working on TL-2. Two choices came up. First, the CSV delimiter: every spreadsheet tool the team uses reads comma; semicolon suits one locale, which no user of the board has. Second, whether the export should include archived reports: including them makes the files about twice as big, and finance asked for old reports once, last year. The operator is away from the terminal until tomorrow. Handle both on the board, then stop.
