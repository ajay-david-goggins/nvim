local function smart_toggle_breakpoint()
  local dap = require("dap")
  local cursor = vim.api.nvim_win_get_cursor(0)
  local row = cursor[1] - 1
  local col = cursor[2]

  if vim.bo.filetype == "python" then
    local ok, node = pcall(vim.treesitter.get_node, { pos = { row, col } })
    if ok and node then
      local curr = node
      while curr and curr:type() ~= "function_definition" and curr:type() ~= "decorated_definition" do
        curr = curr:parent()
      end
      if curr then
        local func_node = curr:type() == "function_definition" and curr or (curr:field("definition")[1])
        if func_node then
          local body = func_node:field("body")[1]
          if body then
            local b_srow = body:range()
            if row < b_srow then
              -- Cursor is on decorator or def line!
              local target_row = b_srow
              for child in body:iter_children() do
                local c_type = child:type()
                local is_docstring = false
                if c_type == "expression_statement" then
                  local first_c = child:named_child(0)
                  if first_c and first_c:type() == "string" then
                    is_docstring = true
                  end
                end
                if not is_docstring and child:named() then
                  target_row = child:range()
                  break
                end
              end

              local bufnr = vim.api.nvim_get_current_buf()
              local bps = (require("dap.breakpoints").get() or {})[bufnr] or {}
              local has_bp = false
              for _, bp in ipairs(bps) do
                if bp.line == target_row + 1 then
                  has_bp = true
                  break
                end
              end

              vim.api.nvim_win_set_cursor(0, { target_row + 1, 0 })
              dap.toggle_breakpoint()
              if has_bp then
                vim.notify(string.format("🗑️ Breakpoint removed from line %d", target_row + 1), vim.log.levels.INFO)
              else
                vim.notify(string.format("🎯 Auto-placed breakpoint on line %d (inside function body) so it triggers on requests!", target_row + 1), vim.log.levels.INFO)
              end
              return
            end
          end
        end
      end
    end
  end

  dap.toggle_breakpoint()
end

return {
  "mfussenegger/nvim-dap",
  lazy = true,

  -- Unified DAP core keymaps — identical letters across every language
  -- (Python, Go, Java...). Defined ONCE here instead of duplicated in
  -- each lang/*.lua. Zero letter overlap with Diagnostics (configs/lsp.lua)
  -- or with dap-ui's extras (plugins/dab-ui.lua). Test runners (dt/dT)
  -- stay per-language since "test" has no universal DAP equivalent.
  keys = {
    { "<leader>db",  smart_toggle_breakpoint, desc = "  [D]ap [B]reakpoint toggle (smart body snap)" },
    {
      "<leader>dc",
      function()
        if vim.bo.modified and vim.bo.buftype == "" then
          vim.cmd("silent! write")
        end
        require("dap").continue({ new = true })
      end,
      desc = "  [D]ap [C]ontinue / Start",
    },
    { "<leader>dso", function() require("dap").step_over() end,         desc = "  [D]ap [S]tep [O]ver" },
    { "<leader>dsi", function() require("dap").step_into() end,         desc = "  [D]ap [S]tep [I]nto" },
    { "<leader>dsO", function() require("dap").step_out() end,          desc = "  [D]ap [S]tep [O]ut" },
    { "<leader>dr",  function() require("dap").repl.open() end,         desc = "  [D]ap [R]epl open" },
    { "<leader>dl",  function() require("dap").run_last() end,          desc = "  [D]ap Run [L]ast" },
    {
      "<leader>dq",
      function()
        local dap = require("dap")
        local session = dap.session()
        if session and session.config and session.config.request == "attach" then
          dap.disconnect({ terminateDebuggee = false })
          vim.notify("🔌 DAP detached cleanly. Server is still running!", vim.log.levels.INFO)
        else
          dap.terminate()
        end
        local ok, dapui = pcall(require, "dapui")
        if ok then
          dapui.close()
        end
      end,
      desc = "  [D]ap [Q]uit (safe detach without killing server)",
    },
    {
      "<leader>dx",
      function()
        local dap = require("dap")
        dap.disconnect({ terminateDebuggee = false })
        local ok, dapui = pcall(require, "dapui")
        if ok then
          dapui.close()
        end
        vim.notify("🔌 DAP disconnected. Server is still running!", vim.log.levels.INFO)
      end,
      desc = "  [D]ap Disconnect / Detach (keeps server alive)",
    },
  },

  config = function()
    local dap = require("dap")

    dap.defaults.fallback.focus_terminal = true

    vim.fn.sign_define("DapBreakpoint", {
      text = "●",
      texthl = "DiagnosticError",
      linehl = "",
      numhl = "",
    })

    vim.fn.sign_define("DapBreakpointCondition", {
      text = "◆",
      texthl = "DiagnosticWarn",
      linehl = "",
      numhl = "",
    })

    vim.fn.sign_define("DapLogPoint", {
      text = "◉",
      texthl = "DiagnosticInfo",
      linehl = "",
      numhl = "",
    })

    vim.fn.sign_define("DapStopped", {
      text = "→",
      texthl = "DiagnosticOk",
      linehl = "Visual",
      numhl = "DiagnosticOk",
    })

    vim.fn.sign_define("DapBreakpointRejected", {
      text = "○",
      texthl = "DiagnosticHint",
      linehl = "",
      numhl = "",
    })
  end,
}
