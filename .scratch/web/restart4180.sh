#!/bin/sh
# Restarts the operator's board on 127.0.0.1:4180 under the shared lock.
#
# The board runs the copies in ~/.local/share/kanban (bin/server and web/),
# never a build in a working tree (see web/README.md). Copy a new binary or
# page there first, then run this script. It takes the lock that every agent
# shares, stops the running server, starts the copy, checks that the page and
# its entry script answer 200, and frees the lock. It frees the lock on a
# failure too, so the next agent is not blocked.
set -eu

home="$HOME/.local/share/kanban"
lock="$home/restart.lock"
port=4180
address="http://127.0.0.1:$port"

if ! mkdir "$lock" 2>/dev/null; then
	echo "restart4180: $lock exists: another agent is restarting the board" >&2
	exit 1
fi
trap 'rmdir "$lock"' EXIT

running=$(lsof -t -iTCP:"$port" -sTCP:LISTEN || true)
if [ -n "$running" ]; then
	kill $running
	# The server frees the port before it closes the store, which folds the
	# log into the file: wait for the process itself to end, up to 60 s.
	for _ in $(seq 600); do
		kill -0 $running 2>/dev/null || break
		sleep 0.1
	done
	if kill -0 $running 2>/dev/null; then
		echo "restart4180: the old server ($running) has not stopped in 60 s" >&2
		exit 1
	fi
fi
if lsof -t -iTCP:"$port" -sTCP:LISTEN >/dev/null; then
	echo "restart4180: the old server still holds port $port" >&2
	exit 1
fi

# The server starts in its own session (perl's setsid, as macOS has no
# setsid command), with no terminal input, so it outlives the shell and the
# agent session that ran this script.
cd "$home"
nohup perl -MPOSIX=setsid -e 'setsid() or die "setsid: $!"; exec @ARGV or die "exec: $!"' \
	./bin/server --db "$home/board.db" --port "$port" --web "$home/web" \
	</dev/null >>"$home/server.log" 2>&1 &

answer() {
	curl -s -o /dev/null -w '%{http_code}' "$1" || true
}

for _ in $(seq 100); do
	[ "$(answer "$address/")" = 200 ] && break
	sleep 0.1
done
if [ "$(answer "$address/")" != 200 ]; then
	echo "restart4180: $address/ does not answer 200; see $home/server.log" >&2
	exit 1
fi

entry=$(curl -s "$address/" | grep -o '_app/immutable/entry/start\.[^"]*\.js' | head -n 1)
if [ -z "$entry" ] || [ "$(answer "$address/$entry")" != 200 ]; then
	echo "restart4180: the entry script '$entry' does not answer 200" >&2
	exit 1
fi
echo "restart4180: $address/ and $entry answer 200"
