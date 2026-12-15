-- Small helpers shared by the orchestrator actions.
--
-- Note: actions run inside the Rex server, whose PATH is only
-- /usr/bin:/bin:/usr/sbin:/sbin. Everything rex.exec runs here (git, mkdir)
-- lives there. Programs started in terminal blocks get your login shell's
-- environment instead.

local M = {}

M.TERMINAL = "com.superlogical.terminal"
M.SHELL = "com.superlogical.terminal.shell"

function M.home()
  return os.getenv("HOME")
end

function M.trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.expand(path)
  if path == nil or path == "" then return nil end
  if path == "~" then return M.home() end
  if path:sub(1, 2) == "~/" then return M.home() .. path:sub(2) end
  return path
end

function M.basename(path)
  return (path:gsub("/+$", ""):match("([^/]+)$"))
end

function M.dirname(path)
  return path:gsub("/+$", ""):match("^(.*)/[^/]*$") or "/"
end

-- A short, filesystem- and branch-safe name for a task, cut at a word break.
function M.slug(text, max)
  max = max or 40
  local s = text:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
  if #s > max then
    local head = s:sub(1, max + 1)
    local cut = head:match("^(.*)%-[^%-]*$")
    s = (cut and #cut >= 8) and cut or s:sub(1, max)
    s = s:gsub("%-+$", "")
  end
  if s == "" then s = "task" end
  return s
end

-- Escape a string for use as a gsub replacement.
function M.literal(s)
  return (s:gsub("%%", "%%%%"))
end

-- Quote a word for sh, bash, zsh, or fish.
function M.shell_quote(s)
  if s:match("^[%w%-%./_=:,@+]+$") then return s end
  return "'" .. (s:gsub("'", "'\\''")) .. "'"
end

local SHELLS = { sh = true, bash = true, zsh = true, fish = true, dash = true, ksh = true, login = true }

-- Whether a terminal's foreground program is just its shell. Raises if the
-- terminal can't be asked, so a failed call never looks like an exit.
function M.at_shell(session_id, block_id)
  local p, err = rex.block.call(M.TERMINAL, "process", { session_id = session_id, block_id = block_id })
  if p == nil then error("can't read process for " .. block_id .. ": " .. tostring(err), 0) end
  local fg = p.foreground
  if fg == nil then return true end
  local name = (fg.argv0 or fg.name or ""):gsub("^%-", ""):match("([^/]+)$") or ""
  return SHELLS[name] == true
end

-- Run a command and return its trimmed stdout. Raises a readable error.
function M.run(argv, opts)
  local r, err = rex.exec(argv, opts)
  if r == nil then
    error(argv[1] .. ": " .. tostring(err), 0)
  end
  if not r.ok then
    local out = M.trim(r.stderr ~= "" and r.stderr or r.stdout)
    error(table.concat(argv, " ") .. " failed: " .. out, 0)
  end
  return M.trim(r.stdout)
end

-- Run a command and return its trimmed stdout, or nil if it failed.
function M.try(argv, opts)
  local r = rex.exec(argv, opts)
  if r ~= nil and r.ok then return M.trim(r.stdout) end
  return nil
end

function M.exists(path)
  local f = io.open(path, "r")
  if f then f:close() return true end
  return false
end

function M.mkdir_p(dir)
  M.run({ "mkdir", "-p", dir })
end

function M.read_json(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  if text == "" then return nil end
  local value, err = rex.json.decode(text)
  if value == nil then
    error("can't read " .. path .. ": " .. tostring(err), 0)
  end
  return value
end

-- Write JSON atomically: to a temporary file, then rename over the target.
-- Only runs mkdir (which yields to other actions) when the directory is
-- missing, so a read-modify-write of the file isn't interleaved.
function M.write_json(path, value)
  local text = assert(rex.json.encode(value, { indent = true }))
  local tmp = path .. ".tmp"
  local f = io.open(tmp, "w")
  if f == nil then
    M.mkdir_p(M.dirname(path))
    f = assert(io.open(tmp, "w"))
  end
  f:write(text, "\n")
  f:close()
  assert(os.rename(tmp, path))
end

-- The working directory of the program in the foreground of a terminal.
-- (zsh doesn't report OSC 7, so the terminal's `pwd` method is empty.)
function M.block_cwd(block_id)
  if block_id == nil then return nil end
  local p = rex.block.call(M.TERMINAL, "process", { block_id = block_id })
  if p and p.foreground and p.foreground.cwd then
    return p.foreground.cwd
  end
  return nil
end

function M.git_root(dir)
  if dir == nil then return nil end
  return M.try({ "git", "-C", dir, "rev-parse", "--show-toplevel" })
end

-- The ID of the first session with this label, or nil.
function M.find_session(label)
  local list, err = rex.call("session.list")
  if list == nil then error("can't list sessions: " .. tostring(err), 0) end
  for _, s in ipairs(list.sessions or {}) do
    if s.label == label then return s.session_id end
  end
end

local function call_attach(session_id)
  -- rex.session.attach exists in `rex do` scripts but not in server actions.
  if type(rex.session.attach) == "function" then
    return rex.session.attach{ session_id = session_id }
  end
  return rex.call("session.attach", { session_id = session_id })
end

-- A session's view. Inside the server, view only answers for sessions the
-- caller is attached to; attaching answers with the view, so use that.
function M.session_view(session_id)
  local view, err = rex.session.view{ session_id = session_id }
  if view ~= nil then return view end
  local att, aerr = call_attach(session_id)
  if att ~= nil and att.view ~= nil then return att.view end
  return nil, aerr or err
end

-- Every window on the server, keyed by window ID, and the same windows
-- keyed by label. Each has `blocks` (block ID -> label), `labelled`
-- (block label -> block ID) and `flavors` (block ID -> flavor).
function M.windows()
  local out, by_label = {}, {}
  local list, err = rex.call("session.list")
  if list == nil then error("can't list sessions: " .. tostring(err), 0) end
  for _, s in ipairs(list.sessions or {}) do
    local view, verr = M.session_view(s.session_id)
    if view == nil then
      error("can't read session " .. (s.label or s.session_id) .. ": " .. tostring(verr), 0)
    end
    for _, w in ipairs(view.windows or {}) do
      local blocks, labelled, flavors = {}, {}, {}
      for _, layer in ipairs(w.layers or {}) do
        for _, b in ipairs(layer.blocks or {}) do
          blocks[b.block_id] = b.label or ""
          flavors[b.block_id] = b.flavor or ""
          if b.label and b.label ~= "" then labelled[b.label] = b.block_id end
        end
      end
      local entry = {
        window_id = w.window_id,
        session_id = s.session_id,
        session_label = s.label,
        label = w.label,
        blocks = blocks,
        labelled = labelled,
        flavors = flavors,
      }
      out[w.window_id] = entry
      if w.label and w.label ~= "" then by_label[w.label] = entry end
    end
  end
  return out, by_label
end

-- Open a floating terminal over the active window that runs a rexo command
-- line, such as "rexo jump". It runs in an interactive shell, because that's
-- what puts rexo, rex and claude on PATH here. `rexo --hold` keeps the pane
-- open when something fails, so the message can be read.
function M.float_rexo(ctx, cmdline, cwd)
  local shell = os.getenv("SHELL") or "/bin/zsh"
  local _, err = rex.session.new_layer{
    bounds = { 0.15, 0.12, 0.7, 0.6 },
    focus = true,
    layout = rex.layout.block{
      flavor = M.SHELL,
      label = "rexo",
      options = {
        cwd = cwd or M.home(),
        shell = "none",
        command = { shell, "-ic", "exec rexo --hold " .. cmdline },
      },
    },
  }
  if err ~= nil then error(err, 0) end
end

-- Ask in the app's command palette. Returns the answer, or nil when the
-- person cancelled or the question was handed to a terminal.
--
-- An app that can't show palette prompts answers "unsupported". Then, if the
-- action came from a key or the palette and there's a `fallback` (a rexo
-- command line that asks the same thing and finishes the job), it opens in a
-- floating terminal instead. Any other failure is an error, so it never looks
-- like a silent cancel.
local function ask(fn, ctx, opts, fallback)
  local answer, why, detail = fn(opts)
  if answer ~= nil or why == "cancelled" then return answer end
  if why == "unsupported" and fallback and (ctx.origin == "key" or ctx.origin == "palette") then
    M.float_rexo(ctx, fallback.cmd, fallback.cwd)
    return nil
  end
  error("couldn't ask \"" .. opts.title .. "\": " .. tostring(why) ..
    (detail and (" (" .. detail .. ")") or "") ..
    ". Pass the answer as an argument, or use rexo.", 0)
end

function M.pick(ctx, opts, fallback) return ask(rex.ui.pick, ctx, opts, fallback) end
function M.input(ctx, opts, fallback) return ask(rex.ui.input, ctx, opts, fallback) end

-- The server only accepts changes to a session the caller is attached to,
-- and an action starts out attached to its own. Reads such as view don't
-- need this.
function M.attach(ctx, session_id)
  if session_id == nil or session_id == ctx.session_id then return end
  call_attach(session_id)
end

-- Ask the app to show a session. Only when the action came from the app
-- itself: from the CLI, the app refuses unless Remote Control is on.
function M.select_session(ctx, session_id, window_id)
  if ctx.origin == "key" or ctx.origin == "palette" then
    rex.client.queue("session.select", { session_id = session_id, window_id = window_id })
  end
end

-- Bring a block (or a window) into view.
function M.show(ctx, session_id, window_id, block_id)
  M.attach(ctx, session_id)
  local _, err
  if block_id then
    _, err = rex.session.focus_block{ session_id = session_id, block_id = block_id }
  else
    _, err = rex.session.focus_window{ session_id = session_id, window_id = window_id }
  end
  if err ~= nil then error(err, 0) end
  M.select_session(ctx, session_id, window_id)
end

return M
