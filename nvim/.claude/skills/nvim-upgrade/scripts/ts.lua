-- Treesitter parser helpers for pack.sh, sourced into a headless Neovim that
-- loaded the config: `nvim --headless --cmd "let g:nvim_upgrade_ts_action='preview'" -c "luafile ts.lua" -c 'qa!'`.
-- Actions: "versions" (all installed), "preview" (outdated only), "apply".
--
-- nvim-treesitter (main branch) pins one revision per parser in
-- lua/nvim-treesitter/parsers.lua, matched to its queries. "Latest" for a
-- parser therefore means the revision the installed nvim-treesitter pins, not
-- the grammar repo's HEAD: a newer grammar can break the bundled queries.

local config = require("nvim-treesitter.config")
local parsers = require("nvim-treesitter.parsers")

local function installed_revision(lang)
  local f = io.open(vim.fs.joinpath(config.get_install_dir("parser-info"), lang .. ".revision"))
  if not f then return "?" end
  local rev = f:read("*l") or "?"
  f:close()
  return rev
end

local function pinned_revision(lang)
  local p = parsers[lang]
  return p and p.install_info and p.install_info.revision or "?"
end

local function rows(only_outdated)
  local out = {}
  for _, lang in ipairs(config.get_installed("parsers")) do
    local cur, want = installed_revision(lang), pinned_revision(lang)
    if not only_outdated or cur ~= want then
      table.insert(out, ("%s %s %s"):format(lang, cur, want))
    end
  end
  table.sort(out)
  return out
end

local action = vim.g.nvim_upgrade_ts_action
if action == "versions" then
  io.stdout:write(table.concat(rows(false), "\n") .. "\n")
elseif action == "preview" then
  local out = rows(true)
  for i, r in ipairs(out) do
    local lang, cur, want = r:match("^(%S+) (%S+) (%S+)$")
    out[i] = ("%s %s -> %s"):format(lang, cur:sub(1, 7), want:sub(1, 7))
  end
  io.stdout:write((#out == 0 and "All treesitter parsers match nvim-treesitter's pins." or table.concat(out, "\n")) .. "\n")
elseif action == "apply" then
  -- update() is async; pwait blocks until every parser is rebuilt.
  local ok, err = require("nvim-treesitter").update(nil, { summary = true }):pwait(1800000)
  local left = rows(true)
  io.stdout:write("\n" .. (ok and "" or ("update failed: " .. tostring(err) .. "\n")))
  io.stdout:write(#left == 0 and "All treesitter parsers are up to date.\n"
    or ("Still outdated:\n" .. table.concat(left, "\n") .. "\n"))
else
  error("unknown nvim_upgrade_ts_action: " .. tostring(action))
end
