-- =============================================================================
-- init.lua · Neovim 0.13+ Entry Point
-- =============================================================================

-- Leader keys must be set before lazy.nvim or any plugin loads.
vim.g.mapleader = " "
vim.g.maplocalleader = "\\"

-- Ensure ~/.local/bin and Mason's bin directory are on PATH so tools, LSPs,
-- formatters, and debuggers resolve cleanly even when Mason is lazy-loaded.
do
  local sep = ":"
  local path = vim.env.PATH or ""
  local extra_bins = {
    vim.fn.stdpath("data") .. "/mason/bin",
    (vim.env.HOME or vim.fn.expand("~")) .. "/.local/bin",
  }
  for _, dir in ipairs(extra_bins) do
    if dir ~= "" and vim.uv.fs_stat(dir) and not path:find(dir, 1, true) then
      path = dir .. sep .. path
    end
  end
  vim.env.PATH = path
end

-- Bootstrap lazy.nvim
local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not vim.uv.fs_stat(lazypath) then
  local out = vim.fn.system({
    "git",
    "clone",
    "--filter=blob:none",
    "--branch=stable",
    "https://github.com/folke/lazy.nvim.git",
    lazypath,
  })
  if vim.v.shell_error ~= 0 then
    vim.api.nvim_echo({
      { "Failed to clone lazy.nvim:\n", "ErrorMsg" },
      { out, "WarningMsg" },
    }, true, {})
  end
end
vim.opt.rtp:prepend(lazypath)

-- Core editor configuration
require("core.options")
require("core.autocmds")
require("core.keymaps")

-- Plugin manager setup
require("lazy").setup({
  { import = "plugins" },
  { import = "plugins.lang" },
}, {
  defaults = {
    lazy = true,
  },
  rocks = {
    enabled = false,
  },
  change_detection = {
    notify = false,
  },
  checker = {
    enabled = true,
    notify = false,
  },
  performance = {
    rtp = {
      disabled_plugins = {
        "gzip",
        "netrw",
        "netrwPlugin",
        "tarPlugin",
        "tohtml",
        "tutor",
        "zipPlugin",
      },
    },
  },
})
