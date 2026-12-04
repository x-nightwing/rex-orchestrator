# rex-orchestrator

Rex config (`config/` is symlinked as `~/.config/rex`), a parallel Claude Code agent runner,
and a project workspace launcher, written as Rex Lua actions plus POSIX sh. See README.md.

## Working on it

- Validate a change before loading it: `rex config check config/init.lua`. Load it with
  `rexo reload`. The live config *is* this directory, so a broken file breaks the user's keys.
- `rex do config/init.lua --action NAME key=value` runs an action from the working copy, but in
  the CLI process (your PATH, attached to your session). The real thing runs in the server.
  Re-test through the server (`rex do NAME ...` after `rexo reload`) before calling it done.
- Test agents against a throwaway git repo in a temp dir, never this one. Clean up with
  `rexo finish <slug>`.
- Lua is 5.1. `io.popen` and `os.execute` are disabled; use `rex.exec`. API docs:
  `curl -s https://www.superlogical.com/rex/docs/reference/lua.md`, `rex api describe METHOD`.

## Rules the code depends on

- Server actions have PATH `/usr/bin:/bin:/usr/sbin:/sbin`: only system tools in `rex.exec`.
- Start user programs (claude, dev servers) with `initial_input` into an interactive shell, not
  `options.command`: the login shell env lacks `~/.local/bin` and mise.
- Writing to, or viewing, a session other than `ctx.session_id` needs `util.attach` /
  `util.session_view` first. `rex.session.attach` doesn't exist in server actions.
- Prompts go through `util.pick(ctx, opts, fallback)` / `util.input(...)`, never `rex.ui.*`
  directly. The Stable app can't show palette prompts ("unsupported"), so from a key or the
  palette they open `rexo --hold <fallback.cmd>` in a floating terminal, and `rexo` asks in the
  terminal and calls the action back with arguments. Every prompt needs a matching rexo path.
  Any other prompt failure is an error, never a silent cancel.
- You can't faithfully simulate a key press: `client.action` with `origin=key` from a script
  routes the prompt to the script's own connection, and it hangs. Test the floating path by
  calling `util.float_rexo` from a `rex do` script, and the palette path by asking the user to
  press the key.
- Only queue client actions (`util.select_session`) for `ctx.origin` key/palette.
- Don't bind keys that collide with Rex for Mac defaults (listed at the top of `config/keys.lua`).
