-- ripgrep is prerequisite (sudo apt install ripgrep)
require('telescope').setup({
  defaults = {
    -- Keep the filename visible even when the directory part is too long
    path_display = { "filename_first" },
    vimgrep_arguments = {
      'rg',
      '--color=never',
      '--no-heading',
      '--with-filename',
      '--line-number',
      '--column',
      '--ignore-case'
    },
  }
})

local builtin = require('telescope.builtin')

vim.keymap.set('n', '<leader>fs', builtin.find_files, {})
vim.keymap.set('n', '<leader>ws', builtin.live_grep, {})
vim.keymap.set('n', '<leader>fo', builtin.oldfiles, {})
vim.keymap.set('n', '<leader>b', builtin.buffers, {})
