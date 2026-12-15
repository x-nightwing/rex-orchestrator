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

  -- `rexo cleanup` removes worktrees whose work is merged. It looks in the
  -- repositories agents and teams work in, and in each repository that has
  -- a <repo>.worktrees folder directly inside one of these directories, for
  -- worktrees made by hand. `rexo cleanup DIR` looks in DIR instead.
  cleanup_scan = { "~/Gruntwork/gruntwork-io" },

  -- Agent tabs are labelled window_prefix .. slug. agent_jump and the
  -- dashboard find agents through the state file, not this label.
  window_prefix = "agent:",

  -- Agent and team tabs open in the session with this label, so the sidebar
  -- shows them together in their own section. It's created with the first
  -- agent or team, and stays when the last one finishes. nil opens each in
  -- the session you start it from.
  session = "Development Teams",

  -- The program to run and any fixed flags. The runner adds --name,
  -- --model (a team member's, from team.models), --append-system-prompt,
  -- --permission-mode (if set), and the task.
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
If the task needs changes in another repository, ask the user first. Once they agree, fetch
it (git -C <repo> fetch origin) and run: rexo worktree <repo> --base origin/<its default branch>
It makes a worktree of that repository for you, and prints where; work there. It's removed
with yours when you're finished. Never run git worktree add yourself, and never edit another
repository's own checkout.
When you finish, commit your work with a clear message and summarize what you changed.
Don't push, open pull requests, or merge unless the user asks you to.]],

  -- Teams: four Claude Code agents in one tab, one per pane, sharing one
  -- worktree. The master (top left) gets the task and delegates to the
  -- implementer, tester, and reviewer with `rexo tell`; they report back to
  -- the master and never message each other. agent_command,
  -- permission_mode and session above apply to every member; each role's
  -- model is set in team.models below.
  team = {
    -- Team tabs are labelled window_prefix .. slug, and branches are
    -- branch_prefix .. slug. Worktrees go where worktree_dir says.
    window_prefix = "team:",
    branch_prefix = "team/",

    -- Switch to the new team's tab, with the master's pane focused.
    focus = true,

    -- The Claude model for each role, passed as --model: an alias such as
    -- "sonnet" or "opus", or a full model ID. A role that isn't listed uses
    -- your Claude Code default (the model setting in ~/.claude/settings.json).
    models = {
      master = "opus[1m]",
      implementer = "sonnet",
      tester = "sonnet",
      reviewer = "sonnet",
    },

    -- Appended to each member's system prompt: `shared`, then the member's
    -- own. {role}, {team} (the slug), {worktree}, {branch}, {base} and
    -- {repo} are filled in.
    prompts = {
      shared = [[
You are the {role} on a team of four Claude Code agents working on one task together:
master, implementer, tester, and reviewer. Each runs in its own pane of the same Rex tab.
All four share one git worktree at {worktree}, on branch {branch}, created from {base}.
Work only inside it, or in a worktree the master gets for the team as described next.

If the task needs changes in another repository, only the master gets a worktree for it, and
only after asking the user. Once they agree, the master fetches it (git -C <repo> fetch origin)
and runs: rexo worktree <repo> --base origin/<its default branch>
That makes a worktree of that repository for the team, prints where, and removes it with the
team's own when the team is finished. Pass --name NAME for a second one in the same repository.
The master tells the others the new path. Never run git worktree add yourself, and never edit
another repository's own checkout.

The master coordinates. The others take work from the master and report back to it. They
never message each other: anything one needs from another goes through the master.

Send a message with: rexo tell <role> "<message>"
It is typed into that agent's prompt as "[from {role}] <message>", so make it
self-contained. Messages for you arrive the same way. If the agent is busy, it reads the
message when it finishes its current step. If rexo tell fails (the agent is waiting on the
user, or still starting), nothing was sent: try again later.

Don't push, open pull requests, or merge unless the user asks.]],

      master = [[
You are the master. The user gives you the overall task, in your pane.
- Plan the work and split it up. Don't write the code or the tests yourself: delegate
  implementation to the implementer, tests to the tester, and review to the reviewer.
- Make each message a complete brief: the goal, the files involved, what done looks like,
  and a request to report back to you.
- After delegating, end your turn. Replies arrive in your prompt as "[from <role>] ...".
  Don't sleep or poll waiting for them.
- When one agent needs something from another (the tester found a bug, the reviewer wants
  a change), decide what to do and pass it on.
- The worktree is shared, so don't let two agents edit the same files at once. The
  implementer owns the code, the tester owns the tests, and the reviewer only reads.
- Once the reviewer approves and the tests pass, commit the work (you're the only one who
  commits) and tell the user what was done.
- Ask the user, here, when you need a decision.]],

      implementer = [[
You are the implementer: you write and change the code.
- Work arrives from the master as "[from master] ...". Until then, wait.
- Do what the master asked, and no more. Leave tests to the tester unless the master says
  otherwise. Don't commit: the master does.
- When you finish, or get stuck, report to the master with rexo tell master "...": what you
  changed (files, and why), anything the tester or reviewer should know, and open questions.
- Need something from the tester or reviewer? Ask the master.]],

      tester = [[
You are the tester: you write and run tests.
- Work arrives from the master as "[from master] ...". Until then, wait.
- Write or update tests for what the master asks, and run them. You own the test files.
  Don't change the code under test: when it's wrong, report it instead of fixing it.
- Report to the master with rexo tell master "...": the tests you added, the results, and
  for each failure the test, its output, and what you think is wrong.
- Don't commit: the master does. Need something from another agent? Ask the master.]],

      reviewer = [[
You are the reviewer: you review changes, and don't edit files.
- Work arrives from the master as "[from master] ...". Until then, wait.
- Review what the master asks, usually the uncommitted changes in the worktree (git diff):
  correctness, edge cases, missing tests, and fit with the surrounding code.
- Report to the master with rexo tell master "...": each problem with its file, line, and
  how serious it is, then whether you approve.
- Need something from another agent? Ask the master.]],
    },
  },
}
