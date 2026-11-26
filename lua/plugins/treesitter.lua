-- =============================================================================
-- treesitter.lua · nvim-treesitter `main` branch (Neovim 0.13+)
-- Lazy-loaded on buffer open; installs only missing parsers on demand.
-- =============================================================================

local parsers = {
  "lua", "vim", "vimdoc", "query",
  "javascript", "typescript", "tsx", "html", "css", "json",
  "python", "go", "gomod", "gosum", "gowork",
  "c", "cpp", "rust", "java",
  "markdown", "markdown_inline", "bash", "yaml", "toml", "regex", "sql",
}

local custom_folds = {
  python = [[
(function_definition) @fold
[ (import_statement) (import_from_statement) ]+ @fold
]],
  go = [[
(function_declaration) @fold
(method_declaration) @fold
[ (import_declaration) ]+ @fold
]],
  java = [[
(method_declaration) @fold
(constructor_declaration) @fold
[ (import_declaration) ]+ @fold
]],
  javascript = [[
(function_declaration) @fold
(method_definition) @fold
[ (import_statement) ]+ @fold
]],
  typescript = [[
(function_declaration) @fold
(method_definition) @fold
[ (import_statement) ]+ @fold
]],
  tsx = [[
(function_declaration) @fold
(method_definition) @fold
[ (import_statement) ]+ @fold
]],
  rust = [[
(function_item) @fold
[ (use_declaration) ]+ @fold
]],
  c = "(function_definition) @fold",
  cpp = "(function_definition) @fold",
  lua = [[
(function_declaration) @fold
(function_definition) @fold
(table_constructor) @fold
]],
  html = [[
(element) @fold
(script_element) @fold
(style_element) @fold
]],
}

local fold_on_open_fts = {
  python = true,
  go = true,
  java = true,
  javascript = true,
  typescript = true,
  typescriptreact = true,
  javascriptreact = true,
  rust = true,
  c = true,
  cpp = true,
  lua = true,
  html = true,
}

return {
  "nvim-treesitter/nvim-treesitter",
  branch = "main",
  event = { "BufReadPost", "BufNewFile" },
  cmd = { "TSUpdate", "TSInstall", "TSUninstall", "TSEnsureInstalled" },
  build = ":TSUpdate",
  dependencies = {
    { "windwp/nvim-ts-autotag", opts = {} },
  },
  config = function()
    local ts = require("nvim-treesitter")
    local root = require("core.root")
    ts.setup()

    for lang, query in pairs(custom_folds) do
      pcall(vim.treesitter.query.set, lang, "folds", query)
    end

    vim.api.nvim_create_user_command("TSEnsureInstalled", function()
      local missing = {}
      for _, lang in ipairs(parsers) do
        if #vim.api.nvim_get_runtime_file("parser/" .. lang .. ".*", false) == 0 then
          table.insert(missing, lang)
        end
      end
      if #missing == 0 then
        vim.notify("All configured Treesitter parsers are installed", vim.log.levels.INFO)
      else
        ts.install(missing)
      end
    end, { desc = "Install any missing Treesitter parsers" })

    local function enable_ts_for_buffer(buf)
      if not vim.api.nvim_buf_is_valid(buf) or root.is_bigfile(buf) then
        return
      end
      local ok = pcall(vim.treesitter.start, buf)
      if not ok then
        return
      end
      vim.bo[buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"

      local ft = vim.bo[buf].filetype
      if fold_on_open_fts[ft] then
        for _, win in ipairs(vim.fn.win_findbuf(buf)) do
          vim.wo[win].foldexpr = "v:lua.vim.treesitter.foldexpr()"
          vim.wo[win].foldmethod = "expr"
          vim.wo[win].foldenable = true
          vim.wo[win].foldlevel = (ft == "html") and 1 or 0
        end
      end
    end

    vim.api.nvim_create_autocmd("FileType", {
      group = vim.api.nvim_create_augroup("CoreTreesitter", { clear = true }),
      callback = function(args)
        enable_ts_for_buffer(args.buf)
      end,
    })

    -- Apply to buffers that already fired FileType before lazy-load completed
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype ~= "" then
        enable_ts_for_buffer(buf)
      end
    end
  end,
}
