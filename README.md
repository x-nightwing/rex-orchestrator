# rex-orchestrator

My [Rex](https://www.superlogical.com/rex/docs) setup, in one repo:

- **Rex config.** `config/` *is* `~/.config/rex`: keybindings, custom actions, settings.
- **Parallel agent runner.** Start Claude Code on a task in its own git worktree and tab, see which agents need you, jump to them, clean up after.
- **Agent teams.** A master, implementer, tester, and reviewer in one tab, sharing a worktree. The master delegates; the others report back to it.
- **Project workspaces.** Describe a project's tabs and panes once, open the whole thing with one key.
- **`/restart` for Claude Code.** Tell Claude to restart and it relaunches itself in its pane on the newest version, same conversation.

Everything is Rex Lua plus a little shell. There's no build step.

## Install

```sh
./install.sh
```

This links `config/` → `~/.config/rex`, `bin/rexo` → `~/.local/bin/rexo`, and
`claude/skills/restart` → `~/.claude/skills/restart`, then runs
`rex config check` and `rex config reload`. It never replaces a file it didn't create, and
it's safe to run again.

After editing anything in `config/`, run `rexo reload`. Rex doesn't watch the file.

`rexo --version` prints the git commit of the checkout `rexo` runs from, e.g. `rexo 7a0cbef`,
with `-dirty` added when tracked files have uncommitted changes. The installed `rexo` and the
live config are the same checkout, so this is the version Rex is running (as of the last
`rexo reload`).

> **Where the questions appear.** `alt+cmd+a`, `alt+shift+cmd+a`, `alt+cmd+j`, `alt+cmd+o` and "Agent: Finish…"
> ask in the app's command palette when the app supports prompts (`rex.ui`). The current
> Stable app (1.0.0, build 2275) doesn't: the server answers "unsupported". Settings → Server →
> Server Version lists what the app can't use. In that case the same keys open a small floating
> terminal that asks with a numbered menu or a text prompt (`rexo --hold …`) and closes when
> done. Nothing to configure. A newer app gets the palette automatically.

## Keys

The Mac app already has Cmd shortcuts for the basics: `cmd+d` / `shift+cmd+d` split,
`alt+cmd+arrows` focus, `alt+shift+cmd+arrows` move, `shift+cmd+enter` zoom, `cmd+k`
switch session, `shift+cmd+p` palette. `config/keys.lua` adds:

| Key | Does |
| --- | --- |
| `shift+cmd+[` / `shift+cmd+]` | previous / next tab |
| `ctrl+cmd+arrows` | resize the pane (add `shift` for big steps) |
| `ctrl+cmd+=` | balance splits |
| `ctrl+cmd+r` | resize mode: arrows resize, `=` balances, `esc`/`return` leaves |
| `alt+cmd+a` | **start an agent** on a task, in the focused pane's repo |
| `alt+shift+cmd+a` | **start a team** on a task: master, implementer, tester, reviewer |
| `alt+cmd+j` | **go to an agent** (picker, most urgent first) |
| `alt+shift+cmd+j` | **go to the agent that needs you** (blocked, failed, or done) |
| `alt+cmd+o` | **open a project workspace** |

All of the actions are also in the command palette, under "Agent:", "Team:" and "Open Project Workspace…".

## Agents

```sh
rexo agent "fix the flaky login redirect test"     # in the current repo
rexo agent --repo ~/code/api --base main "add rate limiting to /login"
rexo agent                                         # asks for the task (and the repo, outside one)
rexo agents                                        # state of every agent
rexo jump                                          # menu of agents; go to one
rexo next                                          # show the one that needs you
rexo dash                                          # live board (also a tab in the workspace)
rexo finish fix-the-flaky-login-redirect-test      # close tab, remove worktree, keep branch
rexo finish fix-the-flaky-login-redirect-test --keep-worktree
rexo finish                                        # menu, then asks about the worktree
rexo resume --list                                 # closed agents and teams that can be reopened
rexo resume fix-the-flaky-login-redirect-test      # reopen its tab and resume its conversation
rexo cleanup                                       # merged worktrees and agent branches (a dry run)
rexo cleanup --apply                               # remove them, and delete the merged branches
```

When an agent is in another session, `rexo jump` / `rexo ws` can switch the app to it only
with Remote Control on (Settings → General). Otherwise they say so, and `cmd+k` gets you there.

Starting an agent does this:

1. Creates branch `agent/<slug>` and a worktree at `<repo>.worktrees/<slug>` from the current
   branch (or `--base`). The repo needs at least one commit.
2. Opens a tab `agent:<slug>` in the **Development Teams** session: Claude Code on the left, a
   shell in the same worktree on the right.
3. Types `claude --name <slug> --append-system-prompt … '<task>'` into that shell. Claude
   learns it's one of several agents, that it should stay in its worktree, and that it should
   commit when done and not push.

Agent and team tabs don't open beside the one you started from. They all go in a session of
their own, **Development Teams**, which the sidebar shows as its own section. The first agent or
team creates it, and it stays after the last one finishes. Change the session's name, or set it
to `nil` to open each in the session you start it from, with `session` in
`config/orchestrator/settings.lua`.

Claude Code reports its state to Rex (the [Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status)),
so each agent tab already shows a spinner while it works and an alert when it's waiting on you.
`rexo agents`, the dashboard, and `alt+shift+cmd+j` read the same state:

| State | Meaning |
| --- | --- |
| `blocked` | waiting on you: a permission prompt, a question, folder trust |
| `error` / `done` | finished or failed, and you haven't looked yet |
| `idle` | Claude is waiting for your next message |
| `working` | busy |
| `starting` / `exited` | Claude hasn't started yet / has quit (the shell is still there) |
| `closed` | the tab is gone, but the worktree still exists. `rexo finish` cleans it up |

The first agent in a new repo stops at Claude's "trust this folder?" prompt. Answering yes
trusts the whole repository, so later worktrees of that repo don't ask again.

`finish` refuses to remove a worktree that has uncommitted changes, and it never deletes the
branch. Merge or delete branches yourself, or let [`rexo cleanup`](#clean-up-merged-worktrees)
delete the merged ones.

### Resume a closed agent or team

Closing an agent's or team's tab doesn't finish it: its worktree and record stay, and its state
is `closed`. Reopen it with `rexo resume`:

```sh
rexo resume --list                                 # what can be reopened, newest first
rexo resume add-rate-limiting-to-login             # reopen it
rexo resume                                        # menu
rexo resume --dry-run add-rate-limiting-to-login   # which conversation each member would resume
```

It opens the tab again in Development Teams, with the same panes, and starts each member's
Claude the way `/restart` does (its role prompt, model and allowed tools) with `--resume`.
Each member resumes the newest conversation saved under its name (`<role>@<slug>`, or the
slug for a solo agent) in the worktree, skipping any that hold only commands such as `/clear`
or `/restart`. A member with no saved conversation, say a tester that never got any work,
starts fresh, and `rexo resume` says so. Agents and teams whose worktree is gone can't be
resumed; `rexo finish` forgets them. It's also in the palette as "Agent: Resume…".

### Work in another repository

An agent or team whose task spills into another repository gets a worktree there with
`rexo worktree`, run from its own pane:

```sh
git -C ~/code/web fetch origin
rexo worktree --base origin/main ~/code/web              # ~/code/web.worktrees/<slug>, branch agent/<slug> or team/<slug>
rexo worktree --base origin/main --name deps ~/code/web  # a second one in the same repo
rexo worktree --agent add-rate-limiting ~/code/web       # from your own terminal, naming the agent or team
rexo worktree --agent add-rate-limiting ~/code/web.worktrees/old-work   # track a worktree that already exists
```

The new worktree is added to the agent's record, so `rexo finish` removes it along with the
agent's own: it checks all of them for uncommitted changes first, and keeps every branch. Without
`--base` it starts from the repo's checked-out branch, which may be behind `origin`.

The prompts tell a solo agent, and a team's master, to ask you before working in another
repository, and then to use `rexo worktree` rather than `git worktree add` or the repo's own
checkout. Both may run `rexo worktree` without a permission prompt; the other team members
can't.

Prompts alone don't hold, though: a resumed agent with a long history of `git worktree add` went
on using it. So every agent and team member also starts with a Claude Code hook, passed with
`--settings` so your own sessions don't get it, that runs `rexo guard` before each Bash command.
It refuses `git worktree add`, after `cd … &&`, with `-C DIR`, inside a function or a
subshell, and tells the agent to use `rexo worktree` instead. Everything else, `git worktree
list` and `remove` included, goes through. It's a guardrail rather than a sandbox: `sh -c
'…'` gets past it. A team that was started before the hook existed picks it up the next time
it's resumed or restarted (`/restart`), since both rebuild the launch line.

Agents and teams are tracked in `~/.local/state/rex-orchestrator/agents.json`.

Tune the runner in `config/orchestrator/settings.lua`: worktree location, branch prefix,
the session agents open in, permission mode (e.g. `acceptEdits`), whether new agents take
focus, the shell pane, the preamble text, and the directories `rexo cleanup` looks in.

### Clean up merged worktrees

```sh
rexo cleanup                            # dry run: what would go, and why the rest stays
rexo cleanup --apply                    # remove them, and delete the merged local branches
rexo cleanup --apply --keep-branches    # remove the worktrees, keep every branch
rexo cleanup ~/code/api                 # only this repo (or each repo in DIR)
rexo cleanup --no-fetch                 # don't fetch first: quicker, offline
```

`rexo cleanup` finds worktrees whose work is merged into origin's default branch. It looks at:

- every agent's and team's worktrees, its own and any it got with `rexo worktree`
- worktrees made by hand with `git worktree add` under `<repo>.worktrees/`, in the repos agents
  and teams use, and in each repo with a `<repo>.worktrees` folder directly inside a directory
  listed in `cleanup_scan` in `config/orchestrator/settings.lua` (`~/Gruntwork/gruntwork-io`)

It also finds agent and team branches (`agent/...`, `team/...`, the prefixes in `settings.lua`)
that no worktree has any more, such as the ones `rexo finish` and `git worktree remove` leave
behind. It looks for those in the same repos, and in every repo directly inside a `cleanup_scan`
directory, `.worktrees` folder or not. It deletes them by the same rules as a worktree, below,
except that a branch has nothing uncommitted to check. It leaves any other branch alone, and
never touches one a worktree has checked out, or one an agent or team still has.

Given directories, it looks only in those. It never touches a repo's own checkout, or a worktree
outside `<repo>.worktrees/` that no agent or team has.

Without `--apply` it's a dry run: it lists what it would remove and why it keeps each of the
others. The only thing it changes is your copy of origin's branches, which it fetches.

A worktree's or branch's work counts as merged when either:

- origin is on GitHub, and `gh` finds a pull request from its branch (or the branch it tracks)
  merged into the default branch, whose head is the worktree's commit or comes after it. That's
  how a squash merge shows up. Its commits never land in the default branch, so
  `git branch --merged` misses it.
- the default branch on origin already contains the worktree's commit. A branch with no commits
  of its own passes this too.

It keeps, and says why:

- an agent or team whose tab is open, or that has any worktree that doesn't qualify. All of an
  agent's or team's worktrees go together, or none do.
- a worktree with uncommitted changes or untracked files. Ignored files (`.terraform/`, build
  output) don't count, but the dry run lists them, since they go with the worktree.
- a worktree or branch with commits that aren't merged, such as ones made after its pull request
  merged
- a worktree an open Rex pane is in, or a locked one
- anything it can't check: no origin, a failed fetch, `gh` not logged in. Not being able to
  tell counts as not merged.

`--apply` checks each one again just before removing it, in case you reopened an agent, committed,
or opened a pane there in the meantime. An agent or team is finished as `rexo finish` would,
so it's forgotten and can't be resumed. A worktree made by hand goes with `git worktree remove`,
which also refuses one that isn't clean. Then it deletes each local branch it found merged, with
`git branch -D`, because git doesn't count a squash-merged branch as merged. It skips one that
has moved since the check, and the default branch. It deletes the agent and team branches no
worktree has the same way, after checking each again. `--keep-branches` keeps them all, and
doesn't look for leftover branches. It never pushes or deletes a branch on origin.

It runs in your terminal rather than in the Rex server, because it needs `gh` and your git
credentials. The server tells it about agents, teams and panes (`agent_cleanup_info`), and
finishes the agents and teams (`agent_finish`).

## Teams

```sh
rexo team "add rate limiting to /login"            # in the current repo
rexo team --repo ~/code/api --base main "add rate limiting to /login"
rexo finish add-rate-limiting-to-login             # close the tab, remove the worktree, keep the branch
```

A team is four Claude Code agents in one tab, one per pane, all working in one git worktree
(`<repo>.worktrees/<slug>`, branch `team/<slug>`):

```
master      | implementer
------------+------------
tester      | reviewer
```

The tab opens in the Development Teams session, like an agent's. When the team starts, the app
switches to it (from the CLI, only with Remote Control on, as for `rexo jump`).

Each one's Claude session is named `<role>@<slug>`, which Claude shows on its prompt box and in the
terminal title, so you can tell the panes apart. The master gets the task as its first message,
and you talk to it in its pane. It plans and delegates: code to the implementer, tests to the
tester, review to the reviewer. The others wait for work, do it, and report back. When the
reviewer approves and the tests pass, the master commits. Nobody else commits, and nobody pushes.

Agents message each other with `rexo tell ROLE MESSAGE` (or the message on stdin). It types
`[from <sender>] <message>` into the other agent's prompt. If that agent is busy, Claude queues
the message and reads it when it finishes its current step. The rules are kept by `rexo tell`
itself, not just the prompts:

- The implementer, tester, and reviewer can message only the master. Anything they need from
  each other goes through it.
- It refuses, and sends nothing, when the other agent is waiting on you (a permission prompt,
  folder trust), is still starting, or has exited. Typing there would answer the prompt or run
  the text as a shell command. The error tells the sender why, so it can try again or tell you.
- It works only from a team agent's pane; it knows who's sending from the pane it runs in.

Each member is allowed `Bash(rexo tell *)` without asking, and the master `Bash(rexo worktree *)`
as well (see [Work in another repository](#work-in-another-repository)). Everything else follows
your Claude Code permissions, as for any agent.

Each role can run its own model. `team.models` in `config/orchestrator/settings.lua` passes
`--model` per role. By default the master runs Opus with the 1M context window (`opus[1m]`),
and the implementer, tester and reviewer run Sonnet. A role left out of `team.models` runs
your Claude Code default model.

Team members show up in `rexo agents`, `rexo jump`, the dashboard, and `alt+shift+cmd+j` as
`<slug>/<role>`. A finished implementer, tester, or reviewer doesn't count as needing you,
because it has reported to the master; a blocked one does. `rexo finish` closes the whole team.

The roles' instructions are in `config/orchestrator/settings.lua` under `team.prompts`. Edit
them to change how the team works, then `rexo reload`.

A few things to know:

- In a repo Claude doesn't trust yet, all four panes stop at "trust this folder?". Answer each.
- A message pasted into a pane joins anything you've half-typed at that agent's prompt.

## Workspaces

Projects live in `config/projects.lua`:

```lua
{
  name = "my-app",
  dir = "~/code/my-app",
  tabs = {
    { label = "claude", run = "claude" },
    { label = "dev", split = "right",
      panes = { { label = "server", run = "npm run dev" }, { label = "tests", run = "npm test -- --watch" } } },
    { label = "shell" },
  },
}
```

`alt+cmd+o` (or `rexo ws my-app`) opens the project as its own session, named after it, and
starts on the first tab. If that session is already open, it switches to it. Commands are typed
into a shell rather than run directly, so when a server stops you're back at a prompt and can
start it again. To give a project its own key:

```lua
rex.bind("alt+cmd+1", "workspace_open", { name = "my-app" })
```

## Restarting Claude

Claude Code installs updates in the background, but a running session keeps the old version
until it's restarted. Say "restart" (or `/restart`) to any Claude running in a Rex pane, agents
included. It runs `claude/skills/restart/restart.sh`, which starts a detached watcher and
returns. Once that turn ends, the watcher stops Claude and types `claude --resume <session id>`
into the pane's shell, so you're back in the same conversation on the newest version.

- It needs `claude` to have been started from a shell in a Rex pane. Elsewhere it says so and
  tells you to `/exit` and `claude --resume <id>` by hand.
- An agent or team member comes back with the flags it started with: its name, its role prompt
  (or the agent preamble), and, for a team member, permission to run `rexo tell` and its model.
  The script gets them from the `agent_relaunch_command` action, which rebuilds the launch line
  for its pane without the task. The role prompt is the one written when the agent started, so
  editing `team.prompts` doesn't change a running team. The model, `permission_mode` and
  `agent_command` are read from the settings at restart, so changes to them do take effect. If
  the action can't be reached (say, before `rexo reload`), the script stops instead of
  relaunching without them.
- Any other Claude comes back as plain `claude --resume`: flags from its original launch aren't
  carried over.
- Restarting stops the shells Claude has running in the background (a Bash command run in the
  background, a Monitor task, such as a watch on a pull request), and nothing starts them
  again. So when there are any, the script doesn't restart: it lists them and exits with
  status 3, and Claude tells you what they are and asks. Say yes and it runs the script with
  `--force`, which restarts anyway. Once it's back, the conversation shows what was stopped,
  and Claude offers to start again any that are still needed.
- The watcher logs to `$TMPDIR/claude-restart-<session id>.log`.

## Layout

```
config/                     linked to ~/.config/rex
  init.lua                  entry point
  keys.lua                  keybindings and the resize mode
  projects.lua              your workspaces
  orchestrator/
    settings.lua            agent runner settings
    agents.lua              agent_new, agent_status, agent_jump, agent_next, agent_finish,
                            agent_worktree, agent_resume, agent_resumable,
                            agent_relaunch_command, agent_cleanup_info
    teams.lua               team_new, team_tell
    workspaces.lua          workspace_open
    util.lua                shared helpers
scripts/dashboard.lua       live agent board (rex do)
bin/rexo                    shell front end
claude/skills/restart/      Claude Code /restart skill, linked to ~/.claude/skills/restart
install.sh
```

## Things worth knowing about Rex here

- **Actions run inside the Rex server**, whose `PATH` is just `/usr/bin:/bin:/usr/sbin:/sbin`.
  Only call system tools (`git`, `mkdir`) from `rex.exec`. Anything that needs your tools runs in
  a terminal block, which gets your shell.
- **A block's `command` gets a login shell environment, not an interactive one.** Here
  `~/.zshrc` is what puts `~/.local/bin` (claude) and mise on `PATH`, so agents and workspace
  commands are typed into an interactive shell (`initial_input`) instead.
- **Writing to another session needs attaching first.** Focusing, closing, or even `view` on a
  session other than the action's own fails until it attaches. `util.attach` and
  `util.session_view` handle that.
- **The app only accepts client actions from the CLI with Remote Control on** (Settings →
  General). Without it, switching the app to another session happens only when the action ran
  from a key or the palette.
- `rex keymap` shows the merged bindings, and `rex actions` lists the custom actions.
