-- Runtime probe for the nvim-upgrade health check.
--
-- Sourced (`-S`) into a real TUI Neovim session started by check.sh under a
-- pseudo-terminal, so UI-dependent code (ui2, lualine, nvim-tree, ...) runs
-- exactly as it does interactively. It opens every sample file, waits for
-- language servers, exercises the main plugin commands, then writes a JSON
-- report to g:nvim_upgrade_report and quits.
--
-- Inputs (set with --cmd before the config loads):
--   g:nvim_upgrade_report   absolute path of the JSON report to write
--   g:nvim_upgrade_samples  absolute path of the directory with sample files
--   g:nvim_upgrade_lsp_wait seconds to wait for LSP clients per file (default 20)

local report = {
  nvim_version = tostring(vim.version()),
  errors = {},   -- every error captured by the probe itself
  files = {},    -- per sample file: filetype, treesitter, lsp clients
  commands = {}, -- per exercised command: ok / error
  plugins = {},  -- vim.pack state
}

local function add_error(where, err)
  table.insert(report.errors, { where = where, error = tostring(err) })
end

-- Keep every vim.notify ERROR/WARN, whatever the message UI does with it.
local original_notify = vim.notify
vim.notify = function(msg, level, opts)
  if level and level >= vim.log.levels.WARN then
    add_error("vim.notify", msg)
  end
  return original_notify(msg, level, opts)
end

local function wait(ms, predicate)
  return vim.wait(ms, predicate or function() return false end, 100)
end

local function probe_plugins()
  local ok, packs = pcall(vim.pack.get)
  if not ok then
    add_error("vim.pack.get", packs)
    return
  end
  for _, p in ipairs(packs) do
    report.plugins[p.spec.name] = {
      active = p.active,
      rev = p.rev,
      version = p.spec.version and tostring(p.spec.version) or nil,
    }
  end
end

local function probe_file(path)
  local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(path))
  if not ok then
    add_error("edit " .. path, err)
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  local ft = vim.bo[buf].filetype
  local lsp_wait = (tonumber(vim.g.nvim_upgrade_lsp_wait) or 20) * 1000
  -- Several servers attach to one buffer at different speeds (a server's
  -- first start after an update can be slow), so wait until the set of
  -- attached clients has been stable for `settle_ms`, capped by `lsp_wait`.
  local settle_ms = 4000
  local last_count, last_change = -1, vim.uv.now()
  wait(lsp_wait, function()
    local count = #vim.lsp.get_clients({ bufnr = buf })
    if count ~= last_count then
      last_count, last_change = count, vim.uv.now()
    end
    return count > 1 and vim.uv.now() - last_change >= settle_ms
  end)
  local clients = {}
  for _, c in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    table.insert(clients, c.name)
  end
  table.sort(clients)
  local ts_ok, highlighter = pcall(function() return vim.treesitter.highlighter.active[buf] ~= nil end)
  report.files[vim.fn.fnamemodify(path, ":t")] = {
    filetype = ft,
    treesitter = ts_ok and highlighter or false,
    lsp = clients,
  }
end

-- Each entry: a name and a function that must not throw. Windows they open
-- are closed afterwards so the next probe starts clean.
local command_probes = {
  { "NvimTreeToggle", function() vim.cmd("NvimTreeToggle"); wait(300); vim.cmd("NvimTreeClose") end },
  { "Telescope find_files", function()
      require("telescope.builtin").find_files()
      wait(500)
      vim.cmd("stopinsert")
      require("telescope.actions").close(vim.api.nvim_get_current_buf())
    end },
  { "Git (fugitive)", function() vim.cmd("Git --version") end },
  { "gitsigns", function() assert(package.loaded.gitsigns, "gitsigns not loaded") end },
  { "lualine", function() assert(package.loaded.lualine, "lualine not loaded"); require("lualine").refresh() end },
  { "ToggleTerm", function() vim.cmd("ToggleTerm"); wait(300); vim.cmd("ToggleTerm") end },
  { "Spectre", function() require("spectre").open(); wait(300); require("spectre").close() end },
  { "render-markdown", function() assert(package.loaded["render-markdown"], "render-markdown not loaded") end },
  { "treesitter parsers", function()
      local parsers = require("nvim-treesitter").get_installed()
      assert(#parsers > 0, "no treesitter parser installed")
    end },
  { "mason registry", function() assert(#require("mason-registry").get_installed_package_names() > 0, "no mason package") end },
  { "messages pager", function() vim.cmd("messages"); wait(200); vim.cmd("silent! close") end },
  { "vim.notify levels", function()
      -- Only exercises the custom notify path; real WARN/ERROR would be recorded.
      original_notify("nvim-upgrade probe", vim.log.levels.INFO)
    end },
}

local function probe_commands()
  for _, entry in ipairs(command_probes) do
    local name, fn = entry[1], entry[2]
    local ok, err = pcall(fn)
    report.commands[name] = ok and "ok" or tostring(err)
    pcall(vim.cmd, "silent! only")
  end
end

local function capture_messages()
  local ok, out = pcall(vim.api.nvim_exec2, "messages", { output = true })
  report.messages = ok and vim.split(out.output, "\n", { trimempty = true }) or { "failed: " .. tostring(out) }
  report.v_errmsg = vim.v.errmsg
end

local function write_report()
  local f = assert(io.open(vim.g.nvim_upgrade_report, "w"))
  f:write(vim.json.encode(report))
  f:close()
end

local function run()
  local ok, err = xpcall(function()
    probe_plugins()
    local samples = vim.g.nvim_upgrade_samples
    for name, kind in vim.fs.dir(samples) do
      if kind == "file" then probe_file(vim.fs.joinpath(samples, name)) end
    end
    probe_commands()
  end, debug.traceback)
  if not ok then add_error("probe", err) end
  capture_messages()
  write_report()
  vim.cmd("qa!")
end

-- Give plugins and deferred setup a moment after VimEnter.
vim.defer_fn(run, 1500)
