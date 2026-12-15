---
name: restart
description: Restart this Claude Code session in place, in the same Rex pane, so it runs the newest installed claude version, and resume the same conversation. Use when the user asks to restart or relaunch Claude, or to pick up a Claude Code update.
allowed-tools: Bash(~/.claude/skills/restart/restart.sh), Bash(~/.claude/skills/restart/restart.sh --force)
---

# Restart Claude Code

1. Run `~/.claude/skills/restart/restart.sh`, written exactly like that. It returns at
   once and prints the running and installed versions. Make it the last tool call of the
   turn.
   - If the user wants the update and both versions are the same, run `claude update`
     first, then the script.
   - If it exits with status 3, it didn't restart: shells you started in the background
     (Bash commands run in the background, Monitor tasks) are still running, and restarting
     would stop them for good. Tell the user which ones, in their terms (what each is
     watching or running, not just its pid), and ask whether to restart anyway. End the
     turn there. If they say yes, run `~/.claude/skills/restart/restart.sh --force` as the
     last tool call, and go on with step 2.
2. End the turn with one short line, such as "Restarting into <installed version>, back
   in a moment." Don't call any more tools: the script waits for this turn to end, then
   stops this process and types `claude --resume <session id>` into the pane's shell. An
   orchestrator agent or team member is relaunched with its original flags (name, role prompt,
   allowed tools) as well.

After a restart with `--force`, the script's output in this conversation lists the
background shells it stopped. Once you're back, offer to start again any that are still
needed.

If the script exits with any other error, show the user its message. It ends with the
manual way: `/exit`, then `claude --resume <session id>`.
