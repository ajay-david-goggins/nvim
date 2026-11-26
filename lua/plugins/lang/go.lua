-- =============================================================================
-- lang/go.lua · Go DAP + gopls actions (filetype-based, collision-free <leader>cg*)
-- =============================================================================

return {
  {
    "leoluz/nvim-dap-go",
    ft = "go",
    dependencies = { "mfussenegger/nvim-dap" },
    opts = function()
      return {
        dap_configurations = {
          { type = "go", name = "Debug", request = "launch", program = "${file}" },
          { type = "go", name = "Debug Package", request = "launch", program = "${fileDirname}" },
          { type = "go", name = "Attach (remote)", request = "attach", mode = "remote", remotePath = "${workspaceFolder}" },
        },
        delve = {
          path = vim.fn.exepath("dlv"),
          initialize_timeout_sec = 20,
          port = "${port}",
        },
      }
    end,
    config = function(_, opts)
      require("dap-go").setup(opts)

      local function attach_go_keys(buf)
        if vim.bo[buf].filetype ~= "go" then
          return
        end
        local map = function(mode, lhs, rhs, desc)
          vim.keymap.set(mode, lhs, rhs, { buffer = buf, silent = true, desc = desc })
        end

        map("n", "<leader>dt", function()
          require("dap-go").debug_test()
        end, "[D]ap [T]est nearest (Go)")
        map("n", "<leader>dT", function()
          require("dap-go").debug_last_test()
        end, "[D]ap [T]est last (Go)")

        map("n", "<leader>cgo", function()
          vim.lsp.buf.code_action({ context = { only = { "source.organizeImports" } }, apply = true })
        end, "[C]ode [G]o [O]rganize imports")

        map("n", "<leader>cgf", function()
          vim.lsp.buf.code_action({ context = { only = { "refactor.rewrite" } } })
        end, "[C]ode [G]o [F]ill struct")

        map("n", "<leader>cgt", function()
          if vim.fn.executable("gomodifytags") ~= 1 then
            vim.notify("gomodifytags not found on PATH", vim.log.levels.WARN)
            return
          end
          vim.ui.input({ prompt = "Tag (e.g. json): " }, function(tag)
            if not tag or tag == "" then
              return
            end
            local file = vim.api.nvim_buf_get_name(buf)
            local line = vim.fn.line(".")
            vim.system(
              { "gomodifytags", "-file", file, "-line", tostring(line), "-add-tags", tag, "-transform", "camelcase" },
              { text = true },
              function(res)
                vim.schedule(function()
                  if res.code == 0 then
                    vim.cmd("checktime")
                  else
                    vim.notify("gomodifytags error:\n" .. (res.stderr or res.stdout or ""), vim.log.levels.ERROR)
                  end
                end)
              end
            )
          end)
        end, "[C]ode [G]o modify [T]ags")

        map("n", "<leader>cgi", function()
          if vim.fn.executable("impl") ~= 1 then
            vim.notify("impl not found on PATH", vim.log.levels.WARN)
            return
          end
          vim.ui.input({ prompt = "Receiver (e.g. r *MyType): " }, function(recv)
            if not recv or recv == "" then
              return
            end
            vim.ui.input({ prompt = "Interface (e.g. io.Reader): " }, function(iface)
              if not iface or iface == "" then
                return
              end
              local row = vim.api.nvim_win_get_cursor(0)[1]
              vim.system({ "impl", recv, iface }, { text = true }, function(res)
                vim.schedule(function()
                  if res.code == 0 and res.stdout then
                    local lines = vim.split(res.stdout, "\n", { trimempty = true })
                    vim.api.nvim_buf_set_lines(buf, row, row, false, lines)
                  else
                    vim.notify("impl error:\n" .. (res.stderr or ""), vim.log.levels.ERROR)
                  end
                end)
              end)
            end)
          end)
        end, "[C]ode [G]o [I]mplement interface")
      end

      vim.api.nvim_create_autocmd("FileType", {
        group = vim.api.nvim_create_augroup("CoreGoKeymaps", { clear = true }),
        pattern = "go",
        callback = function(args)
          attach_go_keys(args.buf)
        end,
      })

      attach_go_keys(vim.api.nvim_get_current_buf())
    end,
  },
}
