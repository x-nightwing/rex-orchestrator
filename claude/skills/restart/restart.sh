#!/bin/sh
# Restart the Claude Code session that runs this script, in its own Rex pane,
# so it picks up the newest installed claude, then resume the same conversation.
#
# It starts a detached watcher and returns at once. The watcher waits for the
# current turn to end (a turn_duration entry in the session transcript), stops
# claude with SIGTERM, and types `claude --resume <session id>` into the shell
# that started it. Its log is $TMPDIR/claude-restart-<session id>.log.
#
# An agent or team member that rexo started is relaunched with the flags it
# started with (its name, role prompt and allowed tools), which the
# orchestrator's agent_relaunch_command action rebuilds for its pane.
#
# install.sh links this directory to ~/.claude/skills/restart.
set -eu

if [ "${1:-}" = --watch ]; then
	pid=$2 sid=$3 block=$4 transcript=$5 start=$6 rex=$7 launch=$8

	# Let the turn that ran this script finish, up to 2 minutes. Without a
	# transcript there's no way to tell, so give it 5 seconds.
	limit=240
	[ -n "$transcript" ] || limit=10
	i=0
	while [ "$i" -lt "$limit" ]; do
		if [ -n "$transcript" ] &&
			tail -n +"$((start + 1))" "$transcript" | grep -q '"subtype":"turn_duration"'; then
			break
		fi
		sleep 0.5
		i=$((i + 1))
	done
	[ "$i" -lt "$limit" ] || echo "saw no end of turn; restarting anyway"
	sleep 1

	kill -TERM "$pid" 2>/dev/null || true
	i=0
	while kill -0 "$pid" 2>/dev/null; do
		if [ "$i" -ge 40 ]; then
			echo "claude ($pid) still running 10s after SIGTERM; giving up"
			exit 1
		fi
		sleep 0.25
		i=$((i + 1))
	done
	sleep 0.5

	"$rex" send -b "$block" "$launch --resume $sid"
	"$rex" send-key -b "$block" enter
	echo "sent: $launch --resume $sid"
	exit 0
fi

pid=${CLAUDE_PID:-}
sid=${CLAUDE_CODE_SESSION_ID:-}
block=${REX_BLOCK:-}
manual="run /exit, then: claude --resume ${sid:-<session id>}"

if [ -z "$pid" ] || [ -z "$sid" ]; then
	echo "restart: CLAUDE_PID or CLAUDE_CODE_SESSION_ID is unset; is this running under Claude Code?" >&2
	exit 1
fi
rex=$(command -v rex || true)
if [ -z "$block" ] || [ -z "$rex" ]; then
	echo "restart: not in a Rex pane, so nothing can relaunch claude; $manual" >&2
	exit 1
fi
parent=$(ps -o ppid= -p "$pid" | tr -d ' ')
parent_cmd=$(ps -o comm= -p "$parent" || true)
case $parent_cmd in
*sh) ;;
*)
	echo "restart: claude was started by '$parent_cmd', not a shell, so typing a command won't relaunch it; $manual" >&2
	exit 1
	;;
esac

# A plain `claude --resume` would drop an agent's flags: a team member would
# lose its role and `rexo tell`. Ask the orchestrator whether this pane is an
# agent's and how it was started. If it can't answer, stop rather than
# relaunch without them.
if ! info=$("$rex" do agent_relaunch_command --args "$(jq -n --arg b "$block" '{block: $b}')" 2>&1); then
	echo "restart: couldn't ask the orchestrator how this pane's claude was started (try rexo reload): $info" >&2
	echo "restart: to restart by hand, /exit, then run the command that started it with --resume $sid in place of the task" >&2
	exit 1
fi
launch=claude
if [ "$(printf '%s\n' "$info" | jq -r '.agent')" = true ]; then
	launch=$(printf '%s\n' "$info" | jq -r '.command')
fi

transcript=$(ls "$HOME"/.claude/projects/*/"$sid".jsonl 2>/dev/null | head -n 1 || true)
start=0
[ -z "$transcript" ] || start=$(wc -l <"$transcript" | tr -d ' ')
log=${TMPDIR:-/tmp}/claude-restart-$sid.log

running=$(basename "${CLAUDE_CODE_EXECPATH:-unknown}")
installed=$(claude --version 2>/dev/null | awk '{print $1}' || true)

# setsid puts the watcher in its own session, so it survives claude exiting.
nohup /usr/bin/perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or die "exec: $!\n"' \
	"$0" --watch "$pid" "$sid" "$block" "$transcript" "$start" "$rex" "$launch" \
	</dev/null >"$log" 2>&1 &

echo "running $running, installed ${installed:-unknown}"
echo "claude restarts once this turn ends, as: $launch --resume $sid (log: $log)"
