---
name: nvim-upgrade
description: Keep this Neovim config (vim.pack based) working on the latest Neovim release and bump every plugin, treesitter parser and Mason language server to its latest version, proving nothing broke with a scripted health check (headless startup, real TUI probe of sample files/LSP/plugin commands, :checkhealth, regression diff against a saved baseline). Use when the user upgraded or wants to upgrade Neovim, when Neovim stopped working after an update, or when they ask to update/bump plugins, treesitter parsers or language servers, in any language ("atualizei o neovim e quebrou", "atualiza os plugins", "bump nvim").
---

# nvim-upgrade

Goal: the config runs on the **latest stable Neovim**, every plugin is at the
**latest target of its spec**, every Mason package is at its **latest version**,
every treesitter parser is built from the **revision nvim-treesitter pins**,
and the health check passes with **no regression against the baseline**.

Everything the scripts write lives in `${XDG_STATE_HOME:-~/.local/state}/nvim-upgrade/`:
`backups/` (snapshots), `runs/` (one dir per check), `baseline/` (last accepted
run), `known-issues.txt` (accepted environment-only problems).

Scripts (`<skill>/scripts/`), all honor `NVIM=<binary>` to target a Neovim that
is not yet the default:

| Script | What it does |
|---|---|
| `check.sh [--save-baseline]` | Headless startup → TUI probe (`probe.lua`, under `script` pty) → `:checkhealth` → regression diff vs baseline. Exit 0 = PASS. |
| `pack.sh snapshot [label]` | Backs up `init.lua`, `lua/`, `after/`, the lockfile, Mason versions and parser revisions. |
| `pack.sh preview` / `apply` | Lists / applies pending plugin updates; `apply` prints the changelog, then rebuilds outdated treesitter parsers. |
| `pack.sh ts-preview` / `ts-apply` | Lists / rebuilds treesitter parsers whose build differs from nvim-treesitter's pinned revision (`check.sh` fails on any). |
| `pack.sh rollback <snapshot>` | Restores config files + lockfile, checks plugins out at those revisions and rebuilds parsers to match. |
| `pack.sh mason-preview` / `mason-apply [pkg@ver ...]` | Lists / updates outdated Mason packages; with args installs exact versions (rollback). |

## Procedure

Run the phases in order. After **every** change, run `check.sh`; never move on
from a FAIL. Report progress to the user between phases.

### 0. Snapshot and baseline

1. `pack.sh snapshot pre-<what>`. Keep the printed path for rollback.
2. If `baseline/` does not exist yet, run `check.sh --save-baseline` on the
   current (working) state first. Without a baseline, only absolute checks run.

### 1. Neovim itself

1. Installed: `nvim --version`. Latest stable: `gh api repos/neovim/neovim/releases/latest --jq .tag_name`.
   Neovim is installed with **asdf** (`asdf list neovim`); confirm with `command -v nvim` before assuming.
2. If a newer release exists: `asdf install neovim <ver>` (side by side; the
   old version stays), then test it **before** switching:
   `NVIM="$(asdf where neovim <ver>)/bin/nvim" check.sh`. Fix the config
   (step 3) until it passes, and only then `asdf set -u neovim <ver>`. Tell the
   user the old version is still installed for a quick switch back.
3. Read what changed, from the new runtime (no network needed):
   `$VIMRUNTIME/doc/news.txt` → *BREAKING CHANGES* and *DEPRECATIONS*, and
   `$VIMRUNTIME/doc/deprecated.txt`. Skipping versions? Read
   `news-0.<n>.txt` for every skipped minor. For each item, grep the config
   (`init.lua lua after`) for the affected API/option/event and fix it.
   When an error points into a runtime module, read that module's source in
   `$VIMRUNTIME/lua/…`: experimental APIs (ui2 `vim._core.ui2`, `vim.pack`)
   change without much notice and their validation messages say what moved.

### 2. Plugins (vim.pack)

1. `pack.sh preview`, then `pack.sh apply`. Read the changelog it prints:
   every `!:` / "BREAKING" entry, and grep the config for the options, commands
   and functions it names.
2. `check.sh`. For each failure, in this order of preference:
   - adapt the config to the plugin's new API (read the plugin's README/doc in
     `stdpath("data")/site/pack/core/opt/<name>/`);
   - follow a rename the plugin/lspconfig asks for (e.g. a deprecated server →
     its replacement: update `ensure_installed` in `lua/plugins/mason-config.lua`,
     `MasonInstall` the new one, `MasonUninstall` the old one);
   - last resort, pin the plugin to its last good revision in
     `lua/pack-config.lua` (`version = "<sha>"`, the old rev from the
     snapshot's lockfile) **with a comment saying why and what would let us
     unpin**, then check it out with
     `nvim --headless -c 'lua vim.pack.update({ "<name>" }, { force = true })' -c 'qa!'`
     (the update target follows the spec's `version`). Tell the user about every pin.
3. Version policy (keep it, do not change it silently): specs with
   `version = vim.version.range("*")` follow the latest **release tag**; specs
   without `version` follow the default branch (plugins with no releases);
   a spec pinned to a commit hash is a deliberate pin — report how far behind it
   is, but unpin only with the user's OK. `vim.pack.update()` never follows an
   upstream default-branch rename: if a plugin's changelog or README says the
   branch moved, set `version = "<branch>"` explicitly.

### 3. Treesitter parsers

nvim-treesitter (`main`) pins one revision per parser in
`lua/nvim-treesitter/parsers.lua`, matched to the queries it ships, so a
parser's "latest" is **that pin**, not the grammar repo's HEAD (a newer grammar
can break the bundled highlight/indent queries). Bumping nvim-treesitter in
step 2 moves the pins; `pack.sh apply` then rebuilds what changed (the
`PackChanged` hook in `pack-config.lua` starts that too, but does not wait).
Confirm with `pack.sh ts-preview`; a parser that fails to build → read the
`ts-apply` output (missing `tree-sitter` CLI or C compiler is environment, a
grammar error is upstream: report it). Parsers Neovim bundles (c, lua,
markdown, markdown_inline, query, vim, vimdoc) are bumped by step 1, unless
nvim-treesitter also installs its own copy.

### 4. Language servers (Mason)

`pack.sh mason-preview`, then `pack.sh mason-apply`, then `check.sh`. A server
that no longer attaches (regression "lost LSP client") → read
`$(stdpath state)/logs/lsp.log`, fix its `after/lsp/<server>.lua`, or roll it
back with `pack.sh mason-apply <pkg>@<old version>` (old versions are in the
snapshot's `mason-versions.txt`) and tell the user.

### 5. Deprecations

`check.sh` lists deprecated API calls per plugin (from `:checkhealth vim.deprecated`).
- In the user's config: fix now.
- In a plugin: not a failure. Report it with the Neovim version that removes
  the API; if that removal is the **next** minor, flag it as urgent (the plugin
  needs an upstream fix or a replacement before the next upgrade).

### 6. Accept and report

1. `check.sh --save-baseline` (only saves on PASS).
2. Update the config's `CLAUDE.md` if the change makes it wrong (new native
   feature, replaced plugin, new pin). `cheat_sheet.md` is the user's; leave it.
3. Report to the user: Neovim before → after; plugins updated (before → after
   short SHAs); parsers rebuilt; Mason packages updated; every config change and why; pins and
   rollbacks; known issues; deprecations to watch. The config dir is not a git
   repo: the snapshot path is the undo button, so give it.

## Rules

- `check.sh` FAIL means not done. "It's probably fine" is not a pass.
- Regression = something that worked in the baseline and no longer does.
  Before blaming the config, make sure it is not a probe timing artifact
  (re-run the one file manually with a longer wait).
- `known-issues.txt` is only for problems that come from **this machine's
  environment**, not from the config (e.g. no JDK → jdtls cannot start; no
  `wget` → Mason cannot download jdtls). Every entry gets a comment with the
  cause and when to remove it. Never add a config bug there to get a green run.
- All code, comments and messages written into the config are American English
  (config `CLAUDE.md`). Never hardcode the home directory: use `~`, `$HOME`,
  `vim.fn.stdpath(...)`.
- Never commit, push, or touch git: the config is not a repo, and if it becomes
  one, committing is still only on the user's request.
- Keep this skill durable: when a run teaches something reusable (a new kind
  of breakage, a better probe), update `probe.lua`, `check.sh`, the samples or
  this file — not just the config.
