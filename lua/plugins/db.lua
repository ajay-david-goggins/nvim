-- =============================================================================
-- db.lua · vim-dadbod + dadbod-ui + dadbod-completion
-- Uses <leader>B* namespace so <leader>d* stays 100% dedicated to Diagnostics & DAP.
-- =============================================================================

local sql_fts = { "sql", "mysql", "plsql" }

return {
  {
    "tpope/vim-dadbod",
    lazy = true,
  },

  {
    "kristijanhusak/vim-dadbod-ui",
    dependencies = { "tpope/vim-dadbod" },
    cmd = {
      "DBUI",
      "DBUIToggle",
      "DBUIAddConnection",
      "DBUIFindBuffer",
      "DBUIRenameBuffer",
      "DBUILastQueryInfo",
    },
    ft = sql_fts,
    keys = {
      { "<leader>Bu", "<Cmd>DBUIToggle<CR>", desc = "Data[B]ase [U]I toggle" },
      { "<leader>Bc", "<Cmd>DBUIAddConnection<CR>", desc = "Data[B]ase [C]onnection add" },
      { "<leader>Bf", "<Cmd>DBUIFindBuffer<CR>", desc = "Data[B]ase [F]ind buffer" },
      { "<leader>Br", "<Cmd>DBUIRenameBuffer<CR>", desc = "Data[B]ase [R]ename buffer" },
      { "<leader>Bq", "<Cmd>DBUILastQueryInfo<CR>", desc = "Data[B]ase last [Q]uery info" },
    },
    init = function()
      vim.g.db_ui_use_nerd_fonts = 1
      vim.g.db_ui_show_help = 0
      vim.g.db_ui_win_position = "left"
      vim.g.db_ui_winwidth = 35
      vim.g.db_ui_save_location = vim.fn.stdpath("data") .. "/db_ui_queries"
      vim.g.db_ui_execute_on_save = 0
    end,
    config = function()
      local db_filetypes = { "sql", "mysql", "plsql", "dbout", "dbui" }

      local function apply_db_buffer_keymaps(buf)
        local opts = function(desc)
          return { buffer = buf, silent = true, desc = desc }
        end
        vim.keymap.set("n", "<leader>Be", "<Cmd>%DB<CR>", opts("Data[B]ase [E]xecute buffer"))
        vim.keymap.set("v", "<leader>Be", ":DB<CR>", opts("Data[B]ase [E]xecute selection"))
        vim.keymap.set("n", "<leader>Bs", "<Plug>(DBUI_SaveQuery)", opts("Data[B]ase [S]ave query"))
        vim.keymap.set("n", "<leader>Bp", "<Plug>(DBUI_EditBindParameters)", opts("Data[B]ase bind [P]arameters"))
      end

      vim.api.nvim_create_autocmd("FileType", {
        group = vim.api.nvim_create_augroup("CoreDadbodBuffer", { clear = true }),
        pattern = db_filetypes,
        callback = function(args)
          apply_db_buffer_keymaps(args.buf)
        end,
      })

      local cur_buf = vim.api.nvim_get_current_buf()
      if vim.tbl_contains(db_filetypes, vim.bo[cur_buf].filetype) then
        apply_db_buffer_keymaps(cur_buf)
      end
    end,
  },

  {
    "kristijanhusak/vim-dadbod-completion",
    ft = sql_fts,
    dependencies = { "tpope/vim-dadbod" },
  },
}
