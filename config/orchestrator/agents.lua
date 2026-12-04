-- Parallel agent runner.
--
-- agent_new starts Claude Code on a task in its own git worktree and Rex tab.
-- Claude Code reports its state through the Program Status Protocol
-- (OSC 7501), so Rex already shows a spinner or an alert on each agent's tab,
-- and these actions read the same state to find the agent that needs you.
--
-- Agents are remembered in ~/.local/state/rex-orchestrator/agents.json, so
-- their worktrees can still be cleaned up after their tabs are closed.

local util = require("orchestrator.util")
local settings = require("orchestrator.settings")
local projects = require("projects")

local STATE_FILE = util.home() .. "/.local/state/rex-orchestrator/agents.json"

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

-- Every remembered agent, with its current state, most urgent first.
local function list_agents()
  local windows, by_label = util.windows()
  local agents = load_agents()
  local rebound = false
  local out = {}
  for _, a in ipairs(agents) do
    local w = windows[a.id]
    if w == nil then
      -- A restored session (after the Rex server restarts) keeps tab and
      -- pane labels but may not keep IDs. Find the agent's tab by its label
      -- and remember the new IDs.
      local found = by_label[settings.window_prefix .. a.slug]
      if found and found.labelled.agent then
        a.id = found.window_id
        a.session_id = found.session_id
        a.agent_block = found.labelled.agent
        a.shell_block = found.labelled.shell
        w, rebound = found, true
      end
    end
    local entry = {}
    for k, v in pairs(a) do entry[k] = v end
    if w == nil then
      entry.state = "closed"
    elseif w.blocks[a.agent_block] == nil then
      entry.state = "exited"
    elseif util.at_shell(w.session_id, a.agent_block) then
      -- Claude isn't running: still starting up, or it has exited.
      local young = a.created_ts and (os.time() - a.created_ts) < 20
      entry.state = young and "starting" or "exited"
    else
      entry.state, entry.detail = terminal_state(w.session_id, a.agent_block)
    end
    -- A tab moved to another session keeps its ID; follow it.
    if w ~= nil then entry.session_id = w.session_id end
    entry.live = (w ~= nil)
    table.insert(out, entry)
  end
  if rebound then save_agents(agents) end
  table.sort(out, function(x, y)
    local px, py = PRIORITY[x.state] or 9, PRIORITY[y.state] or 9
    if px ~= py then return px < py end
    return (x.created_at or "") > (y.created_at or "")
  end)
  return out
end

-- Ask which agent. `fallback` is the rexo command that asks in a terminal
-- when the app can't show palette prompts.
local function pick_agent(ctx, agents, title, filter, fallback)
  local items = {}
  for _, a in ipairs(agents) do
    if filter == nil or filter(a) then
      local detail = a.state .. (a.detail and (" · " .. a.detail) or "")
      table.insert(items, {
        id = a.id,
        title = a.slug,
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
  for _, a in ipairs(agents) do
    if a.id == id then return a end
  end
end

local function show_agent(ctx, a)
  local block = (a.state ~= "exited") and a.agent_block or a.shell_block
  util.show(ctx, a.session_id, a.id, block)
end

---------------------------------------------------------------- agent_new

local function pick_repo(ctx, cwd)
  local items = {}
  for _, p in ipairs(projects) do
    local dir = util.expand(p.dir)
    if dir and util.git_root(dir) then
      table.insert(items, { id = dir, title = p.name, subtitle = p.dir, icon = "folder" })
    end
  end
  local choice = util.pick(ctx, {
    title = "Start an agent in which repository?",
    placeholder = "Filter projects, or type a path",
    items = items,
    allow_other = true,
  }, { cmd = "agent", cwd = cwd })
  if choice == nil then return nil end
  if type(choice) == "table" then choice = util.expand(util.trim(choice.text)) end
  local root = util.git_root(choice)
  if root == nil then error("not a git repository: " .. tostring(choice), 0) end
  return root
end

-- A branch and worktree directory that don't exist yet.
local function unique_target(repo, slug)
  local n = 1
  while true do
    local name = (n == 1) and slug or (slug .. "-" .. n)
    local branch = settings.branch_prefix .. name
    local dir = settings.worktree_dir(repo, name)
    local taken = util.try({ "git", "-C", repo, "show-ref", "--verify", "--quiet", "refs/heads/" .. branch })
    if taken == nil and not util.exists(dir) then
      return name, branch, dir
    end
    n = n + 1
  end
end

-- The command line typed into the agent's shell.
--
-- It is typed into an interactive shell rather than run as the block's
-- command, because ~/.zshrc (which only interactive shells read) is what puts
-- claude and the mise tools on PATH. It also means that when the agent exits,
-- you're left at a prompt in its worktree.
--
-- The preamble goes in a file in the worktree's private git directory, so the
-- typed line stays short and `git worktree remove` cleans it up.
local function agent_command_line(task, name, dir, vars)
  local words = {}
  for _, part in ipairs(settings.agent_command) do
    table.insert(words, util.shell_quote(part))
  end
  table.insert(words, "--name " .. util.shell_quote(name))
  if settings.preamble then
    local text = settings.preamble
    for key, value in pairs(vars) do
      text = text:gsub("{" .. key .. "}", util.literal(value))
    end
    local gitdir = util.run({ "git", "-C", dir, "rev-parse", "--absolute-git-dir" })
    local file = gitdir .. "/rex-agent-prompt.md"
    local f = assert(io.open(file, "w"))
    f:write(util.trim(text), "\n")
    f:close()
    table.insert(words, '--append-system-prompt "$(cat ' .. util.shell_quote(file) .. ')"')
  end
  if settings.permission_mode then
    table.insert(words, "--permission-mode " .. util.shell_quote(settings.permission_mode))
  end
  table.insert(words, util.shell_quote(task))
  return table.concat(words, " ")
end

rex.action{
  name = "agent_new",
  title = "Agent: Start on a Task…",
  category = "Orchestrator",
  keywords = "claude worktree parallel task",
  description = "Start Claude Code on a task in its own git worktree and tab.",
  args = { task = "string?", repo = "string?", base = "string?", focus = "boolean?" },
  run = function(ctx, args)
    -- Which repository: an argument, the focused terminal's, or ask.
    local repo, cwd
    if args.repo then
      repo = util.git_root(util.expand(args.repo))
      if repo == nil then error("not a git repository: " .. args.repo, 0) end
    else
      cwd = util.block_cwd(ctx.block_id)
      repo = util.git_root(cwd)
    end
    if repo == nil then
      repo = pick_repo(ctx, cwd)
      if repo == nil then return end
    end

    if util.try({ "git", "-C", repo, "rev-parse", "--verify", "--quiet", "HEAD" }) == nil then
      error(util.basename(repo) .. " has no commits yet. Make a first commit, then start agents.", 0)
    end

    local task = args.task
    if task == nil or util.trim(task) == "" then
      local fallback = "agent --repo " .. util.shell_quote(repo)
      if args.base then fallback = fallback .. " --base " .. util.shell_quote(args.base) end
      task = util.input(ctx, {
        title = "New agent in " .. util.basename(repo),
        placeholder = "What should the agent do?",
        confirm = "Start agent",
      }, { cmd = fallback, cwd = repo })
      if task == nil then return end
    end
    task = util.trim(task)
    if task == "" then return end

    local base = args.base or util.run({ "git", "-C", repo, "rev-parse", "--abbrev-ref", "HEAD" })
    local name, branch, dir = unique_target(repo, util.slug(task))

    util.mkdir_p(util.dirname(dir))
    util.run({ "git", "-C", repo, "worktree", "add", "-b", branch, dir, base })

    local vars = { worktree = dir, branch = branch, base = base, repo = repo }
    local agent = rex.layout.block{
      flavor = util.SHELL,
      label = "agent",
      options = { cwd = dir, initial_input = agent_command_line(task, name, dir, vars) .. "\r" },
    }
    local layout = agent
    if settings.shell_pane then
      layout = rex.layout.horizontal(settings.shell_pane.ratio or 0.68, agent,
        rex.layout.block{ flavor = util.SHELL, label = "shell", options = { cwd = dir } })
    end

    local focus = settings.focus_new_agent
    if args.focus ~= nil then focus = args.focus end

    local w, err = rex.session.new_window{
      window_label = settings.window_prefix .. name,
      layout = layout,
      focus = focus,
    }
    if err ~= nil then
      -- Don't leave a worktree behind for an agent that never started.
      util.try({ "git", "-C", repo, "worktree", "remove", dir })
      util.try({ "git", "-C", repo, "branch", "-D", branch })
      error(err, 0)
    end

    local record = {
      id = w.window_id,
      session_id = ctx.session_id,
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
    local agents = load_agents()
    table.insert(agents, record)
    save_agents(agents)
    return record
  end,
}

---------------------------------------------------------------- status & jump

rex.action{
  name = "agent_status",
  title = "Agent: Status (JSON)",
  category = "Orchestrator",
  description = "Every agent and its current state, most urgent first.",
  run = function(ctx, args)
    return { agents = list_agents() }
  end,
}

local function live(a) return a.live end

-- What the CLI gets back after showing an agent, so rexo can tell whether
-- the app needs to switch sessions.
local function shown(ctx, a)
  return { id = a.id, slug = a.slug, state = a.state, session_id = a.session_id,
    other_session = (a.session_id ~= ctx.session_id) }
end

rex.action{
  name = "agent_jump",
  title = "Agent: Go to…",
  category = "Orchestrator",
  keywords = "switch agents list status",
  description = "Pick an agent, most urgent first, and show its tab.",
  run = function(ctx, args)
    local a, why = pick_agent(ctx, list_agents(), "Go to agent", live, "jump")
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
  description = "Show one agent's tab, given its window ID or slug.",
  args = { id = "string" },
  run = function(ctx, args)
    for _, a in ipairs(list_agents()) do
      if a.live and (a.id == args.id or a.slug == args.id) then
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
  keywords = "next blocked waiting done attention inbox",
  description = "Show the agent that is blocked, failed, or finished, most urgent first.",
  args = { pick = "boolean?" },
  run = function(ctx, args)
    local agents = list_agents()
    for _, a in ipairs(agents) do
      if a.live and (PRIORITY[a.state] or 9) <= PRIORITY.done and a.agent_block ~= ctx.block_id then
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

---------------------------------------------------------------- finish

rex.action{
  name = "agent_finish",
  title = "Agent: Finish…",
  category = "Orchestrator",
  keywords = "close remove clean worktree done",
  description = "Close an agent's tab and optionally remove its worktree. Its branch is kept.",
  args = { id = "string?", remove_worktree = "boolean?" },
  run = function(ctx, args)
    local agents = list_agents()
    local a
    if args.id then
      for _, x in ipairs(agents) do
        if x.id == args.id or x.slug == args.id then a = x end
      end
      if a == nil then error("no agent " .. args.id, 0) end
    else
      local why
      a, why = pick_agent(ctx, agents, "Finish agent", nil, "finish")
      if a == nil then
        if why == "none" then error("There are no agents to finish.", 0) end
        return
      end
    end

    local remove = args.remove_worktree
    if remove == nil then
      local choice = util.pick(ctx, {
        title = "Finish " .. a.slug,
        items = {
          { id = "remove", title = "Close the tab and remove the worktree",
            subtitle = "Keeps branch " .. a.branch, icon = "branch" },
          { id = "keep", title = "Close the tab, keep the worktree",
            subtitle = a.worktree, icon = "folder" },
        },
      }, { cmd = "finish --ask " .. util.shell_quote(a.slug) })
      if choice == nil then return end
      remove = (choice == "remove")
    end

    local present = util.exists(a.worktree)
    if remove and present then
      -- Check before closing anything, so a refusal leaves the agent running.
      local dirty = util.try({ "git", "-C", a.worktree, "status", "--porcelain" })
      if dirty == nil then
        error("can't read git status in " .. a.worktree, 0)
      elseif dirty ~= "" then
        error(a.slug .. " has uncommitted changes in " .. a.worktree ..
          ". Commit or discard them, or finish it keeping the worktree.", 0)
      end
    end

    -- Clean up first and close the tab last: when the agent finishes itself
    -- (rexo finish from its own shell), closing the tab ends the request,
    -- and the server stops the action there.
    if remove then
      if present then
        util.run({ "git", "-C", a.repo, "worktree", "remove", a.worktree })
      else
        util.try({ "git", "-C", a.repo, "worktree", "prune" })
      end
      forget(a.id)
    end

    if a.live then
      util.attach(ctx, a.session_id)
      local _, err = rex.session.close_window{ session_id = a.session_id, window_id = a.id }
      if err ~= nil then error(err, 0) end
    end
    return { id = a.id, slug = a.slug, branch = a.branch, worktree_removed = remove }
  end,
}
