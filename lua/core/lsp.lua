-- =============================================================================
-- core/lsp.lua · Neovim 0.13+ Native LSP Architecture
-- Uses vim.lsp.config / vim.lsp.enable with per-server files in lsp/*.lua
-- =============================================================================

local root = require("core.root")
local diagnostics = require("core.diagnostics")

local M = {}

local servers = {
  "lua_ls",
  "ts_ls",
  "html",
  "cssls",
  "tailwindcss",
  "angularls",
  "emmet_ls",
  "eslint",
  "clangd",
  "pyright",
  "ruff",
  "gopls",
}

local function build_capabilities()
  local caps = vim.lsp.protocol.make_client_capabilities()
  -- Use blink.cmp capabilities directly if already loaded, otherwise supply the
  -- standard LSP completion capabilities without forcing blink.cmp at startup.
  local loaded_blink = package.loaded["blink.cmp"]
  if loaded_blink and loaded_blink.get_lsp_capabilities then
    return loaded_blink.get_lsp_capabilities(caps)
  end

  return vim.tbl_deep_extend("force", caps, {
    textDocument = {
      completion = {
        contextSupport = true,
        insertTextMode = 1,
        completionList = {
          itemDefaults = { "commitCharacters", "editRange", "insertTextFormat", "insertTextMode", "data" },
        },
        completionItem = {
          commitCharactersSupport = false,
          deprecatedSupport = true,
          documentationFormat = { "markdown", "plaintext" },
          insertReplaceSupport = true,
          insertTextModeSupport = { valueSet = { 1 } },
          labelDetailsSupport = true,
          preselectSupport = false,
          resolveSupport = {
            properties = { "documentation", "detail", "additionalTextEdits", "command", "data" },
          },
          snippetSupport = true,
          tagSupport = { valueSet = { 1 } },
        },
      },
    },
  })
end

local function server_executable(name)
  local ok, cfg = pcall(function()
    return vim.lsp.config[name]
  end)
  if not ok or not cfg or not cfg.cmd then
    return true
  end
  if type(cfg.cmd) ~= "table" or not cfg.cmd[1] then
    return true
  end
  return root.executable(cfg.cmd[1])
end

function M.setup()
  diagnostics.setup()

  vim.lsp.config("*", {
    capabilities = build_capabilities(),
    root_markers = root.markers,
  })

  local to_enable = {}
  local missing = {}
  for _, name in ipairs(servers) do
    if server_executable(name) then
      table.insert(to_enable, name)
    else
      table.insert(missing, name)
    end
  end

  if #missing > 0 then
    vim.schedule(function()
      vim.notify(
        "LSP binary not found, skipping: " .. table.concat(missing, ", "),
        vim.log.levels.WARN,
        { title = "LSP" }
      )
    end)
  end

  vim.lsp.enable(to_enable)

  vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("CoreLspAttach", { clear = true }),
    callback = function(args)
      local buf = args.buf
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if not client then
        return
      end

      -- Never attach LSP overhead to huge files
      if root.is_bigfile(buf) then
        vim.schedule(function()
          if vim.lsp.buf_is_attached(buf, client.id) then
            vim.lsp.buf_detach_client(buf, client.id)
          end
        end)
        return
      end

      local map = function(mode, lhs, rhs, desc)
        vim.keymap.set(mode, lhs, rhs, { buffer = buf, silent = true, desc = desc })
      end

      -- Navigation
      map("n", "gd", vim.lsp.buf.definition, "Go to [D]efinition")
      map("n", "<C-]>", vim.lsp.buf.definition, "Go to Definition")
      map("n", "gD", vim.lsp.buf.declaration, "Go to [D]eclaration")
      map("n", "gi", vim.lsp.buf.implementation, "Go to [I]mplementation")
      map("n", "gr", function()
        require("telescope.builtin").lsp_references()
      end, "Go to [R]eferences")
      map("n", "K", vim.lsp.buf.hover, "Hover Documentation")

      map("n", "<leader>ch", vim.lsp.buf.hover, "[C]ode [H]over Docs")
      map("n", "<leader>cd", vim.lsp.buf.definition, "[C]ode [D]efinition")
      map("n", "<leader>cD", vim.lsp.buf.declaration, "[C]ode [D]eclaration")
      map("n", "<leader>ci", vim.lsp.buf.implementation, "[C]ode [I]mplementation")
      map("n", "<leader>ct", vim.lsp.buf.type_definition, "[C]ode [T]ype Definition")
      map("n", "<leader>cr", function()
        require("telescope.builtin").lsp_references()
      end, "[C]ode [R]eferences")
      map("n", "<leader>cI", function()
        require("telescope.builtin").lsp_implementations()
      end, "[C]ode [I]mplementations")

      -- Refactoring
      map("n", "<leader>cR", vim.lsp.buf.rename, "[C]ode [R]ename")
      map({ "n", "v" }, "<leader>ca", vim.lsp.buf.code_action, "[C]ode [A]ction")
      map("n", "<leader>cH", function()
        vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled({ bufnr = buf }), { bufnr = buf })
      end, "[C]ode Inlay [H]ints toggle")

      -- Diagnostics (Neovim 0.13 vim.diagnostic.jump; zero overlap with DAP keys)
      map("n", "<leader>do", vim.diagnostic.open_float, "[D]iagnostic [O]pen float")
      map("n", "<leader>dp", function()
        vim.diagnostic.jump({ count = -1, float = true })
      end, "[D]iagnostic [P]rev")
      map("n", "<leader>dn", function()
        vim.diagnostic.jump({ count = 1, float = true })
      end, "[D]iagnostic [N]ext")
      map("n", "<leader>dQ", vim.diagnostic.setloclist, "[D]iagnostic [Q]uickfix/loclist")
      map("n", "<leader>dA", "<Cmd>ToggleAnyDiagnostics<CR>", "[D]iagnostic [A]ny-type toggle")
      map("n", "<leader>di", diagnostics.suppress_native, "[D]iagnostic [I]gnore (native comment)")
      map("n", "<leader>dI", diagnostics.suppress_session, "[D]iagnostic [I]gnore (session code)")
      map("n", "<leader>dC", diagnostics.clear_session, "[D]iagnostic [C]lear session ignores")
      map("n", "<leader>da", diagnostics.action_menu, "[D]iagnostic [A]ctions menu")
      map("n", "<leader>dv", function()
        local cfg = vim.diagnostic.config(nil, buf)
        vim.diagnostic.config({ virtual_text = not cfg.virtual_text }, buf)
      end, "[D]iagnostic [V]irtual text toggle (buffer)")
      map("n", "<leader>dB", function()
        vim.diagnostic.enable(not vim.diagnostic.is_enabled({ bufnr = buf }), { bufnr = buf })
      end, "[D]iagnostic [B]uffer toggle")
      map("n", "<leader>dg", function()
        vim.diagnostic.enable(not vim.diagnostic.is_enabled())
      end, "[D]iagnostic [G]lobal toggle")

      if client.name == "eslint" then
        vim.api.nvim_create_autocmd("BufWritePre", {
          buffer = buf,
          group = vim.api.nvim_create_augroup("CoreEslintFix_" .. buf, { clear = true }),
          callback = function()
            if vim.fn.exists(":EslintFixAll") == 2 then
              vim.cmd("silent! EslintFixAll")
            end
          end,
        })
      end
    end,
  })
end

return M
