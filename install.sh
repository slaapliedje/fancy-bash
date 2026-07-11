#!/usr/bin/env bash
#
# Point Claude Code's statusLine at this clone, wherever it happens to live.
#
#   ./install.sh            merge into ~/.claude/settings.json (backs it up first)
#   ./install.sh --print    just show the JSON block; change nothing
#   ./install.sh --uninstall  remove the statusLine key
#
# The statusLine command must be an absolute path, so it can't be committed —
# it differs on every machine. That's the only thing this script exists to do.

set -uo pipefail

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
SL="$DIR/statusline.sh"
SETTINGS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
MODE=${1:-install}

say()  { printf '%s\n' "$*"; }
warn() { printf '\033[33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }
ok()   { printf '\033[32m✓\033[0m %s\n' "$*"; }

# ─────────────────────────────────────────── dependencies ──
command -v jq >/dev/null || die "jq is required (apt install jq / brew install jq)"
[[ -r $SL ]] || die "statusline.sh not found next to install.sh — clone is incomplete?"
chmod +x "$SL"

(( BASH_VERSINFO[0] >= 4 )) || die "bash 4+ required (you have $BASH_VERSION). On macOS: brew install bash"

# A Nerd Font is a hard requirement for the powerline separators and icons; without
# one the bar renders as a row of tofu. fc-list is Linux-only, so on macOS we can
# only shrug — it's the terminal's font setting that matters, not the system's.
#
# Note the herestring: `fc-list | grep -q` looks correct and is not. grep -q exits on
# the first match, SIGPIPEs fc-list, and under `set -o pipefail` the pipeline reports
# 141 — so a machine that HAS the font gets told it doesn't.
if command -v fc-list >/dev/null; then
  if ! grep -qi 'nerd font' <<< "$(fc-list 2>/dev/null)"; then
    warn "No Nerd Font found. The icons and powerline arrows will render as tofu."
    warn "  https://www.nerdfonts.com/  — then set it as your terminal font."
  fi
fi

BLOCK=$(jq -n --arg cmd "$SL" '{statusLine: {type: "command", command: $cmd, padding: 0}}')

if [[ $MODE == --print ]]; then
  printf '%s\n' "$BLOCK"
  exit 0
fi

# ─────────────────────────────────────────── settings.json ──
mkdir -p "$(dirname "$SETTINGS")"
[[ -f $SETTINGS ]] || printf '{}\n' > "$SETTINGS"

jq -e . "$SETTINGS" >/dev/null 2>&1 \
  || die "$SETTINGS is not valid JSON. Fix or move it, then re-run."

BAK="$SETTINGS.bak-fancybash"
cp "$SETTINGS" "$BAK"

if [[ $MODE == --uninstall ]]; then
  jq 'del(.statusLine)' "$BAK" > "$SETTINGS" || die "failed to write $SETTINGS"
  ok "Removed statusLine. Previous settings backed up to $BAK"
  exit 0
fi

# Merge rather than overwrite: settings.json holds the user's theme, permissions,
# MCP servers — clobbering it to install a status bar would be rude.
jq --argjson block "$BLOCK" '. * $block' "$BAK" > "$SETTINGS" \
  || die "failed to write $SETTINGS (restore from $BAK)"

ok "statusLine → $SL"
say "  settings: $SETTINGS  (backup: $BAK)"
say ""
say "Preview:"
COLUMNS=${COLUMNS:-100} "$SL" < "$DIR/fixtures/typical.json"
say ""
say "Restart Claude Code, or run /statusline to reload."
