return {
  "nvim-postman",
  dir = vim.fn.stdpath("config") .. "/lua/postman",
  lazy = true,
  dependencies = {
    "nvim-lua/plenary.nvim",
    "nvim-telescope/telescope.nvim",
  },
  cmd = {
    "PostmanRun",
    "PostmanSelectCollection",
    "PostmanSelectEnv",
    "PostmanEditEnv",
    "PostmanModifyVar",
    "PostmanResponse",
    "PostmanVariables",
    "PostmanExtractVar",
    "PostmanExportHttp",
    "PostmanSetVar",
  },
  keys = {
    { "<leader>pr", function() require("postman").run() end, desc = "[P]ostman [R]un request" },
    { "<leader>pc", function() require("postman").select_collection() end, desc = "[P]ostman select [C]ollection" },
    { "<leader>pe", function() require("postman").select_env() end, desc = "[P]ostman select [E]nvironment" },
    { "<leader>pE", function() require("postman").edit_env() end, desc = "[P]ostman [E]dit env JSON" },
    { "<leader>pm", function() require("postman").modify_var() end, desc = "[P]ostman [M]odify variable" },
    { "<leader>pw", function() require("postman").studio() end, desc = "[P]ostman [W]orkspace / Studio" },
    { "<leader>ph", function() require("postman").history() end, desc = "[P]ostman [H]istory" },
    { "<leader>pv", function() require("postman").view_response() end, desc = "[P]ostman [V]iew response" },
    { "<leader>px", function() require("postman").extract_variable() end, desc = "[P]ostman e[X]tract variable" },
    { "<leader>p?", function() require("postman").show_variables() end, desc = "[P]ostman show variables" },
  },
  config = function()
    require("postman").setup({
      insecure = true,
      timeout = 30,
    })
  end,
}
