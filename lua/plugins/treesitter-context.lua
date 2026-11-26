return {
  "nvim-treesitter/nvim-treesitter-context",
  event = { "BufReadPost", "BufNewFile" },
  keys = {
    { "<leader>tc", "<Cmd>TSContextToggle<CR>", desc = "[T]oggle sticky [C]ontext" },
    {
      "[c",
      function()
        require("treesitter-context").go_to_context(vim.v.count1)
      end,
      desc = "Jump to sticky context",
    },
  },
  opts = {
    enable = true,
    max_lines = 3,
    min_window_height = 12,
    line_numbers = true,
    multiline_threshold = 1,
    trim_scope = "outer",
    mode = "cursor",
    separator = nil,
  },
}
