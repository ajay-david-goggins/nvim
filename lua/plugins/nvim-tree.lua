return {
  "nvim-tree/nvim-tree.lua",
  dependencies = { "nvim-tree/nvim-web-devicons" },
  cmd = { "NvimTreeToggle", "NvimTreeOpen", "NvimTreeFindFile", "NvimTreeFocus" },
  keys = {
    {
      "<leader>e",
      function()
        require("nvim-tree.api").tree.toggle({ find_file = true, focus = true, update_root = true })
      end,
      desc = "Toggle [E]xplorer (find current file)",
    },
  },
  config = function()
    require("nvim-tree").setup({
      update_focused_file = {
        enable = true,
        update_root = { enable = true, ignore_list = {} },
        exclude = false,
      },
      filters = {
        dotfiles = false,
        git_ignored = false,
      },
      sync_root_with_cwd = true,
      view = {
        width = 50,
        side = "left",
        number = true,
        relativenumber = true,
      },
      renderer = {
        indent_markers = { enable = true },
      },
      hijack_netrw = true,
      auto_reload_on_write = true,
      on_attach = function(bufnr)
        local api = require("nvim-tree.api")
        local function opts(desc)
          return { desc = "nvim-tree: " .. desc, buffer = bufnr, noremap = true, silent = true, nowait = true }
        end

        api.config.mappings.default_on_attach(bufnr)
        vim.keymap.set("n", "C", api.tree.expand_all, opts("Expand All"))
        vim.keymap.set("n", "W", api.tree.collapse_all, opts("Collapse All"))
      end,
    })

    vim.api.nvim_create_autocmd("FileType", {
      group = vim.api.nvim_create_augroup("CoreNvimTreeHighlights", { clear = true }),
      pattern = "NvimTree",
      callback = function()
        vim.api.nvim_set_hl(0, "NvimTreeLineNr", { fg = "#ffffff" })
        vim.api.nvim_set_hl(0, "NvimTreeCursorLineNr", { fg = "#87ceeb" })
        vim.api.nvim_set_hl(0, "NvimTreeCursorLine", { bg = "#2c2c2c" })
        vim.api.nvim_set_hl(0, "NvimTreeIndentMarker", { fg = "#ffffff" })
      end,
    })
  end,
}
