-- =============================================================================
-- core/autocmds.lua · Resource-Aware Autocommands (BigFile, Safe AutoSave, UI)
-- =============================================================================

local root = require("core.root")
local augroup = vim.api.nvim_create_augroup

-- Toggleable auto-save (defaults to enabled, guarded against scratch/big/unnamed buffers)
vim.g.auto_save = true

vim.api.nvim_create_user_command("ToggleAutoSave", function()
  vim.g.auto_save = not vim.g.auto_save
  vim.notify("Auto-save: " .. (vim.g.auto_save and "ON" or "OFF"), vim.log.levels.INFO)
end, { desc = "Toggle safe auto-save on InsertLeave / FocusLost" })

-- 1. Large-file protection: strip heavy features before buffer rendering
vim.api.nvim_create_autocmd("BufReadPre", {
  group = augroup("CoreBigFile", { clear = true }),
  callback = function(args)
    local name = vim.api.nvim_buf_get_name(args.buf)
    if name == "" then
      return
    end
    local stat = vim.uv.fs_stat(name)
    if stat and stat.size > root.bigfile.max_bytes then
      vim.b[args.buf].is_bigfile = true
      vim.bo[args.buf].swapfile = false
      vim.bo[args.buf].undofile = false
      vim.bo[args.buf].syntax = "off"
    end
  end,
})

vim.api.nvim_create_autocmd("BufReadPost", {
  group = augroup("CoreBigFilePost", { clear = true }),
  callback = function(args)
    if not root.is_bigfile(args.buf) then
      return
    end
    vim.bo[args.buf].syntax = "off"
    for _, win in ipairs(vim.fn.win_findbuf(args.buf)) do
      vim.wo[win].foldmethod = "manual"
      vim.wo[win].cursorline = false
      vim.wo[win].wrap = false
    end
    vim.notify("Large file detected: disabled heavy syntax/folding for performance", vim.log.levels.INFO)
  end,
})

-- 2. Safe Auto-Save: fires on InsertLeave & FocusLost (never on every Normal-mode TextChanged)
vim.api.nvim_create_autocmd({ "InsertLeave", "FocusLost" }, {
  group = augroup("CoreSafeAutoSave", { clear = true }),
  callback = function(args)
    if not vim.g.auto_save then
      return
    end
    local buf = args.buf
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    if vim.bo[buf].buftype ~= "" or not vim.bo[buf].modifiable or vim.bo[buf].readonly then
      return
    end
    if not vim.bo[buf].modified then
      return
    end
    local name = vim.api.nvim_buf_get_name(buf)
    if name == "" or root.is_bigfile(buf) then
      return
    end
    -- Skip virtual/pseudo-filesystems (fugitive://, oil://, etc.)
    if name:match("^%a+://") then
      return
    end
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("silent! noautocmd write")
    end)
  end,
})

-- 3. Normalize CRLF in Fugitive / git-index buffers to avoid raw ^M characters
vim.api.nvim_create_autocmd("BufReadPost", {
  group = augroup("CoreNormalizeGitCRLF", { clear = true }),
  callback = function(args)
    local bufnr = args.buf
    local name = vim.api.nvim_buf_get_name(bufnr)
    if not (name:match("^fugitive://") or name:match("%.git//")) then
      return
    end
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, 10, false)
    local has_cr = false
    for _, line in ipairs(lines) do
      if line:sub(-1) == "\r" then
        has_cr = true
        break
      end
    end
    if not has_cr then
      return
    end
    local all_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    for i, line in ipairs(all_lines) do
      if line:sub(-1) == "\r" then
        all_lines[i] = line:sub(1, -2)
      end
    end
    local modifiable = vim.bo[bufnr].modifiable
    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, all_lines)
    vim.bo[bufnr].modifiable = modifiable
    vim.bo[bufnr].modified = false
    vim.bo[bufnr].fileformat = "dos"
  end,
})

-- 4. Highlight on yank & external file reload
vim.api.nvim_create_autocmd("TextYankPost", {
  group = augroup("CoreHighlightYank", { clear = true }),
  callback = function()
    vim.hl.on_yank({ timeout = 150 })
  end,
})

vim.api.nvim_create_autocmd({ "FocusGained", "TermClose", "TermLeave" }, {
  group = augroup("CoreChecktime", { clear = true }),
  callback = function()
    if vim.o.buftype ~= "nofile" then
      vim.cmd("silent! checktime")
    end
  end,
})

-- 5. Terminal buffer ergonomics: buffer-local timeoutlen and clean UI
vim.api.nvim_create_autocmd("TermOpen", {
  group = augroup("CoreTerminalConfig", { clear = true }),
  callback = function()
    -- Relax timeoutlen inside terminal buffers so <Esc><Esc> has comfortable timing
    -- while keeping global opt.timeoutlen = 100 for snappy normal-mode editing
    vim.opt_local.timeoutlen = 350
    vim.opt_local.number = false
    vim.opt_local.relativenumber = false
    vim.opt_local.signcolumn = "no"
  end,
})
