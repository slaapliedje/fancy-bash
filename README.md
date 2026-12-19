# fancy-bash

A Claude Code `statusLine`: powerline bar + a tiered context-compaction warning.

![the status bar at each context tier, and on a narrow terminal](docs/screenshot.png)

The warning line is silent below 70%, yellow to 85%, and above that inverts to a
full-width red bar. The context segment shifts green → yellow → red on the same
thresholds, so the bar and the warning never disagree.

Renders in 13–20ms against Claude Code's 300ms debounce.

## Install

Needs **bash 4+**, **jq**, and a **Nerd Font** set as your terminal font — without one
the icons and powerline arrows are tofu.

```sh
git clone https://github.com/slaapliedje/fancy-bash ~/dev/fancy-bash
cd ~/dev/fancy-bash && ./install.sh
```

`install.sh` merges a `statusLine` key into `~/.claude/settings.json` (backing it up
first, and leaving your other settings alone), pointing at wherever you cloned:

```json
"statusLine": {
  "type": "command",
  "command": "/abs/path/to/fancy-bash/statusline.sh",
  "padding": 0
}
```

The absolute path is why this needs a script rather than a committed config file — it
differs on every machine. `padding: 0` lets the powerline arrow bleed to the terminal
edge. No `refreshInterval`: the bar re-renders on each assistant message anyway, and
polling would just re-run `git` for a bar that hasn't changed.

`./install.sh --print` shows the JSON without touching anything; `--uninstall` removes
the key.

## Testing

```sh
./test.sh          # render every fixture in color at several widths — LOOK at it
./test.sh --raw    # same, through `cat -A`, to catch unbalanced escape sequences
./test.sh --check  # automated gate: 482 assertions, exits nonzero on failure
```

The git segment comes from a real `git status` call rather than the fixture JSON, so
the harness stands up scratch repos and rewrites each fixture's `cwd` to point at one.
That exercises the actual porcelain-v2 parsing instead of mocking it.

`fixtures/real-v2.1.207.json` and `fixtures/real-v2.1.335.json` are genuine captured
blobs (IDs and paths redacted). Prefer them over the hand-written fixtures when checking
a schema assumption — and capture a fresh one when Claude Code has moved on a lot.

The README screenshot is generated, not cropped from a terminal — `tools/screenshot.py`
runs the real script, parses the ANSI it emits, and draws it with the Nerd Font. Rerun
it after changing colors, glyphs, or the drop order, or the picture starts advertising a
bar the code no longer produces:

```sh
python3 tools/screenshot.py
```

## Things that will bite you

Each of these was hit for real while building this. They are all load-bearing.

**Locale breaks the width math, invisibly.** `${#str}` counts *bytes* under `LC_ALL=C`
and *characters* under UTF-8. Every Nerd Font glyph is 3 bytes, so under `C` the width
budget reads roughly double and segments get dropped on a terminal that had plenty of
room. Claude Code's spawn environment makes no promises, so `statusline.sh` exports
`LC_ALL=C.UTF-8` on line one — unconditionally, because an inherited `LC_ALL=C` is
the very case it guards against. Don't remove it, and don't soften it to
`${LC_ALL:-C.UTF-8}`.

**A float in `(( ))` is a syntax error, not a zero.** `(( 23.5 > 70 ))` *kills the
script* and blanks the bar. `cost.total_cost_usd` arrives as `5.332732799999999`, and
the rate-limit percentages can be fractional. Every number out of the JSON goes through
`num()` before it touches arithmetic.

**Never hardcode 200k.** The captured blob has `context_window_size: 1000000`. A
threshold expressed in raw tokens would leave a 73%-full 1M window silently un-warned.
Everything keys off `used_percentage`. `fixtures/ctx-1m.json` guards this forever.

Related: do **not** compute occupancy from `total_input_tokens` — it's cumulative across
the session and sails past the window size on a long run. Occupancy is `current_usage`.

**A glyph existing in the font is not the glyph you think it is.** Nerd Font Material
Design codepoints shift between versions. `U+F0779` ("plus-minus") is really two
overlapping circles; `U+271A` and `U+2731`, the obvious dirty markers, are tofu in
CommitMono. `fc-list :charset=` only tells you a codepoint is *present*. Render it and
look:

```sh
python3 tools/glyphs.py f06a9 f035b 00b1 271a && xdg-open /tmp/glyphs.png
```

**`$(...)` in a helper costs ~2ms.** Nineteen call sites once put this script at 44ms.
The helpers (`num`, `bar`, `fmt_cost`, `fmt_dur`) return via the global `$R` and use
`printf -v` precisely to avoid forking. The perf assertion in `test.sh` exists to catch
a `$(...)` creeping back in.

**Don't `set -e`.** `(( x += 0 ))` returns 1 when the result is zero, which would abort
the render mid-string. The script uses `set -uo pipefail` and a `trap` that always
resets color and exits 0 — a nonzero exit can blank the bar.

## Notes

- The bar builds entirely into `$OUT` and emits once. Dying mid-build yields an empty
  bar (ugly); emitting half an escape sequence corrupts the terminal (bad).
- String fields are stripped of control characters in `jq` (`gsub("[[:cntrl:]]";"")`),
  so a hostile branch name can't inject escapes. Use the POSIX class — the tempting
  `\x00-\x1f` range form silently eats alphanumerics.
- `rate_limits` can be missing entirely, *or* missing one window: v2.1.335 sent
  `seven_day` with no `five_hour`. The segment shows only the windows that arrived —
  an absent window is not `0%`.
- `model.display_name` is `"Opus 4.8 (1M context)"`; the parenthetical is stripped, as
  the context percentage already conveys it.
- Width degradation is a greedy fit against *measured* content, not a breakpoint ladder:
  segment widths vary (a long branch name blows a budget `main` fits in). Drop order is
  lines → rate → cost → model → git. **Context is never dropped**, only shrunk — it's the
  reason the bar exists.
