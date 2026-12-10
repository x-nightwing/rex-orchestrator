---
name: restart
description: Restart this Claude Code session in place, in the same Rex pane, so it runs the newest installed claude version, and resume the same conversation. Use when the user asks to restart or relaunch Claude, or to pick up a Claude Code update.
allowed-tools: Bash(~/.claude/skills/restart/restart.sh)
---

# Restart Claude Code

1. Run `~/.claude/skills/restart/restart.sh`, written exactly like that. It returns at
   once and prints the running and installed versions. Make it the last tool call of the
   turn.
   - If the user wants the update and both versions are the same, run `claude update`
     first, then the script.
2. End the turn with one short line, such as "Restarting into <installed version>, back
   in a moment." Don't call any more tools: the script waits for this turn to end, then
   stops this process and types `claude --resume <session id>` into the pane's shell. An
   orchestrator agent or team member is relaunched with its original flags (name, role prompt,
   allowed tools) as well.

If the script exits with an error, show the user its message. It ends with the
manual way: `/exit`, then `claude --resume <session id>`.
