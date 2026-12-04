# rex-orchestrator

My [Rex](https://www.superlogical.com/rex/docs) setup, in one repo:

- **Rex config.** `config/` *is* `~/.config/rex`: keybindings, custom actions, settings.
- **Parallel agent runner.** Start Claude Code on a task in its own git worktree and tab, see which agents need you, jump to them, clean up after.
- **Project workspaces.** Describe a project's tabs and panes once, open the whole thing with one key.

Everything is Rex Lua plus a little shell. There's no build step.

## Install

```sh
./install.sh
```

This links `config/` → `~/.config/rex` and `bin/rexo` → `~/.local/bin/rexo`, then runs
`rex config check` and `rex config reload`. It never replaces a file it didn't create, and
it's safe to run again.

After editing anything in `config/`, run `rexo reload`. Rex doesn't watch the file.

`rexo --version` prints the git commit of the checkout `rexo` runs from, e.g. `rexo 7a0cbef`,
with `-dirty` added when tracked files have uncommitted changes. The installed `rexo` and the
live config are the same checkout, so this is the version Rex is running (as of the last
`rexo reload`).

> **Where the questions appear.** `alt+cmd+a`, `alt+cmd+j`, `alt+cmd+o` and "Agent: Finish…"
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
| `alt+cmd+j` | **go to an agent** (picker, most urgent first) |
| `alt+shift+cmd+j` | **go to the agent that needs you** (blocked, failed, or done) |
| `alt+cmd+o` | **open a project workspace** |

All of the actions are also in the command palette, under "Agent:" and "Open Project Workspace…".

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
```

When an agent is in another session, `rexo jump` / `rexo ws` can switch the app to it only
with Remote Control on (Settings → General). Otherwise they say so, and `cmd+k` gets you there.

Starting an agent does this:

1. Creates branch `agent/<slug>` and a worktree at `<repo>.worktrees/<slug>` from the current
   branch (or `--base`). The repo needs at least one commit.
2. Opens a tab `agent:<slug>`: Claude Code on the left, a shell in the same worktree on the right.
3. Types `claude --name <slug> --append-system-prompt … '<task>'` into that shell. Claude
   learns it's one of several agents, that it should stay in its worktree, and that it should
   commit when done and not push.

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
branch. Merge or delete branches yourself.

Agents are tracked in `~/.local/state/rex-orchestrator/agents.json`.

Tune the runner in `config/orchestrator/settings.lua`: worktree location, branch prefix,
permission mode (e.g. `acceptEdits`), whether new agents take focus, the shell pane, and the
preamble text.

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

## Layout

```
config/                     linked to ~/.config/rex
  init.lua                  entry point
  keys.lua                  keybindings and the resize mode
  projects.lua              your workspaces
  orchestrator/
    settings.lua            agent runner settings
    agents.lua              agent_new, agent_status, agent_jump, agent_next, agent_finish
    workspaces.lua          workspace_open
    util.lua                shared helpers
scripts/dashboard.lua       live agent board (rex do)
bin/rexo                    shell front end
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
