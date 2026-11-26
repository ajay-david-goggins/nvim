-- =============================================================================
-- mason.lua · Lazy-loaded package management for LSPs, Formatters & DAPs
-- Mason's bin directory is added to PATH in init.lua, so Mason itself only
-- loads when explicitly invoked (:Mason / :MasonToolsInstall / DAP setup).
-- =============================================================================

return {
  {
    "williamboman/mason.nvim",
    cmd = { "Mason", "MasonInstall", "MasonUpdate", "MasonUninstall", "MasonLog" },
    opts = {
      ui = {
        border = "rounded",
        icons = {
          package_installed = "󰄬 ",
          package_pending = "󰔟 ",
          package_uninstalled = "󰅖 ",
        },
      },
    },
  },

  {
    "WhoIsSethDaniel/mason-tool-installer.nvim",
    dependencies = { "williamboman/mason.nvim" },
    cmd = { "MasonToolsInstall", "MasonToolsUpdate", "MasonToolsClean" },
    opts = {
      ensure_installed = { "stylua", "prettier" },
      auto_update = false,
    },
  },

  {
    "williamboman/mason-lspconfig.nvim",
    dependencies = { "williamboman/mason.nvim", "neovim/nvim-lspconfig" },
    cmd = { "LspInstall", "LspUninstall" },
    opts = {
      ensure_installed = {
        "lua_ls",
        "ts_ls",
        "html",
        "cssls",
        "emmet_ls",
        "eslint",
        "clangd",
        "tailwindcss",
        "angularls",
        "pyright",
        "ruff",
      },
      automatic_enable = false,
    },
  },

  {
    "jay-babu/mason-nvim-dap.nvim",
    lazy = true,
    dependencies = { "williamboman/mason.nvim", "mfussenegger/nvim-dap" },
    opts = {
      ensure_installed = { "java-debug-adapter", "java-test", "debugpy", "delve" },
      automatic_installation = false,
      handlers = {},
    },
  },
}
