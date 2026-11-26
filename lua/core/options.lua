-- =============================================================================
-- core/options.lua · Neovim 0.13+ Editor Options
-- =============================================================================

local opt = vim.opt

-- UI & Gutter
opt.number = true
opt.relativenumber = true
opt.signcolumn = "yes"
opt.numberwidth = 4
opt.wrap = true
opt.scrolloff = 8
opt.sidescrolloff = 8
opt.termguicolors = true
opt.showmode = true
opt.cursorline = true
opt.cursorcolumn = false -- avoid expensive full-column redraws
opt.conceallevel = 3
opt.splitbelow = true
opt.splitright = true
opt.winborder = "rounded" -- native Neovim 0.11+/0.13 global floating border

-- Files, Undo & Encoding
opt.swapfile = false
opt.undofile = true
opt.backup = false
opt.writebackup = false
opt.fileencoding = "utf-8"
opt.clipboard = "unnamedplus"
opt.mouse = "a"

-- Disable built-in netrw (replaced by nvim-tree)
vim.g.loaded_netrw = 1
vim.g.loaded_netrwPlugin = 1

-- Indentation
opt.expandtab = true
opt.shiftwidth = 2
opt.tabstop = 2
opt.softtabstop = 2
opt.smartindent = true
opt.breakindent = true

-- Timing & Responsiveness
opt.timeoutlen = 300
opt.updatetime = 250
opt.ttimeoutlen = 10

-- Search
opt.hlsearch = true
opt.ignorecase = true
opt.smartcase = true

-- Folding (Treesitter-driven; per-language rules configured in plugins/treesitter.lua)
opt.foldmethod = "expr"
opt.foldexpr = "v:lua.vim.treesitter.foldexpr()"
opt.foldlevelstart = 99
opt.foldenable = true

-- Diff
opt.diffopt:append({ "iwhiteeol", "linematch:60" })

-- Preserve existing CRLF line endings on disk so opening DOS files does not
-- trigger dirty buffers via EditorConfig end_of_line normalization.
local ok_ec, editorconfig = pcall(require, "editorconfig")
if ok_ec and editorconfig.properties then
  local orig_end_of_line = editorconfig.properties.end_of_line
  editorconfig.properties.end_of_line = function(bufnr, val)
    local fname = vim.api.nvim_buf_get_name(bufnr)
    if fname ~= "" and vim.fn.filereadable(fname) == 1 then
      return
    end
    if orig_end_of_line then
      orig_end_of_line(bufnr, val)
    end
  end
end
