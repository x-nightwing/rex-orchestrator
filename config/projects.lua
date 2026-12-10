-- Project workspaces, opened with "Open Project Workspace…" (alt+cmd+o) or
-- `rexo ws NAME`. Each project becomes its own Rex session, labelled with its
-- name. Opening it again switches to that session instead of making another.
--
-- A tab is one pane or several:
--   { label = "shell" }                              a shell in the project dir
--   { label = "dev", run = "npm run dev" }           a shell that runs a command
--   { label = "work", split = "right", ratio = 0.6,  panes side by side
--     panes = { { run = "nvim" }, { run = "npm test -- --watch" } } }
--   split = "below" stacks panes instead. ratio is the first pane's share
--   (default: equal shares).
--   A pane may set its own cwd (relative to the project dir) and label.
--
-- `run` is typed into an interactive shell, so when the command stops
-- (Ctrl+C, a crash, /exit) you land back at a prompt and can start it again.
--
-- These directories also appear in the repo picker of "Agent: Start on a
-- Task…" when the focused pane isn't inside a git repository.

return {
  {
    name = "rex-orchestrator",
    dir = "~/x-nightwing/rex-orchestrator",
    -- Agent and team tabs open in their own session, "Development Teams"
    -- (session in orchestrator/settings.lua).
    tabs = {
      { label = "Orchestrator", run = "claude --name Orchestrator" },
      { label = "zsh" },
      { label = "agents", run = "rexo dash" },
    },
  },

  -- {
  --   name = "my-app",
  --   dir = "~/code/my-app",
  --   tabs = {
  --     { label = "claude", run = "claude" },
  --     { label = "dev", split = "right",
  --       panes = { { label = "server", run = "npm run dev" }, { label = "tests", run = "npm test -- --watch" } } },
  --     { label = "shell" },
  --   },
  -- },
}
