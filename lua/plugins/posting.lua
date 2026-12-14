-- =============================================================================
-- lua/plugins/posting.lua
-- Posting TUI HTTP Client Integration (https://github.com/darrenburns/posting)
-- =============================================================================

return {
  {
    dir = vim.fn.stdpath("config") .. "/lua/posting",
    name = "nvim-posting",
    lazy = false,
    cmd = {
      "Posting",
      "PostingClose",
      "PostingToggle",
    },
    config = function()
      require("posting").setup({
        launch_keymap = "<leader>P",
      })
    end,
  },
}
