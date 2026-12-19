#!/usr/bin/env bash
#
# Claude Code statusLine — powerline bar + tiered compaction warning.
#
# Reads the statusLine JSON blob on stdin, prints the bar on stdout.
# Wire up via ~/.claude/settings.json:
#   "statusLine": {"type":"command","command":"/path/to/statusline.sh","padding":0}
#
# Requires: bash 4+, jq, a Nerd Font in the terminal.

# ${#str} counts BYTES under LC_ALL=C and CHARACTERS under UTF-8. Every Nerd Font
# glyph is 3 bytes, so under C the width budget reads ~2x wide and drops segments
# on a terminal that had room. Claude Code's spawn env is not guaranteed.
# Unconditional: `${LC_ALL:-C.UTF-8}` would keep an inherited LC_ALL=C, which is
# exactly the case this line exists for. It also pins LC_NUMERIC, so printf '%.2f'
# never meets a comma-decimal locale.
export LC_ALL=C.UTF-8

# NOT set -e: (( x += 0 )) returns 1 when the result is zero, which would abort
# the render mid-string.
set -uo pipefail

# Never leave the terminal in a colored state, never exit nonzero (a nonzero exit
# can blank the bar).
trap 'printf "\033[0m"; exit 0' EXIT

# ─────────────────────────────────────────────── config ──
readonly T_HINT=70     # yellow below this ceiling
readonly T_URGENT=85   # red at or above

readonly ESC=$'\033'
readonly SEP=$''          # powerline right-facing separator

# Catppuccin Mocha
readonly C_TEXT="30;30;46"        # #1e1e2e — text on light segments
readonly C_TEXT_LIGHT="205;214;244"
readonly C_BLUE="137;180;250"     # model
readonly C_GREEN="166;227;161"    # context ok
readonly C_YELLOW="249;226;175"   # context hint
readonly C_RED="243;139;168"      # context urgent
readonly C_MAUVE="203;166;247"    # git
readonly C_TEAL="148;226;213"     # cost
readonly C_SAPPHIRE="116;199;236" # rate limits
readonly C_SURFACE="69;71;90"     # lines ± (needs two text colors, so it inverts)

# Every codepoint below was rendered to a PNG and eyeballed — existing in the font's
# cmap does not mean it is the picture you expect. U+F0779 ("plus-minus") is actually
# two overlapping circles, and U+271A / U+2731 (the obvious dirty markers) are tofu
# in CommitMono. Re-check with tools/glyphs.py before swapping any of these.
readonly I_MODEL=$'\U000f06a9'    # nf-md-robot        — verified: robot
readonly I_CTX=$'\U000f035b'      # nf-md-memory       — verified: memory chip
readonly I_GIT=$''          # nf-pl-branch       — verified: branch
readonly I_COST=$'\U000f0114'     # nf-md-cash         — verified: banknote
readonly I_RATE=$'\U000f0954'     # verified: a clock, not a speedometer. Kept — the
                                  # rate limits are time-windowed (5h / 7d), so a
                                  # clock actually reads better than a gauge.
readonly I_LINES=$'±'        # plain ±. The Nerd Font plus-minus is not one.
readonly I_WARN=$''         # nf-fa-warning      — verified: triangle
readonly M_DIRTY=$'*'             # ✚ (U+271A) is tofu in CommitMono.

readonly BLOCK_FULL=$'█'
readonly BLOCK_EMPTY=$'░'

# ─────────────────────────────────────────────── helpers ──

# These all return via the global $R rather than stdout. `x=$(f ...)` forks a
# subshell — ~2ms each, and there are ~19 call sites, which measured as 34ms of the
# 44ms total. Fork-free helpers take the whole script from 44ms to under 15ms.
# Assign $R into a local immediately; it is clobbered by the next call.
R=''

# Every number out of the JSON may be int OR float. `(( 23.5 > 70 ))` is a bash
# SYNTAX ERROR, not a silent zero — it kills the script and blanks the bar. Force
# every value through here before it touches (( )).
num() {
  local v="${1%%.*}"
  v="${v//[!0-9]/}"
  R=${v:-0}
}

fmt_cost() {
  if [[ -z ${1:-} ]]; then R=''; return; fi
  printf -v R '$%.2f' "$1" 2>/dev/null || R='$?'
}

fmt_dur() {
  num "${1:-0}"
  local s=$(( R / 1000 ))
  local h=$(( s / 3600 )) m=$(( (s % 3600) / 60 )) sec=$(( s % 60 ))
  if   (( h > 0 )); then printf -v R '%dh%02dm' "$h" "$m"
  elif (( m > 0 )); then printf -v R '%dm%02ds' "$m" "$sec"
  else                   printf -v R '%ds' "$sec"
  fi
}

bar() { # <pct> <cells>
  local pct=$1 cells=$2 filled i out=''
  filled=$(( pct * cells / 100 ))
  (( filled < 0 ))      && filled=0
  (( filled > cells ))  && filled=$cells
  for (( i = 0; i < cells; i++ )); do
    if (( i < filled )); then out+=$BLOCK_FULL; else out+=$BLOCK_EMPTY; fi
  done
  R=$out
}

# ─────────────────────────────────────────────── parse ──
# ONE jq call. Each jq process costs ~8ms; ten would be ~81ms against an 11ms budget.

# jq reads stdin directly — no `STDIN=$(cat)`, which is a pointless fork.
mapfile -t F < <(jq -r '
  # null -> "" (NOT the string "null", which would render into the bar), and strip
  # control chars so a hostile branch/model name cannot inject a raw escape
  # sequence into the terminal. Use [[:cntrl:]] — the \x00-\x1f range form
  # silently eats alphanumerics.
  def s: if . == null then "" else tostring | gsub("[[:cntrl:]]"; "") end;
  [ (.model.display_name                                     | s),   #  0
    (.context_window.used_percentage                         | s),   #  1
    (.context_window.context_window_size                     | s),   #  2
    (.context_window.current_usage.input_tokens              | s),   #  3
    (.context_window.current_usage.cache_read_input_tokens   | s),   #  4
    (.context_window.current_usage.cache_creation_input_tokens | s), #  5
    (.cost.total_cost_usd                                    | s),   #  6
    (.cost.total_duration_ms                                 | s),   #  7
    (.cost.total_lines_added                                 | s),   #  8
    (.cost.total_lines_removed                               | s),   #  9
    (.rate_limits.five_hour.used_percentage                  | s),   # 10
    (.rate_limits.seven_day.used_percentage                  | s),   # 11
    (.workspace.current_dir // .cwd                          | s),   # 12
    (.workspace.git_worktree                                 | s)    # 13
  ] | .[]' 2>/dev/null)

# Nulls become empty *elements* rather than dropped ones, so indices never shift.
# A short array means jq is missing or stdin was not JSON: bail to plain text.
if (( ${#F[@]} < 14 )); then
  printf 'Claude · ctx ?'
  exit 0
fi

# v2.1.207 sends "Opus 4.8 (1M context)" — 21 chars of width for information the
# context percentage already conveys. Drop the parenthetical.
MODEL=${F[0]%% (*}
COST=${F[6]}   DUR=${F[7]}
LADD=${F[8]}   LDEL=${F[9]}
RL5=${F[10]}   RL7=${F[11]}
CWD=${F[12]}

# Context occupancy. used_percentage is authoritative; do NOT derive this from
# total_input_tokens, which is cumulative across the session and sails past the
# window size on a long run. Occupancy lives in current_usage.
CTX_PCT=${F[1]}
if [[ -z $CTX_PCT ]]; then
  num "${F[2]}"; size=$R
  num "${F[3]}"; used=$R
  num "${F[4]}"; (( used += R ))
  num "${F[5]}"; (( used += R ))
  if (( size > 0 )); then CTX_PCT=$(( used * 100 / size )); else CTX_PCT=0; fi
fi
num "$CTX_PCT"; CTX_PCT=$R
(( CTX_PCT > 100 )) && CTX_PCT=100

# Thresholds are percentages, never raw tokens — context_window_size can be 1000000.
if   (( CTX_PCT >= T_URGENT )); then CTX_BG=$C_RED
elif (( CTX_PCT >= T_HINT ));   then CTX_BG=$C_YELLOW
else                                 CTX_BG=$C_GREEN
fi

# ─────────────────────────────────────────────── git ──
# ONE call. --porcelain=v2 --branch yields branch + ahead/behind + dirty + untracked
# in 15.6ms; rev-parse + status is 27.4ms for less. --no-optional-locks so we never
# contend with the user's own git for .git/index.lock. timeout so a pathological
# repo degrades to "no git segment" instead of hanging the bar.

GIT_BRANCH='' GIT_DIRTY=0 GIT_AHEAD=0 GIT_BEHIND=0

if [[ -n $CWD && -d $CWD ]]; then
  if gitout=$(timeout 1s git -C "$CWD" --no-optional-locks status \
                --porcelain=v2 --branch -unormal 2>/dev/null); then
    while IFS= read -r line; do
      case $line in
        '# branch.head '*) GIT_BRANCH=${line#\# branch.head } ;;
        '# branch.ab '*)
          ab=${line#\# branch.ab }
          num "${ab%% *}"; GIT_AHEAD=$R
          num "${ab##* }"; GIT_BEHIND=$R
          ;;
        '#'*|'') ;;
        *) (( ++GIT_DIRTY )) ;;
      esac
    done <<< "$gitout"
  fi
fi
[[ $GIT_BRANCH == '(detached)' ]] && GIT_BRANCH='detached'

# ─────────────────────────────────────────────── segments ──
# Each segment declares full / short / tiny renderings. Text may contain escapes
# (the lines segment needs two colors), so visible width is stored alongside rather
# than measured off the string.

declare -A SEG_TXT SEG_W SEG_BG SEG_FG
SEG_DISPLAY=()                            # left-to-right
DROP_ORDER=(lines rate cost model git)    # context is never dropped, only shrunk

put() { # <id> <level> <text> [visible_width]
  SEG_TXT["$1:$2"]=$3
  SEG_W["$1:$2"]=${4:-${#3}}
}

seg_get() { # <id> <level> -> REPLY, REPLY_W ; falls back tiny -> short -> full
  local id=$1 k
  for k in "$2" short full; do
    if [[ -n ${SEG_TXT[$id:$k]+set} ]]; then
      REPLY=${SEG_TXT[$id:$k]}
      REPLY_W=${SEG_W[$id:$k]}
      return
    fi
  done
  REPLY='' REPLY_W=0
}

if [[ -n $MODEL ]]; then
  SEG_BG[model]=$C_BLUE SEG_FG[model]=$C_TEXT
  put model full  "$I_MODEL $MODEL"
  put model short "$I_MODEL ${MODEL%% *}"
  put model tiny  "$I_MODEL"
  SEG_DISPLAY+=(model)
fi

SEG_BG[ctx]=$CTX_BG SEG_FG[ctx]=$C_TEXT
bar "$CTX_PCT" 8; put ctx full  "$I_CTX $R ${CTX_PCT}%"
bar "$CTX_PCT" 4; put ctx short "$I_CTX $R ${CTX_PCT}%"
put ctx tiny "${CTX_PCT}%"
SEG_DISPLAY+=(ctx)

if [[ -n $GIT_BRANCH ]]; then
  marks=''
  (( GIT_DIRTY  > 0 )) && marks+=" $M_DIRTY$GIT_DIRTY"
  (( GIT_AHEAD  > 0 )) && marks+=" ↑$GIT_AHEAD"
  (( GIT_BEHIND > 0 )) && marks+=" ↓$GIT_BEHIND"

  # Truncate the branch BEFORE it enters the budget — one 45-char branch name
  # would otherwise force every other segment to be dropped.
  short_b=$GIT_BRANCH
  (( ${#short_b} > 14 )) && short_b="${short_b:0:13}…"
  dirty_mark=''
  (( GIT_DIRTY > 0 )) && dirty_mark=$M_DIRTY

  SEG_BG[git]=$C_MAUVE SEG_FG[git]=$C_TEXT
  put git full  "$I_GIT $GIT_BRANCH$marks"
  put git short "$I_GIT $short_b$dirty_mark"
  put git tiny  "$I_GIT"
  SEG_DISPLAY+=(git)
fi

if [[ -n $COST ]]; then
  fmt_cost "$COST"; cost_s=$R
  fmt_dur  "$DUR";  dur_s=$R
  SEG_BG[cost]=$C_TEAL SEG_FG[cost]=$C_TEXT
  put cost full  "$I_COST $cost_s · $dur_s"
  put cost short "$I_COST $cost_s"
  SEG_DISPLAY+=(cost)
fi

# rate_limits may be absent entirely (some auth types) — drop the segment silently.
# Each window can also be absent on its own: v2.1.335 sent seven_day with no
# five_hour. Show only the windows that arrived — num "" is 0, and "5h 0%" for a
# window nobody reported is a lie, not a default.
if [[ -n $RL5 || -n $RL7 ]]; then
  SEG_BG[rate]=$C_SAPPHIRE SEG_FG[rate]=$C_TEXT
  if [[ -n $RL5 && -n $RL7 ]]; then
    num "$RL5"; r5=$R
    num "$RL7"; r7=$R
    put rate full  "$I_RATE 5h $r5% · 7d $r7%"
    put rate short "$I_RATE $r5/$r7%"
  elif [[ -n $RL5 ]]; then
    num "$RL5"; put rate full "$I_RATE 5h $R%"   # short falls back to full
  else
    num "$RL7"; put rate full "$I_RATE 7d $R%"
  fi
  SEG_DISPLAY+=(rate)
fi

if [[ -n $LADD || -n $LDEL ]]; then
  num "$LADD"; a=$R
  num "$LDEL"; d=$R
  plain="$I_LINES +$a -$d"
  colored="$I_LINES ${ESC}[38;2;${C_GREEN}m+${a}${ESC}[38;2;${C_TEXT_LIGHT}m ${ESC}[38;2;${C_RED}m-${d}"
  SEG_BG[lines]=$C_SURFACE SEG_FG[lines]=$C_TEXT_LIGHT
  put lines full  "$colored" "${#plain}"
  put lines short "$colored" "${#plain}"
  SEG_DISPLAY+=(lines)
fi

# ─────────────────────────────────────────────── fit ──
# Greedy fit against MEASURED content, not a breakpoint ladder: segment widths are
# variable (a long branch blows a budget `main` fits in). Two passes — measure, then
# emit — so a partial bar is never written to the terminal.

BUDGET=$(( ${COLUMNS:-80} - 2 ))
(( BUDGET < 12 )) && BUDGET=12

KEEP=("${SEG_DISPLAY[@]}")
LEVEL=full
TOTAL=0

measure() { # <level> -> TOTAL
  local id n=0
  TOTAL=0
  for id in ${KEEP[@]+"${KEEP[@]}"}; do
    seg_get "$id" "$1"
    (( TOTAL += REPLY_W + 2 ))   # +2 for the segment's pad spaces
    (( ++n ))
  done
  (( n > 0 )) && (( TOTAL += n ))  # n-1 separators + 1 terminating arrow
  return 0
}

drop_seg() {
  local id=$1 x keep=()
  for x in ${KEEP[@]+"${KEEP[@]}"}; do
    [[ $x == "$id" ]] || keep+=("$x")
  done
  KEEP=(${keep[@]+"${keep[@]}"})
}

fit() {
  measure full  ; (( TOTAL <= BUDGET )) && { LEVEL=full;  return; }
  LEVEL=short
  measure short ; (( TOTAL <= BUDGET )) && return

  local id
  for id in "${DROP_ORDER[@]}"; do
    drop_seg "$id"
    measure short ; (( TOTAL <= BUDGET )) && return
  done

  LEVEL=tiny   # context-only; accept overflow rather than emit nothing
  return 0
}
fit

# ─────────────────────────────────────────────── render ──
# Build into $OUT, emit exactly once. If the script dies mid-build, nothing is
# written — an empty bar is ugly, half an escape sequence corrupts the terminal.

OUT='' VIS=0 PREV_BG=''

pl_seg() { # <bg> <fg> <text> [visible_width]
  local bg=$1 fg=$2 txt=$3 w=${4:-}
  [[ -n $w ]] || w=${#txt}
  if [[ -n $PREV_BG ]]; then
    # The separator is drawn fg=<segment being left>, bg=<segment being entered>.
    # That is what makes it read as a solid arrow rather than a floating triangle.
    OUT+="${ESC}[38;2;${PREV_BG}m${ESC}[48;2;${bg}m${SEP}"
    (( ++VIS ))
  fi
  OUT+="${ESC}[48;2;${bg}m${ESC}[38;2;${fg}m ${txt} "
  (( VIS += w + 2 ))
  PREV_BG=$bg
}

pl_end() {
  [[ -n $PREV_BG ]] || return 0
  # Reset bg FIRST so the final arrow fades into the terminal background rather
  # than onto a stale color block.
  OUT+="${ESC}[0m${ESC}[38;2;${PREV_BG}m${SEP}${ESC}[0m"
  (( ++VIS ))
  PREV_BG=''
}

for id in ${KEEP[@]+"${KEEP[@]}"}; do
  seg_get "$id" "$LEVEL"
  pl_seg "${SEG_BG[$id]}" "${SEG_FG[$id]}" "$REPLY" "$REPLY_W"
done
pl_end

# ─────────────────────────────────────────────── warning line ──
# Silent below T_HINT — print nothing at all, not even a newline (a trailing \n
# would eat a terminal row for an empty warning).

LINE2=''
if (( CTX_PCT >= T_URGENT )); then
  if (( BUDGET < 30 )); then
    msg="$I_WARN ${CTX_PCT}% /compact"
  else
    msg="$I_WARN CONTEXT ${CTX_PCT}% — /compact NOW"
  fi
  pad=$(( BUDGET - ${#msg} ))
  (( pad < 0 )) && pad=0
  printf -v padding '%*s' "$pad" ''
  LINE2="${ESC}[48;2;${C_RED}m${ESC}[38;2;${C_TEXT}m${msg}${padding}${ESC}[0m"
elif (( CTX_PCT >= T_HINT )); then
  if (( BUDGET < 30 )); then
    msg="$I_WARN ${CTX_PCT}% /compact soon"
  else
    msg="$I_WARN context ${CTX_PCT}% — /compact soon"
  fi
  LINE2="${ESC}[38;2;${C_YELLOW}m${msg}${ESC}[0m"
fi

if [[ -n $LINE2 ]]; then
  printf '%s\n%s' "$OUT" "$LINE2"
else
  printf '%s' "$OUT"
fi
