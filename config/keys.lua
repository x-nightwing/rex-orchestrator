-- Cmd-based shortcuts, layered on top of Rex for Mac's defaults.
--
-- Defaults you already have (no need to bind them here):
--   cmd+d / shift+cmd+d          split right / down
--   alt+cmd+arrows               focus the pane in that direction
--   alt+shift+cmd+arrows         move the pane in that direction
--   shift+cmd+enter              zoom the pane
--   cmd+[ / cmd+]                previous / next pane
--   cmd+t, cmd+w, cmd+1..9       new tab, close, go to tab
--   cmd+k                        switch session
--   shift+cmd+p                  command palette
--
-- `rex keymap` shows the merged result; `rex -C <client> actions` lists
-- every action the app offers.

-- Tabs, the way Safari and Terminal do it.
rex.bind("shift+cmd+[", "client.tab.previous")
rex.bind("shift+cmd+]", "client.tab.next")

-- Resize the focused pane. Hold shift for bigger steps.
for _, dir in ipairs({ "left", "right", "up", "down" }) do
  rex.bind("ctrl+cmd+" .. dir, "pane.resize", { direction = dir })
  rex.bind("ctrl+shift+cmd+" .. dir, "pane.resize", { direction = dir, amount = 15 })
end
rex.bind("ctrl+cmd+=", "pane.balance")

-- Resize mode for longer adjustments: ctrl+cmd+r, then plain arrows.
-- Escape or Return leaves it.
rex.mode("resize", { exclusive = true })
rex.bind("ctrl+cmd+r", "client.mode.enter", { name = "resize" })
for _, dir in ipairs({ "left", "right", "up", "down" }) do
  rex.bind("resize/" .. dir, "pane.resize", { direction = dir })
  rex.bind("resize/shift+" .. dir, "pane.resize", { direction = dir, amount = 15 })
end
rex.bind("resize/=", "pane.balance")
rex.bind("resize/enter", "client.mode.exit")

-- Orchestrator (actions defined in orchestrator/*.lua).
rex.bind("alt+cmd+a", "agent_new")            -- start an agent on a task
rex.bind("alt+shift+cmd+a", "team_new")       -- start a team (master, implementer, tester, reviewer)
rex.bind("alt+cmd+j", "agent_jump")           -- pick an agent to look at
rex.bind("alt+shift+cmd+j", "agent_next")     -- go to the agent that needs you most
rex.bind("alt+cmd+o", "workspace_open")       -- open a project workspace
