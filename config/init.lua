-- Rex configuration, kept in the rex-orchestrator repo.
--
-- install.sh links this directory to ~/.config/rex. After editing anything
-- here, run `rexo reload` (or `rex config check && rex config reload`).
--
-- Resume rules: Rex's built-in rules already resume Claude Code, Codex, etc.
-- after a restart. Override them here with rex.set if you need to, e.g.
--   rex.set("resume.trust.claude.dir", "~/x-nightwing")

require("keys")
require("orchestrator.agents")
require("orchestrator.teams")
require("orchestrator.workspaces")
