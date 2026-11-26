return {
  {
    "rcarriga/nvim-dap-ui",
    dependencies = {
      "mfussenegger/nvim-dap",
      "nvim-neotest/nvim-nio",
    },
    lazy = true,
    keys = {
      { "<leader>du", function() require("dapui").toggle() end, desc = "[D]ap [U]I toggle" },
      { "<leader>de", function() require("dapui").eval() end, mode = { "n", "v" }, desc = "[D]ap [E]val" },
      {
        "<leader>dE",
        function()
          vim.ui.input({ prompt = "Expression: " }, function(expr)
            if expr and expr ~= "" then
              require("dapui").eval(expr)
            end
          end)
        end,
        desc = "[D]ap [E]val expression",
      },
      { "<leader>dw", function() require("dapui").float_element("watches", { enter = true }) end, desc = "[D]ap [W]atches float" },
      { "<leader>dS", function() require("dapui").float_element("scopes", { enter = true }) end, desc = "[D]ap [S]copes float" },
      { "<leader>df", function() require("dapui").float_element("stacks", { enter = true }) end, desc = "[D]ap stack [F]rames float" },
      { "<leader>dR", function() require("dapui").float_element("repl", { enter = true }) end, desc = "[D]ap [R]EPL float" },
      {
        "<leader>dC",
        function()
          for _, win in ipairs(vim.api.nvim_list_wins()) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].buftype == "terminal" or vim.bo[buf].filetype == "dapui_console" then
              vim.api.nvim_set_current_win(win)
              vim.cmd("startinsert")
              return
            end
          end
          require("dapui").float_element("console", { enter = true })
        end,
        desc = "[D]ap [C]onsole focus/float",
      },
    },
    config = function()
      local dap = require("dap")
      local dapui = require("dapui")

      dapui.setup({
        controls = { enabled = true, element = "repl" },
        floating = { border = "rounded", mappings = { close = { "q", "<Esc>" } } },
        mappings = {
          expand = { "<CR>", "<2-LeftMouse>" },
          open = "o",
          remove = "d",
          edit = "e",
          repl = "r",
          toggle = "t",
        },
      })

      dap.listeners.after.event_initialized["dapui_config"] = function()
        dapui.open()
        vim.defer_fn(function()
          for _, win in ipairs(vim.api.nvim_list_wins()) do
            local buf = vim.api.nvim_win_get_buf(win)
            if vim.bo[buf].buftype == "terminal" or vim.bo[buf].filetype == "dapui_console" then
              vim.api.nvim_set_current_win(win)
              vim.cmd("startinsert")
              break
            end
          end
        end, 150)
      end
      dap.listeners.before.event_terminated["dapui_config"] = function()
        dapui.close()
      end
      dap.listeners.before.event_exited["dapui_config"] = function()
        dapui.close()
      end
    end,
  },

  {
    "theHamsta/nvim-dap-virtual-text",
    dependencies = { "mfussenegger/nvim-dap" },
    lazy = true,
    opts = {
      enabled = true,
      enabled_commands = true,
      highlight_changed_variables = true,
      highlight_new_as_changed = true,
      show_stop_reason = true,
      commented = false,
      only_first_definition = true,
      all_references = false,
      virt_text_pos = "eol",
      all_frames = false,
    },
  },
}
