#!/usr/bin/env bash
# vim.pack helpers for the nvim-upgrade skill. Never edits the config files;
# only the plugin checkouts and the lockfile that vim.pack itself manages.
#
# Usage:
#   pack.sh snapshot [label]   back up init.lua, lua/, after/ and the lockfile; prints the backup dir
#   pack.sh preview            fetch and list plugins whose target revision differs from the current one
#   pack.sh apply              update every plugin to its spec's latest target (no confirmation buffer)
#   pack.sh rollback <dir>     restore a snapshot (config files + lockfile) and check plugins out at its revisions
#   pack.sh ts-preview         list treesitter parsers whose build differs from nvim-treesitter's pinned revision
#   pack.sh ts-apply           rebuild those parsers (also run by `apply` and `rollback`)
#   pack.sh mason-preview      list installed Mason packages (language servers) with a newer version
#   pack.sh mason-apply [pkg@version ...]
#                              update every outdated Mason package, or install exactly the given versions
#                              (rollback: versions recorded in a snapshot's mason-versions.txt)
#
# The changelog of every applied update is appended by vim.pack to
# $(stdpath state)/logs/nvim-pack.log (0.13+; stdpath("log") before that).

set -euo pipefail

NVIM="${NVIM:-nvim}" # Neovim binary (default: nvim on PATH)
# The skill lives in <config>/.claude/skills/nvim-upgrade/scripts/.
CONFIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
BACKUP_ROOT="${XDG_STATE_HOME:-$HOME/.local/state}/nvim-upgrade/backups"

# Prints "<package> <installed> <latest>" for every installed Mason package.
mason_versions() {
  (cd "$CONFIG_DIR" && timeout 300 "$NVIM" --headless -c 'lua
    local r = require("mason-registry")
    r.refresh()
    local out = {}
    for _, p in ipairs(r.get_installed_packages()) do
      local ok, latest = pcall(p.get_latest_version, p)
      table.insert(out, ("%s %s %s"):format(p.name, tostring(p:get_installed_version()), ok and latest or "?"))
    end
    table.sort(out)
    io.stdout:write(table.concat(out, "\n") .. "\n")' -c 'qa!')
}

# Installs "<package>@<version>" specs (or "<package>" for latest) and waits for all of them.
mason_install() {
  local specs
  specs="$(printf '"%s",' "$@")"
  (cd "$CONFIG_DIR" && timeout 1800 "$NVIM" --headless -c "lua
    local r = require('mason-registry')
    r.refresh()
    local pending = {}
    for _, spec in ipairs({ ${specs%,} }) do
      local name, version = spec:match('^([^@]+)@?(.*)$')
      local pkg = r.get_package(name)
      pending[name] = true
      pkg:install({ version = version ~= '' and version or nil }, function(ok, err)
        io.stdout:write(('%s: %s\\n'):format(spec, ok and 'ok' or ('FAILED ' .. tostring(err))))
        pending[name] = nil
      end)
    end
    vim.wait(1700000, function() return next(pending) == nil end, 500)" -c 'qa!')
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Runs an action of ts.lua (versions | preview | apply) in a headless Neovim.
ts_run() {
  (cd "$CONFIG_DIR" && timeout 1800 "$NVIM" --headless \
    --cmd "let g:nvim_upgrade_ts_action='$1'" -c "luafile $SCRIPT_DIR/ts.lua" -c 'qa!' 2>&1)
}

cmd="${1:-}"
case "$cmd" in
  snapshot)
    dir="$BACKUP_ROOT/$(date +%Y%m%d-%H%M%S)${2:+-$2}"
    mkdir -p "$dir"
    (cd "$CONFIG_DIR" && cp -a init.lua lua after nvim-pack-lock.json "$dir"/)
    "$NVIM" --version | head -1 >"$dir/nvim-version"
    mason_versions >"$dir/mason-versions.txt"
    ts_run versions >"$dir/parser-versions.txt"
    echo "$dir"
    ;;
  preview)
    cd "$CONFIG_DIR"
    timeout 600 "$NVIM" --headless -c 'lua
      local rows = {}
      for _, p in ipairs(vim.pack.get(nil, { offline = false })) do
        if p.rev_to and p.rev_to ~= p.rev then
          local v = p.spec.version and (" [" .. tostring(p.spec.version) .. "]") or ""
          table.insert(rows, ("%s%s %s -> %s"):format(p.spec.name, v, p.rev:sub(1, 7), p.rev_to:sub(1, 7)))
        end
      end
      table.sort(rows)
      io.stdout:write((#rows == 0 and "All plugins are at their latest target." or table.concat(rows, "\n")) .. "\n")' \
      -c 'qa!'
    ;;
  apply)
    cd "$CONFIG_DIR"
    log_dir="$("$NVIM" --headless --clean -c 'lua io.stdout:write(vim.fs.joinpath(vim.fn.stdpath("state"), "logs"))' -c 'qa!' 2>/dev/null)"
    before=$(wc -l <"$log_dir/nvim-pack.log" 2>/dev/null || echo 0)
    # force=true is synchronous: it returns once every plugin is checked out.
    timeout 900 "$NVIM" --headless -c 'lua vim.pack.update(nil, { force = true })' -c 'qa!'
    echo
    echo "== changelog of this update (breaking changes are usually marked with '!:'):"
    tail -n +"$((before + 1))" "$log_dir/nvim-pack.log" 2>/dev/null || echo "(no nvim-pack.log found in $log_dir)"
    # The PackChanged hook in pack-config.lua starts the parser update but does
    # not wait for it; make sure every parser matches the new pins.
    echo
    echo "== treesitter parsers"
    ts_run preview
    ts_run apply
    ;;
  ts-preview)
    ts_run preview
    ;;
  ts-apply)
    ts_run apply
    ;;
  rollback)
    dir="${2:?usage: pack.sh rollback <snapshot dir>}"
    [[ -f "$dir/nvim-pack-lock.json" ]] || { echo "not a snapshot: $dir" >&2; exit 1; }
    (cd "$CONFIG_DIR" && rm -rf lua after && cp -a "$dir"/init.lua "$dir"/lua "$dir"/after "$dir"/nvim-pack-lock.json .)
    timeout 900 "$NVIM" --headless -c 'lua vim.pack.update(nil, { force = true, target = "lockfile" })' -c 'qa!'
    # Parsers follow the restored nvim-treesitter's pins.
    ts_run apply
    echo "Restored $dir (Mason versions to reinstall, if needed: $dir/mason-versions.txt)"
    ;;
  mason-preview)
    mason_versions | awk '$2 != $3 { print $1 " " $2 " -> " $3 }' | { grep . || echo "All Mason packages are up to date."; }
    ;;
  mason-apply)
    shift
    if (($# == 0)); then
      mapfile -t outdated < <(mason_versions | awk '$2 != $3 && $3 != "?" { print $1 }')
      ((${#outdated[@]} == 0)) && { echo "All Mason packages are up to date."; exit 0; }
      mason_install "${outdated[@]}"
    else
      mason_install "$@"
    fi
    ;;
  *)
    sed -n '2,18p' "$0"
    exit 2
    ;;
esac
