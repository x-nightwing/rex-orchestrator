-- Project workspace launcher: turns the entries in projects.lua into Rex
-- sessions.

local util = require("orchestrator.util")
local projects = require("projects")

local function find_project(name)
  for _, p in ipairs(projects) do
    if p.name == name then return p end
  end
end

local function find_session(label)
  local list = rex.call("session.list") or {}
  for _, s in ipairs(list.sessions or {}) do
    if s.label == label then return s.session_id end
  end
end

local function pane_layout(pane, dir)
  local cwd = dir
  if pane.cwd then
    cwd = util.expand(pane.cwd)
    if cwd:sub(1, 1) ~= "/" then cwd = dir .. "/" .. cwd end
  end
  local options = { cwd = cwd }
  if pane.run then options.initial_input = pane.run .. "\r" end
  return rex.layout.block{ flavor = util.SHELL, label = pane.label, options = options }
end

local function tab_layout(tab, dir)
  if tab.layout then return tab.layout end -- a raw rex.layout tree
  local panes = tab.panes or { tab }
  local split = (tab.split == "below") and rex.layout.vertical or rex.layout.horizontal
  local function build(i)
    if i == #panes then return pane_layout(panes[i], dir) end
    local ratio = 1 / (#panes - i + 1)
    if i == 1 and tab.ratio then ratio = tab.ratio end
    return split(ratio, pane_layout(panes[i], dir), build(i + 1))
  end
  return build(1)
end

local function open(ctx, p)
  local existing = find_session(p.name)
  if existing then
    util.select_session(ctx, existing)
    return { name = p.name, session_id = existing, created = false, other_session = existing ~= ctx.session_id }
  end

  local dir = util.expand(p.dir)
  if dir == nil or not util.exists(dir) then
    error(p.name .. ": directory doesn't exist: " .. tostring(p.dir), 0)
  end

  local windows = {}
  for i, tab in ipairs(p.tabs or { { label = "shell" } }) do
    table.insert(windows, {
      window_label = tab.label or ("tab " .. i),
      layout = tab_layout(tab, dir),
    })
  end
  local s, err = rex.call("session.create", { label = p.name, initial_windows = windows })
  if s == nil then error(err, 0) end

  -- The server makes the last tab active; start on the first one instead.
  local first = s.initial_windows and s.initial_windows[1]
  util.show(ctx, s.session_id, first and first.window_id, nil)
  return { name = p.name, session_id = s.session_id, created = true, other_session = true }
end

rex.action{
  name = "workspace_open",
  title = "Open Project Workspace…",
  category = "Orchestrator",
  keywords = "project session layout tabs launch",
  description = "Open a project from projects.lua as its own session, or switch to it.",
  args = { name = "string?" },
  run = function(ctx, args)
    if args.name then
      local p = find_project(args.name)
      if p == nil then error("no project named " .. args.name .. " in projects.lua", 0) end
      return open(ctx, p)
    end

    local items = {}
    for _, p in ipairs(projects) do
      table.insert(items, {
        id = p.name,
        title = p.name,
        subtitle = p.dir,
        icon = "folder",
        detail = find_session(p.name) and "open" or nil,
      })
    end
    if #items == 0 then error("No projects yet. Add some to config/projects.lua.", 0) end
    local name = util.pick(ctx, { title = "Open project", placeholder = "Filter projects", items = items },
      { cmd = "ws" })
    if name == nil then return end
    return open(ctx, find_project(name))
  end,
}

rex.action{
  name = "workspace_list",
  title = "Project Workspaces (JSON)",
  category = "Orchestrator",
  description = "The projects in projects.lua, with their directories and whether each is open.",
  run = function(ctx, args)
    local out = {}
    for _, p in ipairs(projects) do
      local dir = util.expand(p.dir)
      table.insert(out, {
        name = p.name,
        dir = dir,
        open = find_session(p.name) ~= nil,
        git = dir ~= nil and util.git_root(dir) ~= nil,
      })
    end
    return { projects = out }
  end,
}
