-- =============================================================================
-- lsp/pyright.lua · Dynamic virtualenv & multi-app workspace discovery
-- =============================================================================

local root = require("core.root")

---@type vim.lsp.Config
return {
  before_init = function(_, config)
    local cwd = config.root_dir or vim.fn.getcwd()
    local py, venv_root = root.find_python(cwd)
    if not py then
      py, venv_root = root.find_python(vim.fn.getcwd())
    end
    if py then
      config.settings.python.pythonPath = py
    end

    local bench_root = root.find_bench_root(cwd) or (venv_root and root.find_bench_root(venv_root))
    if bench_root and vim.fn.isdirectory(bench_root .. "/apps") == 1 then
      local extra = {}
      for _, app in ipairs(vim.fn.globpath(bench_root .. "/apps", "*", false, true)) do
        if vim.fn.isdirectory(app) == 1 then
          table.insert(extra, app)
        end
      end
      if #extra > 0 then
        config.settings.python.analysis = config.settings.python.analysis or {}
        config.settings.python.analysis.extraPaths = extra
      end
    end
  end,
  settings = {
    python = {
      pythonPath = vim.fn.exepath("python3") ~= "" and vim.fn.exepath("python3") or "python3",
      analysis = {
        typeCheckingMode = "basic",
        autoSearchPaths = true,
        useLibraryCodeForTypes = true,
        diagnosticMode = "workspace",
        diagnosticSeverityOverrides = {
          reportMissingTypeStubs = "none",
          reportUnusedImport = "warning",
          reportUnusedVariable = "warning",
          reportPrivateUsage = "none",
          reportAttributeAccessIssue = "warning",
        },
      },
    },
  },
}
