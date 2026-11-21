#!/bin/sh
# BurndownBar Claude Code statusLine hook
# Captures Claude Code's native statusLine JSON payload locally (no network calls, no credentials).
umask 077
cache_dir="${BURNDOWNBAR_CLAUDE_CACHE_DIR:-$HOME/Library/Caches/local.burndownbar}"
snapshot_path="${BURNDOWNBAR_CLAUDE_STATUS_FILE:-$cache_dir/claude-status.json}"
upstream_file="${BURNDOWNBAR_CLAUDE_UPSTREAM_FILE:-$HOME/Library/Application Support/BurndownBar/claude-statusline-upstream.txt}"

mkdir -p "$(dirname "$snapshot_path")" 2>/dev/null || true
tmp="$snapshot_path.$$.tmp"
payload="$(cat)"
if [ -n "$payload" ]; then
  if printf '%s' "$payload" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$snapshot_path" 2>/dev/null || rm -f "$tmp" 2>/dev/null
  else
    rm -f "$tmp" 2>/dev/null
  fi
fi

if [ -s "$upstream_file" ]; then
  upstream_cmd="$(cat "$upstream_file")"
  printf '%s' "$payload" | /bin/sh -c "$upstream_cmd"
fi
