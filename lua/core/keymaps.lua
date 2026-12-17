-- =============================================================================
-- core/keymaps.lua · Collision-Free Core Editor & Formatting Keymaps
-- =============================================================================

local map = vim.keymap.set

-- Search & Terminal
map("n", "<Esc>", "<Cmd>nohlsearch<CR>", { silent = true, desc = "Clear search highlights" })
map("t", "<Esc><Esc>", "<C-\\><C-n>", { silent = true, desc = "Exit terminal mode" })
map("t", "<C-[><C-[>", "<C-\\><C-n>", { silent = true, desc = "Exit terminal mode" })
map("t", "<C-[><Esc>", "<C-\\><C-n>", { silent = true, desc = "Exit terminal mode" })
map("t", "<Esc><C-[>", "<C-\\><C-n>", { silent = true, desc = "Exit terminal mode" })
map("t", "<C-q>", "<C-\\><C-n>", { silent = true, desc = "Exit terminal mode (safe, no Esc signal to tasks)" })

-- Window Navigation (Normal & Terminal)
local win_dirs = {
  { key = "h", dir = "left" },
  { key = "j", dir = "lower" },
  { key = "k", dir = "upper" },
  { key = "l", dir = "right" },
}
for _, w in ipairs(win_dirs) do
  map("n", "<C-" .. w.key .. ">", "<C-w><C-" .. w.key .. ">", { silent = true, desc = "Focus " .. w.dir .. " window" })
  -- Use standard <C-w> prefix in Terminal mode to avoid hijacking <C-h>/<C-j> from agy/REPLs
  map("t", "<C-w>" .. w.key, "<Cmd>wincmd " .. w.key .. "<CR>", { silent = true, desc = "Focus " .. w.dir .. " window from terminal" })
  map("t", "<C-w><C-" .. w.key .. ">", "<Cmd>wincmd " .. w.key .. "<CR>", { silent = true, desc = "Focus " .. w.dir .. " window from terminal" })
end

-- Window Splits, Zoom & Resize
map("n", "<leader>wv", "<Cmd>vsplit<CR>", { silent = true, desc = "[W]indow split [V]ertically" })
map("n", "<leader>wh", "<Cmd>split<CR>", { silent = true, desc = "[W]indow split [H]orizontally" })
map("n", "<leader>zi", "<C-w>_<C-w>|", { silent = true, desc = "[Z]oom [I]n current window" })
map("n", "<leader>zo", "<C-w>=", { silent = true, desc = "[Z]oom [O]ut (equalize windows)" })

map("n", "<A-H>", "<Cmd>vertical resize -2<CR>", { silent = true, desc = "Decrease window width" })
map("n", "<A-L>", "<Cmd>vertical resize +2<CR>", { silent = true, desc = "Increase window width" })
map("n", "<A-J>", "<Cmd>resize +2<CR>", { silent = true, desc = "Increase window height" })
map("n", "<A-K>", "<Cmd>resize -2<CR>", { silent = true, desc = "Decrease window height" })

-- Quit (<leader>qq / <leader>qa avoids prefix delay on <leader>q)
map("n", "<leader>q<leader>", "<Cmd>q<CR>", { silent = true, desc = "[Q]uit current window" })
map("n", "<leader>qa", "<Cmd>qa<CR>", { silent = true, desc = "[Q]uit [A]ll windows" })

-- Line Movement & Indentation
map("n", "<A-j>", "<Cmd>m .+1<CR>==", { silent = true, desc = "Move line down" })
map("n", "<A-k>", "<Cmd>m .-2<CR>==", { silent = true, desc = "Move line up" })
map("v", "<A-j>", ":m '>+1<CR>gv=gv", { silent = true, desc = "Move selection down" })
map("v", "<A-k>", ":m '<-2<CR>gv=gv", { silent = true, desc = "Move selection up" })

map("n", "<A-h>", "<<", { silent = true, desc = "Indent left" })
map("n", "<A-l>", ">>", { silent = true, desc = "Indent right" })
map("v", "<A-h>", "<gv", { silent = true, desc = "Indent selection left" })
map("v", "<A-l>", ">gv", { silent = true, desc = "Indent selection right" })

-- General Utilities
map("n", "<leader>a", "ggVG", { silent = true, desc = "Select [A]ll in buffer" })
map("n", "<leader>tt", "<Cmd>belowright split | resize 10 | terminal<CR>", { silent = true, desc = "[T]oggle split [T]erminal" })

map("n", "<A-z>", function()
  vim.wo.wrap = not vim.wo.wrap
end, { silent = true, desc = "Toggle word wrap (window)" })

map("n", "<A-Z>", function()
  vim.opt.wrap = not vim.opt.wrap:get()
end, { silent = true, desc = "Toggle word wrap (global)" })

-- Safe folding (avoids E350 in expr foldmethod)
map("n", "zf", function()
  if vim.fn.foldlevel(".") > 0 then
    vim.cmd("normal! za")
  else
    local ok = pcall(vim.cmd, "normal! zc")
    if not ok then
      vim.notify("No fold under cursor (select lines in visual mode and press zf)", vim.log.levels.INFO)
    end
  end
end, { desc = "Toggle fold under cursor" })

map("v", "zf", function()
  vim.opt_local.foldmethod = "manual"
  vim.cmd("normal! zf")
end, { desc = "Create manual fold for visual selection" })

-- Transparency toggle
map("n", "<leader>tb", function()
  local ok, transparent = pcall(require, "transparent")
  if not ok then
    vim.notify("transparent.nvim not loaded", vim.log.levels.WARN)
    return
  end
  transparent.toggle()
  local mode = vim.g.transparent_enabled and "Transparent" or "Solid (Dracula)"
  vim.notify("Background: " .. mode, vim.log.levels.INFO, { title = "Transparency" })
end, { desc = "[T]oggle [B]ackground transparency" })

-- =============================================================================
-- Formatting Helpers (Conform + LSP fallback with accurate visual range)
-- =============================================================================
local function get_visual_selection_range()
  local mode = vim.fn.mode()
  local is_visual = (mode == "v" or mode == "V" or mode == "\22")
  local start_row, start_col, end_row, end_col

  if is_visual then
    local vpos = vim.fn.getpos("v")
    local dotpos = vim.fn.getpos(".")
    start_row, start_col = vpos[2], vpos[3]
    end_row, end_col = dotpos[2], dotpos[3]

    if start_row > end_row or (start_row == end_row and start_col > end_col) then
      start_row, end_row = end_row, start_row
      start_col, end_col = end_col, start_col
    end

    local end_line = vim.api.nvim_buf_get_lines(0, end_row - 1, end_row, true)[1] or ""
    if mode == "v" then
      start_col = math.max(0, start_col - 1)
      end_col = math.min(#end_line, end_col)
    else
      start_col = 0
      end_col = #end_line
    end
  else
    local start_mark = vim.api.nvim_buf_get_mark(0, "<")
    local end_mark = vim.api.nvim_buf_get_mark(0, ">")
    if start_mark[1] == 0 or end_mark[1] == 0 then
      return nil
    end
    start_row = math.min(start_mark[1], end_mark[1])
    end_row = math.max(start_mark[1], end_mark[1])
    start_col = 0
    local end_line = vim.api.nvim_buf_get_lines(0, end_row - 1, end_row, true)[1] or ""
    end_col = #end_line
  end

  return {
    start = { start_row, start_col },
    ["end"] = { end_row, end_col },
  }
end

local function format_buffer()
  local ok, conform = pcall(require, "conform")
  if ok then
    conform.format({ async = true, timeout_ms = 2000, lsp_format = "fallback" }, function(err)
      if err then
        vim.notify("Format error: " .. tostring(err), vim.log.levels.WARN)
      else
        vim.notify("Formatted buffer", vim.log.levels.INFO)
      end
    end)
  else
    vim.lsp.buf.format({ async = true })
  end
end

local function format_selection()
  local range = get_visual_selection_range()
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
  if not range then
    vim.notify("No visual selection to format", vim.log.levels.WARN)
    return
  end

  local ok, conform = pcall(require, "conform")
  if ok then
    conform.format({ bufnr = 0, range = range, async = true, timeout_ms = 2000, lsp_format = "fallback" }, function(err)
      if err then
        vim.notify("Format selection error: " .. tostring(err), vim.log.levels.WARN)
      else
        vim.notify(string.format("Formatted lines %d-%d", range.start[1], range["end"][1]), vim.log.levels.INFO)
      end
    end)
  else
    vim.lsp.buf.format({ bufnr = 0, range = range, async = true })
  end
end

map("n", "<leader>cf", format_buffer, { desc = "[C]ode [F]ormat buffer" })
map("v", "<leader>cf", format_selection, { desc = "[C]ode [F]ormat selection" })

-- Standard LSP navigation fallbacks when no LSP client is attached
map("n", "gd", function()
  if #vim.lsp.get_clients({ bufnr = 0 }) > 0 then
    vim.lsp.buf.definition()
  else
    vim.cmd("normal! gd")
  end
end, { desc = "Go to Definition" })

map("n", "<C-]>", function()
  if #vim.lsp.get_clients({ bufnr = 0 }) > 0 then
    vim.lsp.buf.definition()
  else
    local ok = pcall(vim.cmd, "tag " .. vim.fn.expand("<cword>"))
    if not ok then
      vim.notify("No LSP attached and no tags file found", vim.log.levels.WARN)
    end
  end
end, { desc = "Go to Definition / Tag" })
