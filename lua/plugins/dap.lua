return {
  "mfussenegger/nvim-dap",
  lazy = true,
  dependencies = {
    "jay-babu/mason-nvim-dap.nvim",
  },
  keys = {
    { "<leader>db", function() require("dap").toggle_breakpoint() end, desc = "[D]ap [B]reakpoint toggle" },
    {
      "<leader>dc",
      function()
        if vim.bo.modified and vim.bo.buftype == "" then
          vim.cmd("silent! write")
        end
        require("dap").continue({ new = true })
      end,
      desc = "[D]ap [C]ontinue / Start",
    },
    { "<leader>dso", function() require("dap").step_over() end, desc = "[D]ap [S]tep [O]ver" },
    { "<leader>dsi", function() require("dap").step_into() end, desc = "[D]ap [S]tep [I]nto" },
    { "<leader>dsO", function() require("dap").step_out() end, desc = "[D]ap [S]tep [O]ut" },
    { "<leader>dr", function() require("dap").repl.open() end, desc = "[D]ap [R]epl open" },
    { "<leader>dl", function() require("dap").run_last() end, desc = "[D]ap Run [L]ast" },
    {
      "<leader>dq",
      function()
        local dap = require("dap")
        local session = dap.session()
        if session and session.config and session.config.request == "attach" then
          dap.disconnect({ terminateDebuggee = false })
          vim.notify("DAP detached cleanly; target process still running", vim.log.levels.INFO)
        else
          dap.terminate()
        end
        local ok, dapui = pcall(require, "dapui")
        if ok then
          dapui.close()
        end
      end,
      desc = "[D]ap [Q]uit / Safe Detach",
    },
    {
      "<leader>dx",
      function()
        require("dap").disconnect({ terminateDebuggee = false })
        local ok, dapui = pcall(require, "dapui")
        if ok then
          dapui.close()
        end
        vim.notify("DAP disconnected; target process kept alive", vim.log.levels.INFO)
      end,
      desc = "[D]ap Disconnect (keep server alive)",
    },
  },
  config = function()
    local dap = require("dap")
    local root = require("core.root")

    dap.defaults.fallback.focus_terminal = true

    vim.fn.sign_define("DapBreakpoint", { text = "●", texthl = "DiagnosticError" })
    vim.fn.sign_define("DapBreakpointCondition", { text = "◆", texthl = "DiagnosticWarn" })
    vim.fn.sign_define("DapLogPoint", { text = "◉", texthl = "DiagnosticInfo" })
    vim.fn.sign_define("DapStopped", { text = "→", texthl = "DiagnosticOk", linehl = "Visual", numhl = "DiagnosticOk" })
    vim.fn.sign_define("DapBreakpointRejected", { text = "○", texthl = "DiagnosticHint" })

    -- Dynamic Python DAP adapter & portable configurations (no hardcoded user paths)
    local debugpy_python = root.mason_pkg("debugpy") .. "/venv/bin/python"
    dap.adapters.python = function(cb, config)
      if config.request == "attach" then
        local connect = config.connect or config
        cb({
          type = "server",
          host = connect.host or "127.0.0.1",
          port = assert(connect.port, "DAP attach requires connect.port"),
        })
      else
        local adapter_py = root.executable(debugpy_python) and debugpy_python or root.find_python()
        cb({
          type = "executable",
          command = adapter_py,
          args = { "-m", "debugpy.adapter" },
        })
      end
    end

    local function python_for_workspace()
      return root.find_python(root.project_root(0))
    end

    dap.configurations.python = {
      {
        type = "python",
        request = "launch",
        name = "Launch current file",
        program = "${file}",
        pythonPath = python_for_workspace,
        console = "integratedTerminal",
      },
      {
        type = "python",
        request = "launch",
        name = "Launch file with arguments",
        program = "${file}",
        args = function()
          return vim.split(vim.fn.input("Args: "), " ", { trimempty = true })
        end,
        pythonPath = python_for_workspace,
        console = "integratedTerminal",
      },
      {
        type = "python",
        request = "launch",
        name = "pytest: current file",
        module = "pytest",
        args = { "${file}", "-v" },
        pythonPath = python_for_workspace,
        console = "internalConsole",
      },
      {
        type = "python",
        request = "launch",
        name = "Uvicorn / ASGI app (port 8000)",
        module = "uvicorn",
        args = function()
          local app = vim.fn.input("ASGI target [main:app]: ", "main:app")
          local port = vim.fn.input("Port [8000]: ", "8000")
          return { app, "--host", "0.0.0.0", "--port", port }
        end,
        pythonPath = python_for_workspace,
        console = "integratedTerminal",
      },
      {
        type = "python",
        request = "attach",
        name = "Attach to remote debugpy (prompt port)",
        connect = function()
          local host = vim.fn.input("Host [127.0.0.1]: ", "127.0.0.1")
          local port = tonumber(vim.fn.input("Port [5678]: ", "5678")) or 5678
          return { host = host, port = port }
        end,
        justMyCode = false,
        pathMappings = {
          { localRoot = "${workspaceFolder}", remoteRoot = "${workspaceFolder}" },
        },
      },
    }
  end,
}
