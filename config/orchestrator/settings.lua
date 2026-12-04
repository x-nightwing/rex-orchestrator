-- Settings for the agent runner. Edit freely, then `rexo reload`.

return {
  -- Where each agent's git worktree goes, given the repo root and the task's
  -- slug. The default puts them beside the repo:
  --   ~/code/app  ->  ~/code/app.worktrees/fix-login-redirect
  worktree_dir = function(repo, slug)
    return repo .. ".worktrees/" .. slug
  end,

  -- Each agent gets its own branch: branch_prefix .. slug.
  branch_prefix = "agent/",

  -- Agent tabs are labelled window_prefix .. slug. agent_jump and the
  -- dashboard find agents through the state file, not this label.
  window_prefix = "agent:",

  -- The program to run and any fixed flags. The runner adds --name,
  -- --append-system-prompt, --permission-mode (if set), and the task.
  agent_command = { "claude" },

  -- Claude Code permission mode for agents, e.g. "acceptEdits".
  -- nil uses whatever your Claude Code settings say.
  permission_mode = nil,

  -- Switch to the new agent's tab when it starts. false keeps you where you
  -- are so you can start several in a row; the tab spinner shows progress.
  focus_new_agent = false,

  -- A shell beside the agent, in the same worktree. ratio is the agent's
  -- share of the tab. Set to false for an agent-only tab.
  shell_pane = { ratio = 0.68 },

  -- Appended to the agent's system prompt. {worktree}, {branch}, {base} and
  -- {repo} are filled in. Set to nil to send nothing extra.
  preamble = [[
You are one of several coding agents working in parallel on the same repository.
You have your own git worktree at {worktree}, on branch {branch}, created from {base}.
Other agents work in other worktrees, so stay inside yours and keep your changes on {branch}.
When you finish, commit your work with a clear message and summarize what you changed.
Don't push, open pull requests, or merge unless the user asks you to.]],
}
