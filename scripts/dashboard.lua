-- A live board of every agent (and team member) and what it's doing, most
-- urgent first.
--
--   rex do scripts/dashboard.lua        (or: rexo dash)
--
-- It asks the server's agent_status action (config/orchestrator/agents.lua)
-- every two seconds and redraws. Ctrl+C to stop.

local ESC = "\27["
local COLOR = {
  blocked = "1;31", error = "31", done = "1;32", idle = "33",
  working = "36", starting = "2", exited = "2", closed = "2",
}
local LABEL = {
  blocked = "NEEDS YOU", error = "FAILED", done = "DONE", idle = "idle",
  working = "working", starting = "starting", exited = "exited", closed = "closed",
}

-- Fit s into n columns (byte-based; good enough for ASCII names and tasks).
local function fit(s, n)
  s = tostring(s or "")
  if n <= 0 then return "" end
  if #s > n then return s:sub(1, n - 1) .. "…" end
  return s .. string.rep(" ", n - #s)
end

local function width()
  local size = rex.block_id and rex.block.call("com.superlogical.terminal", "size", { block_id = rex.block_id })
  local cols = size and (size.cols or size.columns)
  return tonumber(cols) or 100
end

local STATE_W, AGENT_W, REPO_W = 10, 30, 16

-- A column: the text fitted to its width less one, then a space gutter.
local function col(s, n)
  return fit(s, n - 1) .. " "
end

local function render()
  local res, err = rex.invoke("agent_status")
  local cols = width() - 1 -- never touch the last column, so lines don't wrap
  local rest = cols - STATE_W - AGENT_W - REPO_W
  local out = { ESC .. "H" .. ESC .. "2J" }
  table.insert(out, ESC .. "1mAgents" .. ESC .. "0m  " .. ESC .. "2m" ..
    fit(os.date("%H:%M:%S") .. "  alt+cmd+a new · alt+shift+cmd+a team · alt+cmd+j go to · alt+shift+cmd+j next", cols - 8) ..
    ESC .. "0m\n\n")

  if res == nil then
    table.insert(out, ESC .. "31m" .. tostring(err) .. ESC .. "0m\n")
  elseif #res.agents == 0 then
    table.insert(out, "No agents yet. Press alt+cmd+a, or run: rexo agent \"<task>\"\n")
  else
    table.insert(out, ESC .. "2m" .. col("STATE", STATE_W) .. col("AGENT", AGENT_W) ..
      col("REPO", REPO_W) .. fit("TASK", rest) .. ESC .. "0m\n")
    for _, a in ipairs(res.agents) do
      local repo = (a.repo or ""):match("([^/]+)$") or ""
      local color = COLOR[a.state] or "0"
      -- What it's waiting on matters more than the task text, so it goes
      -- first, in the state's color. Truncate first, then color.
      -- Only the task's first line: a line break would split the row.
      local task = (a.task or ""):match("^[^\n]*")
      local tail = fit((a.detail and (a.detail .. " - ") or "") .. task, rest)
      if a.detail then
        local n = math.min(#a.detail, #tail)
        tail = ESC .. color .. "m" .. tail:sub(1, n) .. ESC .. "0m" .. tail:sub(n + 1)
      end
      table.insert(out, ESC .. color .. "m" .. col(LABEL[a.state] or a.state, STATE_W) .. ESC .. "0m" ..
        col(a.key or a.slug, AGENT_W) .. col(repo, REPO_W) .. tail .. "\n")
    end
  end
  io.write(table.concat(out))
  io.flush()
end

render()
rex.every(2, render)
