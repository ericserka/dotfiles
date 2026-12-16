#!/usr/bin/env bash
# Health check for the Neovim config: headless startup, a real TUI session
# driven by probe.lua, and :checkhealth. Compares the result with the last
# accepted baseline and exits non-zero on any failure or regression.
#
# Usage:
#   check.sh                 run the check and print a summary
#   check.sh --save-baseline run the check and, if it passes, accept it as the new baseline
#
# Env:
#   NVIM                   Neovim binary to test (default: nvim on PATH), e.g. a release not yet made the default
#   NVIM_UPGRADE_LSP_WAIT  seconds to wait for LSP clients per sample file (default 20)
#   NVIM_UPGRADE_STATE     state dir (default ${XDG_STATE_HOME:-$HOME/.local/state}/nvim-upgrade)

set -uo pipefail

export NVIM="${NVIM:-nvim}" # pack.sh, called below, uses the same binary
SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="${NVIM_UPGRADE_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/nvim-upgrade}"
RUN_DIR="$STATE_DIR/runs/$(date +%Y%m%d-%H%M%S)"
BASELINE="$STATE_DIR/baseline"
SAVE_BASELINE=0
[[ "${1:-}" == "--save-baseline" ]] && SAVE_BASELINE=1

mkdir -p "$RUN_DIR"
failures=0
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }

# Noise that only exists because the check runs in a pty/headless, not a real terminal.
NOISE_RE='E1568: Terminal did not respond|Graphics protocol: not supported by this terminal|^$'
# Accepted, environment-specific problems (one ERE per line, '#' comments),
# e.g. a language server whose runtime is not installed on this machine.
KNOWN_FILE="$STATE_DIR/known-issues.txt"
touch "$KNOWN_FILE"
# Drops noise and known issues from stdin.
filter_known() {
  local known
  known="$(grep -Ev '^\s*(#|$)' "$KNOWN_FILE" | paste -sd'|')"
  if [[ -n "$known" ]]; then grep -Ev "$NOISE_RE" | grep -Ev "$known"; else grep -Ev "$NOISE_RE"; fi
}

echo "== Neovim: $("$NVIM" --version | head -1)"
echo "== Run dir: $RUN_DIR"

# 1. Headless startup: the config must load without a single message on stderr.
echo "== 1/3 headless startup"
timeout 60 "$NVIM" --headless -c 'qa!' >"$RUN_DIR/headless.log" 2>&1
if grep -Evq "$NOISE_RE" "$RUN_DIR/headless.log"; then
  fail "headless startup printed output (see headless.log):"
  sed 's/^/    /' "$RUN_DIR/headless.log" | head -30
fi

# 2. TUI session under a pseudo-terminal, driven by probe.lua.
echo "== 2/3 TUI probe (sample files, LSP, plugin commands)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cp -r "$SKILL_DIR/samples/." "$WORK/"
git -C "$WORK" init -q # root marker for language servers
REPORT="$RUN_DIR/probe.json"
lsp_wait="${NVIM_UPGRADE_LSP_WAIT:-20}"
nvim_cmd="cd '$WORK' && stty cols 200 rows 50 && '$NVIM' \
  --cmd \"let g:nvim_upgrade_report='$REPORT'\" \
  --cmd \"let g:nvim_upgrade_samples='$WORK'\" \
  --cmd \"let g:nvim_upgrade_lsp_wait=$lsp_wait\" \
  -S '$SKILL_DIR/scripts/probe.lua'"
timeout 900 script -qec "$nvim_cmd" /dev/null </dev/null >/dev/null 2>&1
if [[ ! -s "$REPORT" ]]; then
  fail "TUI probe produced no report (Neovim crashed, hung, or errored before VimEnter)"
else
  # Errors the probe caught (WARN/ERROR notifications, crashed probes) plus
  # error-looking lines in :messages, minus noise and known issues.
  {
    jq -r '.errors[] | "[\(.where)] \(.error)"' "$REPORT"
    jq -r '.messages[]' "$REPORT" | grep -E 'E[0-9]+:|[Ee]rror|traceback|deprecated'
  } | filter_known | sort -u >"$RUN_DIR/runtime-errors.log"
  if [[ -s "$RUN_DIR/runtime-errors.log" ]]; then
    fail "runtime errors/deprecations (runtime-errors.log):"
    sed 's/^/    /' "$RUN_DIR/runtime-errors.log" | head -30
  fi
  bad_cmds="$(jq -r '.commands | to_entries[] | select(.value != "ok") | "\(.key): \(.value)"' "$REPORT")"
  [[ -n "$bad_cmds" ]] && { fail "plugin commands failed:"; echo "$bad_cmds" | sed 's/^/    /'; }
  inactive="$(jq -r '.plugins | to_entries[] | select(.value.active | not) | .key' "$REPORT")"
  [[ -n "$inactive" ]] && { fail "inactive plugins:"; echo "$inactive" | sed 's/^/    /'; }
  echo "-- sample files (filetype | treesitter | lsp):"
  jq -r '.files | to_entries[] | "    \(.key): \(.value.filetype) | ts=\(.value.treesitter) | \(.value.lsp | join(","))"' "$REPORT"
fi

# 3. :checkhealth, every provider. ERROR lines fail; WARNING lines are listed.
echo "== 3/3 :checkhealth"
# :checkhealth runs asynchronously (0.13+) and sets 'nomodifiable' on its
# buffer once every check has written its output.
timeout 300 "$NVIM" --headless -c 'checkhealth' \
  -c 'lua vim.wait(280000, function() return not vim.bo.modifiable end, 200)' \
  -c "lua vim.fn.writefile(vim.api.nvim_buf_get_lines(0, 0, -1, false), '$RUN_DIR/checkhealth.txt')" \
  -c 'qa!' >/dev/null 2>&1
[[ -s "$RUN_DIR/checkhealth.txt" ]] || fail ":checkhealth produced no output"
grep -nE '^\s*- (ERROR|❌)' "$RUN_DIR/checkhealth.txt" 2>/dev/null | filter_known >"$RUN_DIR/health-errors.log"
grep -nE '^\s*- (WARNING|⚠️)' "$RUN_DIR/checkhealth.txt" 2>/dev/null | filter_known >"$RUN_DIR/health-warnings.log"
# Deprecated API calls, with the files that make them (the vim.deprecated section).
awk '/^vim.deprecated:/{on=1;next} on&&/^[a-zA-Z_.-]+:/{on=0} on' "$RUN_DIR/checkhealth.txt" \
  | grep -oE 'WARNING .*|[^ ]+/(site/pack/core/opt/[^/]+|\.config/nvim)/' | sed -E 's#.*/opt/([^/]+)/#    plugin: \1#; s#.*/\.config/nvim/#    your config#' \
  | awk '/WARNING/{delete seen; print; next} $0 !~ /your config/ && !seen[$0]++' >"$RUN_DIR/deprecations.log"
if grep -q WARNING "$RUN_DIR/deprecations.log"; then
  echo "WARN: deprecated API usage (deprecations.log); not breaking yet, fix or bump the plugin:"
  sed 's/^/    /' "$RUN_DIR/deprecations.log" | head -40
fi
echo "    $(wc -l <"$RUN_DIR/health-errors.log") errors, $(wc -l <"$RUN_DIR/health-warnings.log") warnings (checkhealth.txt)"

# Every treesitter parser must be built from the revision nvim-treesitter pins.
outdated_parsers="$("$SKILL_DIR/scripts/pack.sh" ts-preview 2>&1)"
if ! grep -q "All treesitter parsers match" <<<"$outdated_parsers"; then
  fail "treesitter parsers out of date with nvim-treesitter's pins (run pack.sh ts-apply):"
  echo "$outdated_parsers" | sed 's/^/    /'
fi

# 4. Regressions against the accepted baseline.
if [[ -d "$BASELINE" && -s "$REPORT" ]]; then
  echo "== regressions vs baseline ($(cat "$BASELINE/nvim-version" 2>/dev/null))"
  # A sample file that lost treesitter or an LSP client it had before.
  regressions="$(jq -rn --slurpfile old "$BASELINE/probe.json" --slurpfile new "$REPORT" '
    $old[0].files | to_entries[] | . as $o |
    ($new[0].files[$o.key] // {treesitter:false, lsp:[]}) as $n |
    ( (if $o.value.treesitter and ($n.treesitter | not) then "\($o.key): lost treesitter" else empty end),
      ($o.value.lsp - $n.lsp | .[] | "\($o.key): lost LSP client \(.)") )')"
  [[ -n "$regressions" ]] && { fail "regressions:"; echo "$regressions" | sed 's/^/    /'; }
  # checkhealth errors that are new (compared without line numbers).
  new_health="$(comm -13 <(cut -d: -f2- "$BASELINE/health-errors.log" | sort -u) <(cut -d: -f2- "$RUN_DIR/health-errors.log" | sort -u))"
  [[ -n "$new_health" ]] && { fail "new :checkhealth errors:"; echo "$new_health" | sed 's/^/    /'; }
  new_warn="$(comm -13 <(cut -d: -f2- "$BASELINE/health-warnings.log" | sort -u) <(cut -d: -f2- "$RUN_DIR/health-warnings.log" | sort -u))"
  [[ -n "$new_warn" ]] && { echo "WARN: new :checkhealth warnings (review, not a failure):"; echo "$new_warn" | sed 's/^/    /'; }
else
  echo "== no baseline yet: absolute checks only"
  if [[ -s "$RUN_DIR/health-errors.log" ]]; then
    echo "WARN: :checkhealth errors (no baseline to tell which are new):"
    sed 's/^/    /' "$RUN_DIR/health-errors.log" | head -30
  fi
fi

echo
if ((failures > 0)); then
  echo "RESULT: FAIL ($failures problem(s)); artifacts in $RUN_DIR"
  exit 1
fi
echo "RESULT: PASS; artifacts in $RUN_DIR"
if ((SAVE_BASELINE)); then
  rm -rf "$BASELINE" && mkdir -p "$BASELINE"
  cp "$REPORT" "$RUN_DIR/health-errors.log" "$RUN_DIR/health-warnings.log" "$BASELINE/"
  "$NVIM" --version | head -1 >"$BASELINE/nvim-version"
  echo "Baseline saved to $BASELINE"
fi
