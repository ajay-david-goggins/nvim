return {
  "folke/todo-comments.nvim",
  dependencies = { "nvim-lua/plenary.nvim" },
  event = { "BufReadPost", "BufNewFile" },
  cmd = { "TodoTelescope", "TodoQuickFix", "TodoLocList" },
  keys = {
    { "]t", function() require("todo-comments").jump_next() end, desc = "Next TODO/FIXME/NOTE" },
    { "[t", function() require("todo-comments").jump_prev() end, desc = "Prev TODO/FIXME/NOTE" },
    { "<leader>st", "<Cmd>TodoTelescope<CR>", desc = "[S]earch [T]odos (project)" },
  },
  opts = {
    signs = true,
    sign_priority = 8,
    keywords = {
      FIX = { icon = " ", color = "error", alt = { "FIXME", "BUG", "FIXIT", "ISSUE" } },
      TODO = { icon = " ", color = "info" },
      HACK = { icon = " ", color = "warning" },
      WARN = { icon = " ", color = "warning", alt = { "WARNING", "IMPORTANT" } },
      PERF = { icon = " ", color = "hint", alt = { "OPTIM", "PERFORMANCE", "OPTIMIZE" } },
      NOTE = { icon = " ", color = "hint", alt = { "INFO" } },
    },
    colors = {
      error = { "#f38ba8" },
      warning = { "#f9e2af" },
      info = { "#89b4fa" },
      hint = { "#7cfc00" },
      default = { "#7cfc00" },
    },
    highlight = {
      multiline = false,
      before = "",
      keyword = "wide_bg",
      after = "fg",
    },
  },
}
