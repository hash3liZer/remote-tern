#!/bin/sh
# install.sh - copy the remote-tern-host skill into your agent's skills folder(s).
#   ./install.sh            -> every existing one of ~/.claude/skills, ~/.agents/skills
#   ./install.sh DIR...     -> those folders (created if missing)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
src="$here/skills/remote-tern-host"
[ -f "$src/SKILL.md" ] || { echo "error: run this from a clone of remote-tern" >&2; exit 1; }

if [ $# -gt 0 ]; then dests="$*"
else
  dests=""
  for d in "$HOME/.claude/skills" "$HOME/.agents/skills"; do [ -d "$d" ] && dests="$dests $d"; done
  [ -n "$dests" ] || dests="$HOME/.claude/skills"
fi

for d in $dests; do
  mkdir -p "$d"
  rm -rf "$d/remote-tern-host"
  cp -R "$src" "$d/remote-tern-host"
  chmod +x "$d/remote-tern-host/scripts/"*.sh "$d/remote-tern-host/scripts/"*.mjs 2>/dev/null || true
  echo "installed: $d/remote-tern-host"
done
