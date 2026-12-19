#!/usr/bin/env bash
#
# statusline.sh test harness.
#
#   ./test.sh          render every fixture in color at a few widths — LOOK at it
#   ./test.sh --raw    same, through `cat -A`, to catch unbalanced escape sequences
#   ./test.sh --check  automated gate; exits nonzero on failure
#
# The git segment comes from a real `git status` call, not from the fixture JSON, so
# we stand up scratch repos and rewrite each fixture's cwd to point at one. That way
# the porcelain-v2 parsing is actually exercised instead of mocked.

set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

# The width check below uses `wc -m`, which counts bytes under LC_ALL=C — pin the
# harness's own locale so it can't misreport. (statusline.sh pins its own; check 9
# feeds it LC_ALL=C on purpose.)
export LC_ALL=C.UTF-8

MODE=${1:-render}
SL=./statusline.sh
WIDTHS=(200 120 100 80 60 40)
[[ $MODE == render || $MODE == --raw ]] && WIDTHS=(120 80 50)

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# ─────────────────────────────────────────── scratch repos ──
mkrepo() { # <path> <branch> <dirty?>
  local d=$1 branch=$2 dirty=$3
  mkdir -p "$d"
  git -C "$d" init -q -b "$branch" 2>/dev/null
  git -C "$d" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
  if [[ $dirty == dirty ]]; then
    echo change > "$d/tracked.txt"
    git -C "$d" add tracked.txt
    git -C "$d" -c user.email=t@t -c user.name=t commit -q -m add
    echo modified > "$d/tracked.txt"   # unstaged change
    echo new      > "$d/untracked.txt" # untracked
  fi
}

REPO_MAIN="$TMP/main"
REPO_LONG="$TMP/long"
mkrepo "$REPO_MAIN" main dirty
mkrepo "$REPO_LONG" feature/PROJ-1234-refactor-the-entire-world dirty

# Where each fixture's cwd should point.
repo_for() {
  case $1 in
    no-git)      printf '/tmp' ;;
    long-branch) printf '%s' "$REPO_LONG" ;;
    *)           printf '%s' "$REPO_MAIN" ;;
  esac
}

# Rewrite cwd/workspace.current_dir into a temp copy. Non-JSON fixtures pass through.
prep() { # <fixture> -> path to prepared stdin
  local f=$1 name out
  name=$(basename "$f"); name=${name%.*}
  out="$TMP/$name.in"
  if [[ $f == *.json ]]; then
    jq --arg d "$(repo_for "$name")" \
       '.cwd = $d | if .workspace then .workspace.current_dir = $d else . end' \
       "$f" > "$out" 2>/dev/null || cp "$f" "$out"
  else
    cp "$f" "$out"
  fi
  printf '%s' "$out"
}

strip_ansi() { sed -E $'s/\033\\[[0-9;]*[A-Za-z]//g'; }

FIXTURES=(fixtures/*.json fixtures/*.txt)

# ─────────────────────────────────────────── render / raw ──
if [[ $MODE == render || $MODE == --raw ]]; then
  for f in "${FIXTURES[@]}"; do
    name=$(basename "$f")
    for w in "${WIDTHS[@]}"; do
      printf '\033[2m── %-24s cols=%-4s ──\033[0m\n' "$name" "$w"
      if [[ $MODE == --raw ]]; then
        COLUMNS=$w $SL < "$(prep "$f")" | cat -A
      else
        COLUMNS=$w $SL < "$(prep "$f")"
      fi
      printf '\n\n'
    done
  done
  exit 0
fi

# ─────────────────────────────────────────── check ──
PASS=0 FAIL=0
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; (( ++FAIL )); }
pass() { (( ++PASS )); }

rm -f /tmp/PWNED

for f in "${FIXTURES[@]}"; do
  name=$(basename "$f"); name=${name%.*}
  in=$(prep "$f")

  for w in "${WIDTHS[@]}"; do
    out=$(COLUMNS=$w $SL < "$in"); rc=$?

    # 1. Never exit nonzero — a nonzero statusLine exit can blank the bar.
    (( rc == 0 )) && pass || fail "$name @ $w: exit $rc"

    # 2. Never overflow the terminal. This is THE regression the width math exists
    #    to prevent, and the one a locale bug would silently reintroduce.
    while IFS= read -r line; do
      [[ -n $line ]] || continue
      vis=$(printf '%s' "$line" | strip_ansi | wc -m)
      if (( vis > w )); then
        fail "$name @ $w: visible width $vis > $w"
      else
        pass
      fi
    done <<< "$out"

    # 3. Never leave the terminal colored.
    if [[ -n $out ]]; then
      [[ $out == *$'\033[0m' ]] && pass || fail "$name @ $w: no trailing reset"
    fi

    # 4. No raw control chars survive into the output. statusline.sh strips them in
    #    jq; if that regresses, a hostile branch name owns the terminal.
    bare=$(printf '%s' "$out" | strip_ansi)
    if [[ $bare == *$'\033'* || $bare == *$'\007'* ]]; then
      fail "$name @ $w: raw control char leaked through"
    else
      pass
    fi

    # 5. jq null must become "", never the literal string "null".
    if [[ $bare == *null* ]]; then
      fail "$name @ $w: rendered the string 'null'"
    else
      pass
    fi
  done
done

# 6. The 1M regression guard. A hardcoded 200k threshold would leave a 73%-full
#    1M window silently un-warned.
out=$(COLUMNS=120 $SL < "$(prep fixtures/ctx-1m.json)" | strip_ansi)
if [[ $out == *'/compact soon'* ]]; then pass
else fail "ctx-1m: expected the yellow hint line, got: $out"; fi

# ...and the tiers on either side of it.
out=$(COLUMNS=120 $SL < "$(prep fixtures/typical.json)" | strip_ansi)
[[ $out != *compact* ]] && pass || fail "typical (31%): should be silent, got a warning"

out=$(COLUMNS=120 $SL < "$(prep fixtures/ctx-urgent.json)" | strip_ansi)
[[ $out == *'/compact NOW'* ]] && pass || fail "ctx-urgent (91%): expected the red line"

# 7. Command injection via a JSON string field.
[[ ! -e /tmp/PWNED ]] && pass || { fail "hostile: command injection — /tmp/PWNED created"; rm -f /tmp/PWNED; }

# 8. Perf budget. ~23ms baseline: bash startup + one jq (5ms) + one git (5ms), the
#    rest irreducible fork overhead. The regression this guards is a $(...) call site
#    creeping back into a helper — each one forks a subshell at ~2ms, and 19 of them
#    once put this at 44ms. Ceiling is deliberately close to the baseline.
in=$(prep fixtures/typical.json)
start=$(date +%s%N)
for _ in {1..20}; do COLUMNS=120 $SL < "$in" > /dev/null; done
ms=$(( ( $(date +%s%N) - start ) / 20000000 ))
if (( ms <= 35 )); then
  pass; printf '  \033[2mperf: %sms/render\033[0m\n' "$ms"
else
  fail "perf: ${ms}ms/render — baseline is ~23ms. A new \$(...) fork, or a second jq?"
fi

# 9. An inherited LC_ALL=C must not change a single byte of output. Under C, $'\U…'
#    glyphs come out as literal "\U000F06A9" and ${#} counts bytes, so segments get
#    dropped on a terminal with room. `${LC_ALL:-C.UTF-8}` once let this through.
in=$(prep fixtures/real-v2.1.207.json)
for w in 120 60; do
  a=$(LC_ALL=C.UTF-8 COLUMNS=$w $SL < "$in")
  b=$(LC_ALL=C       COLUMNS=$w $SL < "$in")
  [[ $a == "$b" ]] && pass || fail "LC_ALL=C @ $w: output differs from C.UTF-8 — locale pin broken"
done

# 10. A missing rate-limit window is absent, not 0%. v2.1.335 sent seven_day only;
#     num "" -> 0 once rendered it as "5h 0%".
out=$(COLUMNS=120 $SL < "$(prep fixtures/real-v2.1.335.json)" | strip_ansi)
if [[ $out == *'7d 38%'* && $out != *5h* ]]; then pass
else fail "real-v2.1.335 (seven_day only): expected '7d 38%' and no 5h, got: $out"; fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
(( FAIL == 0 )) || exit 1
