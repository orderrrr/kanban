# Board snapshot

`board.db` is a copy of the live board, taken on 02/12/2026 so the work can move to another machine. It holds only the kanban project's tickets (TL-2 and everything below it) and the Inbox (TL-295). Tickets for other work were removed from the copy through the server's own remove, so every count stays right.

To use it on another machine, build the server (see `server/BRIEF.md`), copy the file to where the server keeps its board, and start the server on it:

```
cp board/board.db ~/.local/share/kanban/board.db
server --db ~/.local/share/kanban/board.db --port 4180 --web web/build
```

Run `server --db <file> --check` first to see its schema version. The copy is not kept in step with the live board: take a new copy the same way before each move.
