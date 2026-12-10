-- Agent teams.
--
-- team_new opens a tab of four Claude Code agents, one per pane, sharing one
-- git worktree:
--
--   master      | implementer
--   ------------+------------
--   tester      | reviewer
--
-- The tab opens in the session named by settings.team.session ("Development
-- Teams"), so teams have their own section in the sidebar.
--
-- The master gets the task and delegates. Agents message each other with
-- `rexo tell ROLE MESSAGE` (team_tell), which types the message into the
-- other agent's prompt. Only the master talks to the others; they talk only
-- to the master.
--
-- A team is one record in the agent state file (agents.lua), so
-- agent_status, agent_jump, agent_next and agent_finish cover its members.

local util = require("orchestrator.util")
local settings = require("orchestrator.settings")
local agents = require("orchestrator.agents")

local team = settings.team

-- In layout order: top left, top right, bottom left, bottom right.
local ROLES = { "master", "implementer", "tester", "reviewer" }
local HUB = "master"

-- Rules for tools members may use without asking: messaging each other.
local ALLOWED = { "Bash(rexo tell *)" }

-- Open a team's tab in the team.session session, creating that session if
-- it's missing, or in the caller's session when team.session is nil.
-- Returns the session ID and the new window (window_id, block_ids), or nil
-- and an error.
local function open_tab(ctx, label, layout, focus)
  local session_id = ctx.session_id
  if team.session then
    session_id = util.find_session(team.session)
    if session_id == nil then
      local s, err = rex.call("session.create", {
        label = team.session,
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

rex.action{
  name = "team_new",
  title = "Team: Start on a Task…",
  category = "Orchestrator",
  keywords = "claude agents team master implementer tester reviewer worktree",
  description = "Start a master, implementer, tester, and reviewer on a task, in one tab sharing one git worktree.",
  args = { task = "string?", repo = "string?", base = "string?", focus = "boolean?" },
  run = function(ctx, args)
    local repo, task = agents.repo_and_task(ctx, args, "team")
    if repo == nil then return end

    local name, branch, dir, base = agents.add_worktree(repo, task, args.base, team.branch_prefix)

    local panes = {}
    for _, role in ipairs(ROLES) do
      local vars = { role = role, team = name, worktree = dir, branch = branch, base = base, repo = repo }
      local prompt = agents.fill(team.prompts.shared .. "\n\n" .. team.prompts[role], vars)
      local line = agents.claude_command_line{
        dir = dir,
        name = role .. "@" .. name,
        prompt = prompt,
        prompt_file = "rex-team-" .. role .. ".md",
        allowed = ALLOWED,
        task = (role == HUB) and task or nil,
      }
      panes[role] = rex.layout.block{
        flavor = util.SHELL,
        label = role,
        options = { cwd = dir, initial_input = line .. "\r" },
      }
    end
    local layout = rex.layout.vertical(0.5,
      rex.layout.horizontal(0.5, panes.master, panes.implementer),
      rex.layout.horizontal(0.5, panes.tester, panes.reviewer))

    local focus = team.focus
    if args.focus ~= nil then focus = args.focus end

    local session_id, w, err = open_tab(ctx, team.window_prefix .. name, layout, focus)
    if w == nil then
      agents.remove_worktree(repo, dir, branch)
      error(err, 0)
    end

    -- block_ids come in layout order, the same order as ROLES.
    local members = {}
    for i, role in ipairs(ROLES) do
      table.insert(members, { role = role, block = w.block_ids[i] })
    end
    if focus then
      util.show(ctx, session_id, w.window_id, members[1].block)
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
      members = members,
      created_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      created_ts = os.time(),
    }
    agents.remember(record)
    -- Not saved: tells rexo the app has to switch sessions to show the team.
    record.other_session = focus and session_id ~= ctx.session_id
    return record
  end,
}

-- Why a teammate can't take a message now, or nil if it can. Typing into a
-- pane that isn't at Claude's prompt would answer a permission prompt (Return
-- picks its default) or run the text as a shell command.
local function unavailable(mate)
  local s = mate.state
  if s == "blocked" then
    return mate.role .. " is waiting for the user to answer a prompt in its pane" ..
      (mate.detail and (" (" .. mate.detail .. ")") or "") ..
      ". Tell the user, or try again once it's answered."
  elseif s == "starting" then
    return mate.role .. " is still starting. Try again in a few seconds."
  elseif s == "exited" or s == "closed" then
    return mate.role .. "'s Claude isn't running. Ask the user to start it again in its pane."
  end
end

rex.action{
  name = "team_tell",
  title = "Team: Message a Teammate",
  category = "Orchestrator",
  description = "Type a message into a teammate's prompt. Run it from a team agent's pane, as rexo tell ROLE MESSAGE. " ..
    "The implementer, tester, and reviewer can message only the master.",
  args = { to = "string", message = "string" },
  run = function(ctx, args)
    local list = agents.list()
    local me
    for _, a in ipairs(list) do
      if a.role and a.live and a.agent_block == ctx.block_id then me = a end
    end
    if me == nil then
      error("rexo tell works only from a team agent's pane (master, implementer, tester, or reviewer).", 0)
    end

    local to = util.trim(args.to):lower()
    local mate
    for _, a in ipairs(list) do
      if a.id == me.id and a.role == to then mate = a end
    end
    if mate == nil then
      error("there's no " .. to .. " on team " .. me.slug .. ". Roles: " .. table.concat(ROLES, ", ") .. ".", 0)
    end
    if to == me.role then error("you are the " .. to .. ". Name another role.", 0) end
    if me.role ~= HUB and to ~= HUB then
      error("only the master messages the " .. to .. ". Ask the master instead: rexo tell master \"...\"", 0)
    end

    -- Control characters could end the paste early and press keys, so keep
    -- only text, tabs and newlines.
    local message = util.trim(args.message:gsub("\r\n?", "\n"):gsub("[%z\1-\8\11-\31\127]", ""))
    if message == "" then error("the message is empty.", 0) end

    local why = unavailable(mate)
    if why then error("nothing was sent: " .. why, 0) end

    -- A paste, so newlines stay in one message, then Return to send it.
    -- Claude queues a message that arrives while it's working.
    util.attach(ctx, mate.session_id)
    local _, err = rex.call("block.event", {
      session_id = mate.session_id,
      block_id = mate.agent_block,
      event = { type = "paste", payload = { text = "[from " .. me.role .. "] " .. message } },
    })
    if err ~= nil then error("couldn't type into " .. to .. "'s pane: " .. tostring(err), 0) end
    local _, werr = rex.block.call(util.TERMINAL, "write",
      { session_id = mate.session_id, block_id = mate.agent_block, data = "\r" })
    if werr ~= nil then error("couldn't send the message to " .. to .. ": " .. tostring(werr), 0) end

    return { team = me.slug, from = me.role, to = to, state = mate.state }
  end,
}
