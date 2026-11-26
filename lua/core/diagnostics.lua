-- =============================================================================
-- core/diagnostics.lua · Unified Diagnostics & Controlled Suppression
-- =============================================================================

local M = { ignored = {} } -- session-only set of "source:code" keys

local function key_for(d)
  return tostring(d.source) .. ":" .. tostring(d.code)
end

local function filter(diagnostics)
  if vim.tbl_isempty(M.ignored) then
    return diagnostics
  end
  return vim.tbl_filter(function(d)
    return not M.ignored[key_for(d)]
  end, diagnostics)
end

-- Capture built-in handler before installing our wrapper to prevent recursion.
local default_publish_diagnostics = vim.lsp.handlers["textDocument/publishDiagnostics"]
local raw_cache = {}

function M.handler(err, result, ctx, config)
  local bufnr = result and result.uri and vim.uri_to_bufnr(result.uri)

  if bufnr and ctx and ctx.client_id then
    raw_cache[bufnr] = raw_cache[bufnr] or {}
    raw_cache[bufnr][ctx.client_id] = { err = err, result = result, ctx = ctx, config = config }
  end

  if result and result.diagnostics then
    result = vim.deepcopy(result)
    result.diagnostics = filter(result.diagnostics)
  end

  default_publish_diagnostics(err, result, ctx, config)
end

vim.api.nvim_create_autocmd("BufWipeout", {
  group = vim.api.nvim_create_augroup("CoreDiagnosticsCacheGC", { clear = true }),
  callback = function(args)
    raw_cache[args.buf] = nil
  end,
})

local function refresh_buf(bufnr)
  local per_client = raw_cache[bufnr]
  if not per_client or not vim.api.nvim_buf_is_loaded(bufnr) then
    return
  end
  for _, cached in pairs(per_client) do
    local result = cached.result
    if result and result.diagnostics then
      result = vim.deepcopy(result)
      result.diagnostics = filter(result.diagnostics)
    end
    default_publish_diagnostics(cached.err, result, cached.ctx, cached.config)
  end
end

local function refresh_all()
  for bufnr in pairs(raw_cache) do
    refresh_buf(bufnr)
  end
end

local function pick_diagnostic(cb)
  local line = vim.fn.line(".") - 1
  local diags = vim.diagnostic.get(0, { lnum = line })
  if #diags == 0 then
    vim.notify("No diagnostic on this line", vim.log.levels.WARN)
    return
  end
  if #diags == 1 then
    cb(diags[1])
    return
  end
  vim.ui.select(diags, {
    prompt = "Multiple diagnostics on this line -- pick one:",
    format_item = function(d)
      return string.format("[%s] %s", d.source or "?", d.message)
    end,
  }, function(choice)
    if choice then
      cb(choice)
    end
  end)
end

function M.suppress_session()
  pick_diagnostic(function(d)
    if not d.code then
      vim.notify("Diagnostic has no code -- use native ignore (<leader>di)", vim.log.levels.WARN)
      return
    end
    M.ignored[key_for(d)] = true
    vim.notify(("Session-ignoring %s (%s) -- <leader>dC clears"):format(d.code, d.source or "?"), vim.log.levels.INFO)
    refresh_buf(vim.api.nvim_get_current_buf())
  end)
end

function M.clear_session()
  M.ignored = {}
  vim.notify("Cleared all session-ignored diagnostics", vim.log.levels.INFO)
  refresh_all()
end

local native = {
  ["ts_ls"] = function(d)
    return "// @ts-expect-error " .. (d.message or ""):sub(1, 60), "above"
  end,
  ["eslint"] = function(d)
    return "// eslint-disable-next-line " .. (d.code or "eslint"), "above"
  end,
  ["Pyright"] = function(d)
    local rule = d.code and ("[" .. d.code .. "]") or ""
    return "  # pyright: ignore" .. rule, "eol"
  end,
  ["Ruff"] = function(d)
    return "  # noqa: " .. (d.code or ""), "eol"
  end,
  ["lua_ls"] = function(d)
    return "---@diagnostic disable-next-line: " .. (d.code or "unknown"), "above"
  end,
  ["gopls"] = function(d)
    return "//lint:ignore " .. (d.code or "SA0000") .. " reviewed, safe to ignore", "above"
  end,
}

function M.suppress_native()
  pick_diagnostic(function(d)
    local fn = d.source and native[d.source]
    if not fn then
      vim.notify(
        ("No native ignore comment for '%s' -- use session ignore (<leader>dI)"):format(d.source or "?"),
        vim.log.levels.WARN
      )
      return
    end

    local comment, placement = fn(d)
    local row = d.lnum
    local cur = vim.api.nvim_buf_get_lines(0, row, row + 1, false)[1] or ""

    if placement == "above" then
      local indent = cur:match("^%s*") or ""
      vim.api.nvim_buf_set_lines(0, row, row, false, { indent .. comment })
    else
      vim.api.nvim_buf_set_lines(0, row, row + 1, false, { cur .. comment })
    end

    vim.notify("Inserted native suppress comment for " .. (d.source or "?"), vim.log.levels.INFO)
  end)
end

function M.action_menu()
  local items = {
    { "Open diagnostic float", vim.diagnostic.open_float },
    { "Ignore (native, insert comment)", M.suppress_native },
    { "Ignore (session, this code)", M.suppress_session },
    { "Clear all session ignores", M.clear_session },
    {
      "Toggle virtual text (buffer)",
      function()
        local buf = vim.api.nvim_get_current_buf()
        local cfg = vim.diagnostic.config(nil, buf)
        vim.diagnostic.config({ virtual_text = not cfg.virtual_text }, buf)
      end,
    },
    {
      "Toggle diagnostics (this buffer)",
      function()
        local buf = vim.api.nvim_get_current_buf()
        vim.diagnostic.enable(not vim.diagnostic.is_enabled({ bufnr = buf }), { bufnr = buf })
      end,
    },
    {
      "Toggle diagnostics (global)",
      function()
        vim.diagnostic.enable(not vim.diagnostic.is_enabled())
      end,
    },
  }
  vim.ui.select(items, {
    prompt = "Diagnostic action:",
    format_item = function(item)
      return item[1]
    end,
  }, function(choice)
    if choice then
      choice[2]()
    end
  end)
end

local any_keys = {
  ["ts_ls:7005"] = true,
  ["ts_ls:7006"] = true,
  ["ts_ls:7008"] = true,
  ["ts_ls:7031"] = true,
  ["ts_ls:7034"] = true,
  ["eslint:@typescript-eslint/no-explicit-any"] = true,
}
local any_active = false

function M.setup()
  vim.lsp.handlers["textDocument/publishDiagnostics"] = M.handler

  vim.diagnostic.config({
    virtual_text = { prefix = "●", spacing = 4 },
    signs = {
      text = {
        [vim.diagnostic.severity.ERROR] = " ",
        [vim.diagnostic.severity.WARN] = " ",
        [vim.diagnostic.severity.HINT] = "󰠠 ",
        [vim.diagnostic.severity.INFO] = " ",
      },
    },
    underline = true,
    update_in_insert = false,
    severity_sort = true,
    float = { border = "rounded", source = true, header = "", prefix = "" },
  })

  vim.api.nvim_create_user_command("ToggleAnyDiagnostics", function()
    any_active = not any_active
    for k in pairs(any_keys) do
      M.ignored[k] = any_active or nil
    end
    vim.notify("any-type diagnostics: " .. (any_active and "HIDDEN" or "SHOWN"), vim.log.levels.INFO)
    refresh_all()
  end, { desc = "Toggle implicit/explicit any-type TypeScript/ESLint diagnostics" })
end

return M
