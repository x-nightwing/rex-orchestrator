#!/bin/sh
# Link this repo into place and load the Rex config. Safe to run again.
#
#   config/   -> ~/.config/rex       (Rex's config directory)
#   bin/rexo  -> ~/.local/bin/rexo
#   claude/skills/restart -> ~/.claude/skills/restart   (Claude Code /restart skill)
#
# Nothing that already exists is replaced: move it aside and run this again.
set -eu

root=$(cd "$(dirname "$0")" && pwd -P)
config_dir=${XDG_CONFIG_HOME:-$HOME/.config}/rex

link() {
  src=$1 dst=$2
  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    echo "ok      $dst"
    return 0
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    echo "exists  $dst  (not ours; move it aside and rerun)" >&2
    return 1
  fi
  mkdir -p "$(dirname "$dst")"
  ln -s "$src" "$dst"
  echo "linked  $dst -> $src"
}

status=0
link "$root/config" "$config_dir" || status=1
link "$root/bin/rexo" "$HOME/.local/bin/rexo" || status=1
link "$root/claude/skills/restart" "$HOME/.claude/skills/restart" || status=1

for tool in rex jq git; do
  command -v "$tool" >/dev/null 2>&1 || { echo "missing $tool on PATH" >&2; status=1; }
done
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) echo "note    ~/.local/bin isn't on PATH, so rexo won't be found" >&2 ;;
esac

[ $status -eq 0 ] || exit $status

if [ -n "${REX_CONFIG:-}" ]; then
  echo "note    REX_CONFIG is set to $REX_CONFIG in this shell; the server reads its own environment" >&2
fi

rex config check >/dev/null || { rex config check; exit 1; }
rex config reload
echo "loaded  try alt+cmd+o (workspaces) or alt+cmd+a (agents) in Rex"
