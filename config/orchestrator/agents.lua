-- Parallel agent runner.
--
-- agent_new starts Claude Code on a task in its own git worktree and Rex tab,
-- in the session named by settings.session ("Development Teams").
-- Claude Code reports its state through the Program Status Protocol
-- (OSC 7501), so Rex already shows a spinner or an alert on each agent's tab,
-- and these actions read the same state to find the agent that needs you.
--
-- Agents are remembered in ~/.local/state/rex-orchestrator/agents.json, so
-- their worktrees can still be cleaned up after their tabs are closed. A
-- team (teams.lua) is one record there with several members, one per pane.
-- An agent or team that has to work in another repository gets a worktree
-- there from agent_worktree, which adds it to the record's extra_worktrees,
-- so agent_finish removes it with the agent's own.
--
-- The module returns the pieces teams.lua builds on.

local util = require("orchestrator.util")
local settings = require("orchestrator.settings")
local projects = require("projects")

local M = {}

local STATE_FILE = util.home() .. "/.local/state/rex-orchestrator/agents.json"

-- A team's roles, in layout order: top left, top right, bottom left,
-- bottom right.
M.ROLES = { "master", "implementer", "tester", "reviewer" }

-- Lower sorts first: what needs you most.
local PRIORITY = {
  blocked = 1, error = 2, done = 3, idle = 4,
  working = 5, starting = 6, exited = 7, closed = 8,
}

local ICON = {
  blocked = "person", error = "star", done = "star", idle = "clock",
  working = "terminal", starting = "clock", exited = "folder", closed = "folder",
}

---------------------------------------------------------------- state file

local function load_agents()
  local data = util.read_json(STATE_FILE)
  return (data and data.agents) or {}
end

local function save_agents(agents)
  util.write_json(STATE_FILE, { version = 1, agents = agents })
end

local function forget(id)
  local kept = {}
  for _, a in ipairs(load_agents()) do
    if a.id ~= id then table.insert(kept, a) end
  end
  save_agents(kept)
end

function M.remember(record)
  local agents = load_agents()
  table.insert(agents, record)
  save_agents(agents)
end

---------------------------------------------------------------- live status

-- The agent's state from its terminal's program status records.
local function terminal_state(session_id, block_id)
  local res, err = rex.block.call(util.TERMINAL, "program_status", { session_id = session_id, block_id = block_id })
  if res == nil then error("can't read status for " .. block_id .. ": " .. tostring(err), 0) end
  local best
  for _, r in ipairs((res and res.records) or {}) do
    if r.id == nil or r.id == "" then best = r break end
    best = best or r
  end
  if best == nil then return "idle", nil end
  local detail = best.msg or best.kind
  return best.state or "idle", detail
end

-- Who runs Claude in which pane. A solo agent has one member, with no role.
local function members_of(record)
  return record.members or { { block = record.agent_block } }
end

-- A restored session (after the Rex server restarts) keeps tab and pane
-- labels but may not keep IDs. Find the record's tab by its label, take the
-- new IDs, and return the window. Returns nil if the tab isn't there.
local function rebind(record, by_label)
  local prefix = record.members and settings.team.window_prefix or settings.window_prefix
  local found = by_label[prefix .. record.slug]
  if found == nil then return nil end
  if record.members then
    for _, m in ipairs(record.members) do
      if found.labelled[m.role] == nil then return nil end
    end
    for _, m in ipairs(record.members) do m.block = found.labelled[m.role] end
  else
    if found.labelled.agent == nil then return nil end
    record.agent_block = found.labelled.agent
    record.shell_block = found.labelled.shell
  end
  record.id = found.window_id
  record.session_id = found.session_id
  return found
end

local function member_state(record, w, block)
  if w == nil then return "closed" end
  if w.blocks[block] == nil then return "exited" end
  if util.at_shell(w.session_id, block) then
    -- Claude isn't running: still starting up, or it has exited.
    local since = record.started_ts or record.created_ts
    local young = since and (os.time() - since) < 20
    return young and "starting" or "exited"
  end
  return terminal_state(w.session_id, block)
end

-- Every agent with its current state, most urgent first. A team member is
-- one entry, with the team's fields plus `role`; `key` (slug, or slug/role)
-- tells entries apart, and `id` is the tab, shared by a team's members.
function M.list()
  local windows, by_label = util.windows()
  local records = load_agents()
  local rebound = false
  local out = {}
  for _, record in ipairs(records) do
    local w = windows[record.id]
    if w == nil then
      w = rebind(record, by_label)
      if w ~= nil then rebound = true end
    end
    for _, m in ipairs(members_of(record)) do
      local entry = {}
      for k, v in pairs(record) do
        if k ~= "members" then entry[k] = v end
      end
      entry.key = m.role and (record.slug .. "/" .. m.role) or record.slug
      entry.role = m.role
      entry.agent_block = m.block
      entry.state, entry.detail = member_state(record, w, m.block)
      -- A tab moved to another session keeps its ID; follow it.
      if w ~= nil then entry.session_id = w.session_id end
      entry.live = (w ~= nil)
      table.insert(out, entry)
    end
  end
  if rebound then save_agents(records) end
  table.sort(out, function(x, y)
    local px, py = PRIORITY[x.state] or 9, PRIORITY[y.state] or 9
    if px ~= py then return px < py end
    if x.created_at ~= y.created_at then return (x.created_at or "") > (y.created_at or "") end
    return x.key < y.key
  end)
  return out
end

-- Whether an agent is waiting on you. A team's implementer, tester, and
-- reviewer report to its master, so one of them finishing doesn't need you.
local function needs_you(a)
  if a.state == "blocked" or a.state == "error" then return true end
  return a.state == "done" and (a.role == nil or a.role == "master")
end

-- Ask which agent. `fallback` is the rexo command that asks in a terminal
-- when the app can't show palette prompts. With `whole`, a team is one item
-- (for finishing it) instead of one per member.
local function pick_agent(ctx, agents, title, filter, fallback, whole)
  local items, by_id = {}, {}
  for _, a in ipairs(agents) do
    local id = whole and a.slug or a.key
    if by_id[id] == nil and (filter == nil or filter(a)) then
      by_id[id] = a
      local detail = a.state .. (a.detail and (" · " .. a.detail) or "")
      table.insert(items, {
        id = id,
        title = (whole and a.role) and (a.slug .. " (team)") or id,
        subtitle = util.basename(a.repo) .. " · " .. a.task,
        detail = detail,
        icon = ICON[a.state],
      })
    end
  end
  if #items == 0 then return nil, "none" end
  local id = util.pick(ctx, { title = title, placeholder = "Filter agents", items = items },
    { cmd = fallback })
  if id == nil then return nil, "cancelled" end
  return by_id[id]
end

local function show_agent(ctx, a)
  local block = a.agent_block
  -- A solo agent that has exited shows its shell; a team member, its tab.
  if a.state == "exited" then block = a.shell_block end
  util.show(ctx, a.session_id, a.id, block)
end

---------------------------------------------------------------- starting

local function pick_repo(ctx, cwd, kind)
  local items = {}
  for _, p in ipairs(projects) do
    local dir = util.expand(p.dir)
    if dir and util.git_root(dir) then
      table.insert(items, { id = dir, title = p.name, subtitle = p.dir, icon = "folder" })
    end
  end
  local choice = util.pick(ctx, {
    title = "Start " .. (kind == "team" and "a team" or "an agent") .. " in which repository?",
    placeholder = "Filter projects, or type a path",
    items = items,
    allow_other = true,
  }, { cmd = kind, cwd = cwd })
  if choice == nil then return nil end
  if type(choice) == "table" then choice = util.expand(util.trim(choice.text)) end
  local root = util.git_root(choice)
  if root == nil then error("not a git repository: " .. tostring(choice), 0) end
  return root
end

-- The repository and task for a new agent or team (`kind`, which is also the
-- rexo command that asks in a terminal): from the arguments, the focused
-- terminal, or by asking. Returns nil when the question was cancelled or
-- handed to a terminal.
function M.repo_and_task(ctx, args, kind)
  local repo, cwd
  if args.repo then
    repo = util.git_root(util.expand(args.repo))
    if repo == nil then error("not a git repository: " .. args.repo, 0) end
  else
    cwd = util.block_cwd(ctx.block_id)
    repo = util.git_root(cwd)
  end
  if repo == nil then
    repo = pick_repo(ctx, cwd, kind)
    if repo == nil then return nil end
  end

  if util.try({ "git", "-C", repo, "rev-parse", "--verify", "--quiet", "HEAD" }) == nil then
    error(util.basename(repo) .. " has no commits yet. Make a first commit, then start " .. kind .. "s.", 0)
  end

  local task = args.task
  if task == nil or util.trim(task) == "" then
    local fallback = kind .. " --repo " .. util.shell_quote(repo)
    if args.base then fallback = fallback .. " --base " .. util.shell_quote(args.base) end
    task = util.input(ctx, {
      title = "New " .. kind .. " in " .. util.basename(repo),
      placeholder = "What should the " .. kind .. " do?",
      confirm = "Start " .. kind,
    }, { cmd = fallback, cwd = repo })
    if task == nil then return nil end
  end
  task = util.trim(task)
  if task == "" then return nil end
  return repo, task
end

-- A slug, branch and worktree directory that don't exist yet. With
-- any_slug, the slug may be one an agent or team already has (an extra
-- worktree takes its agent's slug); otherwise no other agent or team uses it.
local function unique_target(repo, slug, branch_prefix, any_slug)
  local used = {}
  if not any_slug then
    for _, a in ipairs(load_agents()) do used[a.slug] = true end
  end
  local n = 1
  while true do
    local name = (n == 1) and slug or (slug .. "-" .. n)
    local branch = branch_prefix .. name
    local dir = settings.worktree_dir(repo, name)
    local taken = util.try({ "git", "-C", repo, "show-ref", "--verify", "--quiet", "refs/heads/" .. branch })
    if not used[name] and taken == nil and not util.exists(dir) then
      return name, branch, dir
    end
    n = n + 1
  end
end

-- Make a branch and a worktree for a task. Returns the slug, branch,
-- worktree directory and base. any_slug is unique_target's.
function M.add_worktree(repo, task, base, branch_prefix, any_slug)
  base = base or util.run({ "git", "-C", repo, "rev-parse", "--abbrev-ref", "HEAD" })
  local name, branch, dir = unique_target(repo, util.slug(task), branch_prefix, any_slug)
  util.mkdir_p(util.dirname(dir))
  util.run({ "git", "-C", repo, "worktree", "add", "-b", branch, dir, base })
  return name, branch, dir, base
end

-- Undo add_worktree, for an agent or team that never started.
function M.remove_worktree(repo, dir, branch)
  util.try({ "git", "-C", repo, "worktree", "remove", dir })
  util.try({ "git", "-C", repo, "branch", "-D", branch })
end

-- Open an agent's or team's tab in the settings.session session, creating
-- that session if it's missing, or in the caller's session when
-- settings.session is nil. Returns the session ID and the new window
-- (window_id, block_ids), or nil and an error.
function M.open_tab(ctx, label, layout, focus)
  local session_id = ctx.session_id
  if settings.session then
    session_id = util.find_session(settings.session)
    if session_id == nil then
      local s, err = rex.call("session.create", {
        label = settings.session,
        initial_windows = { { window_label = label, layout = layout } },
      })
      if s == nil then return nil, nil, err end
      return s.session_id, s.initial_windows[1]
    end
    util.attach(ctx, session_id)
  end
  local w, err = rex.session.new_window{
    session_id = session_id,
    window_label = label,
    layout = layout,
    focus = focus,
  }
  return session_id, w, err
end

-- Fill {name} placeholders in a prompt.
function M.fill(text, vars)
  for key, value in pairs(vars) do
    text = text:gsub("{" .. key .. "}", util.literal(value))
  end
  return text
end

-- How Claude is started in one pane: its session name, the file its appended
-- prompt goes in, the tools it may use without asking, and its model. A solo
-- agent has no role. A team member may run `rexo tell` to message its
-- teammates, and runs the model settings.team.models gives its role. A solo
-- agent and a team's master may run `rexo worktree`, which their prompts say
-- to do only once the user agrees.
local function launch_opts(slug, role)
  local worktree_tool = "Bash(rexo worktree *)"
  if role == nil then
    return { name = slug, prompt_file = "rex-agent-prompt.md", allowed = { worktree_tool } }
  end
  local allowed = { "Bash(rexo tell *)" }
  if role == "master" then table.insert(allowed, worktree_tool) end
  return {
    name = role .. "@" .. slug,
    prompt_file = "rex-team-" .. role .. ".md",
    allowed = allowed,
    model = (settings.team.models or {})[role],
  }
end

-- Settings every agent and team member gets on top of your own: a hook that
-- runs `rexo guard` before each Bash command. It refuses `git worktree add`,
-- whatever the prompts say, so an agent's worktrees all come from `rexo
-- worktree` and finish and cleanup know about them.
local GUARD_SETTINGS = '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"rexo guard"}]}]}}'

-- The appended prompt goes in a file in the worktree's private git directory,
-- so the typed line stays short and `git worktree remove` cleans it up.
local function prompt_path(dir, file)
  return util.run({ "git", "-C", dir, "rev-parse", "--absolute-git-dir" }) .. "/" .. file
end

local function command_line(launch, prompt_file, task)
  local words = {}
  for _, part in ipairs(settings.agent_command) do
    table.insert(words, util.shell_quote(part))
  end
  if launch.allowed then
    -- --allowedTools takes several values, so the flags after it end the
    -- list; the task mustn't come straight after it.
    table.insert(words, "--allowedTools " .. util.shell_quote(table.concat(launch.allowed, ",")))
  end
  table.insert(words, "--name " .. util.shell_quote(launch.name))
  table.insert(words, "--settings " .. util.shell_quote(GUARD_SETTINGS))
  if launch.model then
    table.insert(words, "--model " .. util.shell_quote(launch.model))
  end
  if prompt_file then
    table.insert(words, '--append-system-prompt "$(cat ' .. util.shell_quote(prompt_file) .. ')"')
  end
  if settings.permission_mode then
    table.insert(words, "--permission-mode " .. util.shell_quote(settings.permission_mode))
  end
  if task then table.insert(words, util.shell_quote(task)) end
  return table.concat(words, " ")
end

-- The command line typed into a pane's shell to start Claude Code.
--
-- It is typed into an interactive shell rather than run as the block's
-- command, because ~/.zshrc (which only interactive shells read) is what puts
-- claude and the mise tools on PATH. It also means that when the agent exits,
-- you're left at a prompt in its worktree.
--
-- opts: dir (the worktree), slug, role (nil for a solo agent), and optionally
-- prompt (appended to the system prompt) and task (the first message).
function M.claude_command_line(opts)
  local launch = launch_opts(opts.slug, opts.role)
  local file
  if opts.prompt then
    file = prompt_path(opts.dir, launch.prompt_file)
    local f = assert(io.open(file, "w"))
    f:write(util.trim(opts.prompt), "\n")
    f:close()
  end
  return command_line(launch, file, opts.task)
end

-- A solo agent's tab: Claude, typing `line`, on the left, and a shell in the
-- same worktree on the right unless settings.shell_pane is false.
function M.solo_layout(dir, line)
  local agent = rex.layout.block{
    flavor = util.SHELL,
    label = "agent",
    options = { cwd = dir, initial_input = line .. "\r" },
  }
  if not settings.shell_pane then return agent end
  return rex.layout.horizontal(settings.shell_pane.ratio or 0.68, agent,
    rex.layout.block{ flavor = util.SHELL, label = "shell", options = { cwd = dir } })
end

-- A team's tab: one pane per role, labelled with it, typing line(role).
-- The window's block_ids come back in M.ROLES order.
function M.team_layout(dir, line)
  local panes = {}
  for _, role in ipairs(M.ROLES) do
    panes[role] = rex.layout.block{
      flavor = util.SHELL,
      label = role,
      options = { cwd = dir, initial_input = line(role) .. "\r" },
    }
  end
  return rex.layout.vertical(0.5,
    rex.layout.horizontal(0.5, panes.master, panes.implementer),
    rex.layout.horizontal(0.5, panes.tester, panes.reviewer))
end

-- The command that starts Claude again in an agent's or team member's pane
-- (an entry from M.list), with the flags it was first started with but
-- without the task. It reuses the prompt file as written at the start, so
-- editing the prompts in settings.lua doesn't change a running agent's role.
-- agent_command, permission_mode and team.models are read now, though, so a
-- change to those takes effect when the agent restarts.
function M.relaunch_line(a)
  local launch = launch_opts(a.slug, a.role)
  local file = prompt_path(a.worktree, launch.prompt_file)
  return command_line(launch, util.exists(file) and file or nil, nil)
end

---------------------------------------------------------------- agent_new

rex.action{
  name = "agent_new",
  title = "Agent: Start on a Task…",
  category = "Orchestrator",
  keywords = "claude worktree parallel task",
  description = "Start Claude Code on a task in its own git worktree and tab.",
  args = { task = "string?", repo = "string?", base = "string?", focus = "boolean?" },
  run = function(ctx, args)
    local repo, task = M.repo_and_task(ctx, args, "agent")
    if repo == nil then return end

    local name, branch, dir, base = M.add_worktree(repo, task, args.base, settings.branch_prefix)

    local vars = { worktree = dir, branch = branch, base = base, repo = repo }
    local layout = M.solo_layout(dir, M.claude_command_line{
      dir = dir,
      slug = name,
      prompt = settings.preamble and M.fill(settings.preamble, vars),
      task = task,
    })

    local focus = settings.focus_new_agent
    if args.focus ~= nil then focus = args.focus end

    local session_id, w, err = M.open_tab(ctx, settings.window_prefix .. name, layout, focus)
    if w == nil then
      -- Don't leave a worktree behind for an agent that never started.
      M.remove_worktree(repo, dir, branch)
      error(err, 0)
    end
    if focus then
      util.show(ctx, session_id, w.window_id, w.block_ids[1])
    end

    local record = {
      id = w.window_id,
      session_id = session_id,
      slug = name,
      task = task,
      repo = repo,
      worktree = dir,
      branch = branch,
      base = base,
      agent_block = w.block_ids[1],
      shell_block = w.block_ids[2],
      created_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      created_ts = os.time(),
    }
    M.remember(record)
    -- Not saved: tells rexo the app has to switch sessions to show the agent.
    record.other_session = focus and session_id ~= ctx.session_id
    return record
  end,
}

---------------------------------------------------------------- status & jump

rex.action{
  name = "agent_status",
  title = "Agent: Status (JSON)",
  category = "Orchestrator",
  description = "Every agent and team member and its current state, most urgent first.",
  run = function(ctx, args)
    return { agents = M.list() }
  end,
}

rex.action{
  name = "agent_relaunch_command",
  title = "Agent: Relaunch Command (JSON)",
  category = "Orchestrator",
  description = "How to start Claude again in an agent's or team member's pane, with the flags it was first " ..
    "started with but without the task. The /restart skill adds --resume. Returns agent=false for a pane " ..
    "that isn't an agent's.",
  args = { block = "string?" },
  run = function(ctx, args)
    local block = args.block or ctx.block_id
    for _, a in ipairs(M.list()) do
      if a.live and a.agent_block == block then
        return { agent = true, key = a.key, command = M.relaunch_line(a) }
      end
    end
    return { agent = false }
  end,
}

local function live(a) return a.live end

-- What the CLI gets back after showing an agent, so rexo can tell whether
-- the app needs to switch sessions.
local function shown(ctx, a)
  return { id = a.id, slug = a.slug, key = a.key, state = a.state, session_id = a.session_id,
    other_session = (a.session_id ~= ctx.session_id) }
end

rex.action{
  name = "agent_jump",
  title = "Agent: Go to…",
  category = "Orchestrator",
  keywords = "switch agents team list status",
  description = "Pick an agent or team member, most urgent first, and show it.",
  run = function(ctx, args)
    local a, why = pick_agent(ctx, M.list(), "Go to agent", live, "jump")
    if a == nil then
      if why == "none" then error("No agents are running. Start one with Agent: Start on a Task…", 0) end
      return
    end
    show_agent(ctx, a)
    return shown(ctx, a)
  end,
}

rex.action{
  name = "agent_show",
  title = "Agent: Show by ID",
  category = "Orchestrator",
  description = "Show one agent, given its window ID, slug, or team/role. A team shows its most urgent member.",
  args = { id = "string" },
  run = function(ctx, args)
    for _, a in ipairs(M.list()) do
      if a.live and (a.key == args.id or a.id == args.id or a.slug == args.id) then
        show_agent(ctx, a)
        return shown(ctx, a)
      end
    end
    error("no running agent " .. args.id, 0)
  end,
}

rex.action{
  name = "agent_next",
  title = "Agent: Go to the One That Needs You",
  category = "Orchestrator",
  keywords = "next blocked waiting done attention inbox team",
  description = "Show the agent that is blocked, failed, or finished, most urgent first.",
  args = { pick = "boolean?" },
  run = function(ctx, args)
    local agents = M.list()
    for _, a in ipairs(agents) do
      if a.live and needs_you(a) and a.agent_block ~= ctx.block_id then
        show_agent(ctx, a)
        return shown(ctx, a)
      end
    end
    if args.pick == false then return end
    -- Nothing urgent: fall back to the picker.
    local a = pick_agent(ctx, agents, "No agent needs you. Go to…", live, "jump")
    if a then
      show_agent(ctx, a)
      return shown(ctx, a)
    end
  end,
}

---------------------------------------------------------------- more worktrees

-- An agent's or team's worktrees: its own first, then any extra ones.
local function worktrees_of(a)
  local trees = { { repo = a.repo, worktree = a.worktree, branch = a.branch } }
  for _, t in ipairs(a.extra_worktrees or {}) do table.insert(trees, t) end
  return trees
end

-- The slug of the agent or team that has this worktree, or nil.
local function tracked_by(dir)
  for _, r in ipairs(load_agents()) do
    for _, t in ipairs(worktrees_of(r)) do
      if t.worktree == dir then return r.slug end
    end
  end
end

-- The agent or team named, or else the one whose pane the request comes
-- from: a team member's, a solo agent's, or a solo agent's shell.
local function find_owner(ctx, name)
  for _, a in ipairs(M.list()) do
    if name then
      if a.slug == name or a.key == name or a.id == name then return a end
    elseif ctx.block_id and a.live and (a.agent_block == ctx.block_id or a.shell_block == ctx.block_id) then
      return a
    end
  end
  if name then error("there's no agent or team " .. name .. ".", 0) end
  error("this pane isn't an agent's. Run rexo worktree from an agent's or team member's pane, " ..
    "or name the agent or team with --agent.", 0)
end

rex.action{
  name = "agent_worktree",
  title = "Agent: Add a Worktree in Another Repository",
  category = "Orchestrator",
  keywords = "worktree repository repo extra team track",
  description = "Give an agent or team a worktree in another repository, on a branch named like its own, or track a " ..
    "worktree that already exists, so finishing the agent removes it too. path is the repository, or the " ..
    "existing worktree. Run it from the agent's pane as rexo worktree PATH, or name the agent or team.",
  args = { path = "string", agent = "string?", base = "string?", name = "string?" },
  run = function(ctx, args)
    local owner = find_owner(ctx, args.agent)
    local path = util.expand(util.trim(args.path))
    if path == nil or path:sub(1, 1) ~= "/" then
      error("give the repository as an absolute path, not " .. args.path, 0)
    end
    local top = util.git_root(path)
    if top == nil then error("not a git repository: " .. path, 0) end
    local git_dir = util.run({ "git", "-C", top, "rev-parse", "--path-format=absolute", "--git-dir" })
    local common = util.run({ "git", "-C", top, "rev-parse", "--path-format=absolute", "--git-common-dir" })

    local tree
    if git_dir ~= common then
      -- Already a worktree: track it. Its repository is the main worktree,
      -- which `git worktree list` gives first.
      local who = tracked_by(top)
      if who then error(top .. " is already tracked, by " .. who .. ".", 0) end
      local repo = util.run({ "git", "-C", top, "worktree", "list", "--porcelain" }):match("^worktree ([^\n]+)")
      tree = {
        repo = repo,
        worktree = top,
        branch = util.try({ "git", "-C", top, "symbolic-ref", "--short", "-q", "HEAD" }),
        adopted = true,
      }
    else
      if util.try({ "git", "-C", top, "rev-parse", "--verify", "--quiet", "HEAD" }) == nil then
        error(util.basename(top) .. " has no commits yet.", 0)
      end
      local prefix = owner.role and settings.team.branch_prefix or settings.branch_prefix
      local name = owner.slug
      if args.name and util.trim(args.name) ~= "" then name = args.name end
      local _, branch, dir, base = M.add_worktree(top, name, args.base, prefix, true)
      tree = { repo = top, worktree = dir, branch = branch, base = base }
    end

    -- Read the state file again: other actions may have run while git did.
    local records = load_agents()
    for _, r in ipairs(records) do
      if r.id == owner.id then
        r.extra_worktrees = r.extra_worktrees or {}
        table.insert(r.extra_worktrees, tree)
        save_agents(records)
        return { agent = owner.slug, team = (owner.role ~= nil), repo = tree.repo, worktree = tree.worktree,
          branch = tree.branch, base = tree.base, adopted = tree.adopted or false }
      end
    end
    if not tree.adopted then M.remove_worktree(tree.repo, tree.worktree, tree.branch) end
    error(owner.slug .. " was finished while its worktree was being made, so nothing was added.", 0)
  end,
}

---------------------------------------------------------------- resume

-- Where Claude Code keeps the conversations started in a directory:
-- ~/.claude/projects/<the path, each character that isn't a letter or digit
-- made "-">/<session id>.jsonl.
local function conversations_dir(dir)
  local base = os.getenv("CLAUDE_CONFIG_DIR") or (util.home() .. "/.claude")
  return base .. "/projects/" .. (dir:gsub("[^%w]", "-"))
end

local function is_command(text)
  return text:find("^%s*<command%-") ~= nil or text:find("^%s*<local%-command%-") ~= nil
end

-- Whether a conversation (a .jsonl file's text) has a prompt that someone
-- typed or sent with rexo tell, rather than only commands such as /clear
-- and /restart, which leave a conversation of their own.
local function has_prompt(text)
  for line in text:gmatch("[^\n]+") do
    if line:find('"type":"user"', 1, true) and not line:find('"isMeta":true', 1, true) then
      local d = rex.json.decode(line)
      local content = d and d.type == "user" and d.message and d.message.content
      if type(content) == "string" then
        if not is_command(content) then return true end
      elseif type(content) == "table" then
        for _, part in ipairs(content) do
          if part.type == "text" and type(part.text) == "string" and not is_command(part.text) then return true end
        end
      end
    end
  end
  return false
end

-- For each Claude session name (--name, so slug or role@slug), the session
-- ID of the most recently written conversation in dir with that name and a
-- prompt.
local function latest_conversations(dir)
  local cdir = conversations_dir(dir)
  local found = {}
  local listing = util.try({ "ls", "-t", cdir })
  if listing == nil then return found end
  for file in listing:gmatch("[^\n]+") do
    local id = file:match("^(.+)%.jsonl$")
    local f = id and io.open(cdir .. "/" .. file, "r")
    if f then
      local text = f:read("*a")
      f:close()
      local name
      for title in text:gmatch('"customTitle":"(.-)"') do name = title end
      if name and found[name] == nil and has_prompt(text) then found[name] = id end
    end
  end
  return found
end

-- Every agent and team whose tab is closed, once each, newest first.
local function closed_ones()
  local seen, out = {}, {}
  for _, a in ipairs(M.list()) do
    if not a.live and not seen[a.id] then
      seen[a.id] = true
      table.insert(out, a)
    end
  end
  return out
end

rex.action{
  name = "agent_resumable",
  title = "Agent: Resumable (JSON)",
  category = "Orchestrator",
  description = "Agents and teams whose tab is closed, newest first: what agent_resume reopens. resumable is " ..
    "false when the worktree is gone.",
  run = function(ctx, args)
    local out = {}
    for _, a in ipairs(closed_ones()) do
      table.insert(out, {
        slug = a.slug,
        team = (a.role ~= nil),
        repo = a.repo,
        worktree = a.worktree,
        branch = a.branch,
        created_at = a.created_at,
        title = util.trim((a.task or ""):match("^[^\n]*")),
        extra_worktrees = #(a.extra_worktrees or {}),
        resumable = util.exists(a.worktree),
      })
    end
    return { agents = out }
  end,
}

rex.action{
  name = "agent_resume",
  title = "Agent: Resume…",
  category = "Orchestrator",
  keywords = "reopen relaunch restore closed team continue conversation",
  description = "Reopen a closed agent's or team's tab in its worktree, and resume each member's latest Claude " ..
    "conversation. A member with none starts fresh. dry_run says which conversations, and opens nothing.",
  args = { id = "string?", focus = "boolean?", dry_run = "boolean?" },
  run = function(ctx, args)
    local a
    if args.id then
      for _, x in ipairs(M.list()) do
        if a == nil and (x.slug == args.id or x.key == args.id or x.id == args.id) then a = x end
      end
      if a == nil then error("there's no agent or team " .. args.id .. ".", 0) end
      if a.live then error(a.slug .. " is open already. Go to it with rexo jump.", 0) end
    else
      local why
      a, why = pick_agent(ctx, M.list(), "Resume which agent or team?", function(x) return not x.live end,
        "resume", true)
      if a == nil then
        if why == "none" then error("Nothing to resume: every agent and team is open or finished.", 0) end
        return
      end
    end
    if not util.exists(a.worktree) then
      error(a.slug .. "'s worktree " .. a.worktree .. " is gone, so it can't be resumed. " ..
        "rexo finish " .. a.slug .. " forgets it.", 0)
    end

    -- Each member's command is the one /restart would use, plus --resume.
    local team = (a.role ~= nil)
    local found = latest_conversations(a.worktree)
    local members = {}
    local function line(role)
      local cmd = M.relaunch_line({ slug = a.slug, role = role, worktree = a.worktree })
      local session = found[launch_opts(a.slug, role).name]
      table.insert(members, { role = role, session = session, resumed = (session ~= nil) })
      if session then cmd = cmd .. " --resume " .. util.shell_quote(session) end
      return cmd
    end
    local layout, prefix, focus
    if team then
      layout, prefix, focus = M.team_layout(a.worktree, line), settings.team.window_prefix, settings.team.focus
    else
      layout, prefix, focus = M.solo_layout(a.worktree, line(nil)), settings.window_prefix, settings.focus_new_agent
    end
    if args.focus ~= nil then focus = args.focus end
    if args.dry_run then
      return { slug = a.slug, team = team, members = members, dry_run = true }
    end

    local session_id, w, err = M.open_tab(ctx, prefix .. a.slug, layout, focus)
    if w == nil then error(err, 0) end

    -- Point the record at the new tab and panes.
    local records = load_agents()
    for _, r in ipairs(records) do
      if r.id == a.id then
        r.id, r.session_id, r.started_ts = w.window_id, session_id, os.time()
        if team then
          r.members = {}
          for i, role in ipairs(M.ROLES) do
            table.insert(r.members, { role = role, block = w.block_ids[i] })
          end
        else
          r.agent_block, r.shell_block = w.block_ids[1], w.block_ids[2]
        end
      end
    end
    save_agents(records)

    if focus then util.show(ctx, session_id, w.window_id, w.block_ids[1]) end
    return { id = w.window_id, slug = a.slug, team = team, session_id = session_id, members = members,
      other_session = focus and session_id ~= ctx.session_id }
  end,
}

---------------------------------------------------------------- finish

rex.action{
  name = "agent_finish",
  title = "Agent: Finish…",
  category = "Orchestrator",
  keywords = "close remove clean worktree done team",
  description = "Close an agent's or team's tab and optionally remove its worktree. Its branch is kept. " ..
    "closed_only refuses an agent or team whose tab is open, rather than closing it.",
  args = { id = "string?", remove_worktree = "boolean?", closed_only = "boolean?" },
  run = function(ctx, args)
    local agents = M.list()
    local a
    if args.id then
      for _, x in ipairs(agents) do
        if a == nil and (x.key == args.id or x.id == args.id or x.slug == args.id) then a = x end
      end
      if a == nil then error("no agent " .. args.id, 0) end
      if args.closed_only and a.live then
        error(a.slug .. "'s tab is open, so it was left as it is.", 0)
      end
    else
      local why
      a, why = pick_agent(ctx, agents, "Finish agent", nil, "finish", true)
      if a == nil then
        if why == "none" then error("There are no agents to finish.", 0) end
        return
      end
    end

    local trees = worktrees_of(a)
    local remove = args.remove_worktree
    if remove == nil then
      local what, kept = "the worktree", "Keeps branch " .. a.branch
      if #trees > 1 then
        what, kept = "its " .. #trees .. " worktrees", "Keeps their branches"
      end
      local choice = util.pick(ctx, {
        title = "Finish " .. a.slug,
        items = {
          { id = "remove", title = "Close the tab and remove " .. what,
            subtitle = kept, icon = "branch" },
          { id = "keep", title = "Close the tab, keep " .. what,
            subtitle = a.worktree .. (#trees > 1 and (" and " .. (#trees - 1) .. " more") or ""), icon = "folder" },
        },
      }, { cmd = "finish --ask " .. util.shell_quote(a.slug) })
      if choice == nil then return end
      remove = (choice == "remove")
    end

    if remove then
      -- Check every worktree before removing or closing anything, so a
      -- refusal leaves the agent as it was.
      for _, t in ipairs(trees) do
        if util.exists(t.worktree) then
          local dirty = util.try({ "git", "-C", t.worktree, "status", "--porcelain" })
          if dirty == nil then
            error("can't read git status in " .. t.worktree, 0)
          elseif dirty ~= "" then
            error(a.slug .. " has uncommitted changes in " .. t.worktree ..
              ". Commit or discard them, or finish it keeping its worktrees.", 0)
          end
        end
      end
    end

    -- Clean up first and close the tab last: when the agent finishes itself
    -- (rexo finish from its own shell), closing the tab ends the request,
    -- and the server stops the action there. A removal that fails leaves
    -- the record, so finishing again removes the rest.
    if remove then
      for _, t in ipairs(trees) do
        if util.exists(t.worktree) then
          util.run({ "git", "-C", t.repo, "worktree", "remove", t.worktree })
        else
          util.try({ "git", "-C", t.repo, "worktree", "prune" })
        end
      end
      forget(a.id)
    end

    if a.live then
      util.attach(ctx, a.session_id)
      local _, err = rex.session.close_window{ session_id = a.session_id, window_id = a.id }
      if err ~= nil then error(err, 0) end
    end
    local branches = {}
    for _, t in ipairs(trees) do
      if t.branch then table.insert(branches, { repo = util.basename(t.repo), branch = t.branch }) end
    end
    return { id = a.id, slug = a.slug, team = (a.role ~= nil), branch = a.branch, branches = branches,
      worktree_removed = remove, worktrees = #trees }
  end,
}

---------------------------------------------------------------- cleanup

-- The directories open panes are in: each terminal's foreground program's,
-- and those of the shells it runs under. Also returns how many terminals
-- couldn't be asked.
local function pane_dirs()
  local dirs, seen, unreadable = {}, {}, 0
  local function add(dir)
    if dir and dir ~= "" and not seen[dir] then
      seen[dir] = true
      table.insert(dirs, dir)
    end
  end
  for _, w in pairs(util.windows()) do
    for block_id, flavor in pairs(w.flavors) do
      if flavor:find("^com%.superlogical%.terminal") then
        local p = rex.block.call(util.TERMINAL, "process", { session_id = w.session_id, block_id = block_id })
        if p == nil then
          unreadable = unreadable + 1
        else
          add(p.foreground and p.foreground.cwd)
          for _, parent in ipairs(p.ancestors or {}) do add(parent.cwd) end
        end
      end
    end
  end
  return dirs, unreadable
end

-- rexo cleanup decides what's merged on the CLI side, where gh and your git
-- credentials are, and removes a tracked agent's or team's worktrees with
-- agent_finish (closed_only), so its record is forgotten too.
rex.action{
  name = "agent_cleanup_info",
  title = "Agent: Cleanup Info (JSON)",
  category = "Orchestrator",
  description = "What rexo cleanup needs: every agent and team with all its worktrees and whether its tab is " ..
    "open, the directories settings.cleanup_scan names, the directories open panes are in, and the " ..
    "prefixes of agents' and teams' branches.",
  run = function(ctx, args)
    local records, seen = {}, {}
    for _, a in ipairs(M.list()) do
      if not seen[a.id] then
        seen[a.id] = true
        table.insert(records, { slug = a.slug, team = (a.role ~= nil), live = a.live, worktrees = worktrees_of(a) })
      end
    end
    local scan = {}
    for _, dir in ipairs(settings.cleanup_scan or {}) do table.insert(scan, util.expand(dir)) end
    local dirs, unreadable = pane_dirs()
    -- Branches with these prefixes are agents' and teams', which cleanup
    -- may delete once merged even when no worktree has them any more.
    local prefixes = { settings.branch_prefix, settings.team.branch_prefix }
    return { agents = records, scan = scan, pane_dirs = dirs, unreadable_panes = unreadable,
      branch_prefixes = prefixes }
  end,
}

return M
