-- =============================================================================
-- lua/plugins/posting.lua
-- Posting TUI HTTP Client Integration (https://github.com/darrenburns/posting)
-- =============================================================================

return {
  {
    dir = vim.fn.stdpath("config") .. "/lua/posting",
    name = "nvim-posting",
    lazy = false,
    keys = {
      { "<leader>P", "<cmd>PostingToggle<cr>", desc = "Posting HTTP Client" },
    },
    config = function()
      require("posting").setup({
        launch_keymap = "<leader>P",
      })
    end,
  },
}
