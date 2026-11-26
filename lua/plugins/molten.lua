return {
  "benlubas/molten-nvim",
  version = "^1.0.0",
  build = ":UpdateRemotePlugins",
  lazy = true,
  cmd = {
    "MoltenInit",
    "MoltenEvaluateLine",
    "MoltenEvaluateVisual",
    "MoltenEvaluateOperator",
    "MoltenReevaluateCell",
    "MoltenDelete",
    "MoltenShowOutput",
    "MoltenHideOutput",
  },
  init = function()
    vim.g.molten_auto_open_output = false
    vim.g.molten_virt_text_output = true
    vim.g.molten_virt_lines_off_by_1 = true
    vim.g.molten_output_win_max_height = 22
    vim.g.molten_output_win_max_width = 100
    vim.g.molten_wrap_output = true
    vim.g.molten_output_crop_border = true
  end,
}
