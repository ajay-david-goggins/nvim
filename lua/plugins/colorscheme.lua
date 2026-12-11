return {
  "Mofiqul/dracula.nvim",
  lazy = false,
  priority = 1000,
  config = function()
    require("dracula").setup({
      show_end_of_buffer = true,
      transparent_bg = false,
      italic_comment = true,
      overrides = {
        LineNr = { fg = "#ffffff" },
        LineNrAbove = { fg = "#ffffff" },
        LineNrBelow = { fg = "#ffffff" },
        CursorLineNr = { fg = "#00BFFF", bold = true },
        TelescopeSelection = { fg = "#ffffff", bg = "#44475A", bold = true },
        TelescopeSelectionCaret = { fg = "#00BFFF", bg = "#44475A", bold = true },
        TelescopePreviewLine = { bg = "#44475A", bold = true },
        Comment = { fg = "#3cb371", bold = true },
        ["@punctuation.bracket.javascript"] = { link = "String" },
      },
    })
    vim.cmd.colorscheme("dracula")
  end,
}
