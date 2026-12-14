-- =============================================================================
-- lua/posting/ui/palette.lua
-- Posting Searchable Popups: Command Palette (Ctrl+P) & Filterable Pickers
-- =============================================================================

local layout = require("posting.ui.layout")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_palette")

---@param opts table { title: string, items: table[], allow_custom?: boolean, on_select: fun(item: any, raw_query: string) }
function M.pick(opts)
  local W = vim.o.columns
  local H = vim.o.lines
  local pw = math.min(opts.width or 68, W - 6)
  local ph = math.min(opts.height or 18, H - 6)
  local row = math.max(1, math.floor((H - ph) / 3))
  local col = math.max(1, math.floor((W - pw) / 2))

  local input_buf = layout.create_scratch_buf("palette_input", true)
  local list_buf = layout.create_scratch_buf("palette_list", false)

  local input_win = vim.api.nvim_open_win(input_buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = pw,
    height = 1,
    style = "minimal",
    border = "rounded",
    title = " " .. (opts.title or "Select") .. " ",
    title_pos = "left",
    zindex = 85,
  })

  local list_win = vim.api.nvim_open_win(list_buf, false, {
    relative = "editor",
    row = row + 3,
    col = col,
    width = pw,
    height = math.max(3, ph - 3),
    style = "minimal",
    border = "rounded",
    zindex = 85,
  })

  vim.wo[input_win].winhighlight = "Normal:PostingNormal,NormalFloat:PostingNormal,FloatBorder:PostingPaletteBorder"
  vim.wo[list_win].winhighlight = "Normal:PostingNormal,NormalFloat:PostingNormal,FloatBorder:PostingPaletteBorder,CursorLine:PostingTreeSelected"
  vim.wo[list_win].cursorline = true

  local ok_cmp, cmp = pcall(require, "cmp")
  if ok_cmp and cmp and cmp.setup and cmp.setup.buffer then
    vim.api.nvim_buf_call(input_buf, function()
      pcall(cmp.setup.buffer, { enabled = false })
    end)
  end

  local all_items = opts.items or {}
  local filtered = {}
  local selected = 1
  local current_query = ""

  local function close_picker()
    pcall(vim.cmd, "stopinsert")
    if vim.api.nvim_win_is_valid(input_win) then
      pcall(vim.api.nvim_win_close, input_win, true)
    end
    if vim.api.nvim_win_is_valid(list_win) then
      pcall(vim.api.nvim_win_close, list_win, true)
    end
  end

  local function render_list(query)
    current_query = vim.trim(query or "")
    filtered = {}
    local q = current_query:lower()
    for _, item in ipairs(all_items) do
      local lbl = type(item) == "table" and tostring(item.label or item[1] or "") or tostring(item)
      if q == "" or lbl:lower():find(q, 1, true) then
        table.insert(filtered, item)
      end
    end
    if selected > #filtered then
      selected = math.max(1, #filtered)
    end

    local lines = {}
    local hls = {}
    if #filtered == 0 then
      if opts.allow_custom and current_query ~= "" then
        table.insert(lines, "  Use custom: " .. current_query)
      else
        table.insert(lines, "  No matching items")
      end
    else
      for i, item in ipairs(filtered) do
        local lbl = type(item) == "table" and tostring(item.label or item[1] or "") or tostring(item)
        local key_str = (type(item) == "table" and item.key) and ("[" .. item.key .. "]") or ""
        local pad = math.max(1, pw - #lbl - #key_str - 4)
        local line = "  " .. lbl .. string.rep(" ", pad) .. key_str
        table.insert(lines, line)
        if key_str ~= "" then
          table.insert(hls, { row = i - 1, s = #line - #key_str, e = #line, hl = "PostingPaletteKey" })
        end
      end
    end

    vim.bo[list_buf].modifiable = true
    vim.api.nvim_buf_set_lines(list_buf, 0, -1, false, lines)
    vim.bo[list_buf].modifiable = false

    vim.api.nvim_buf_clear_namespace(list_buf, ns, 0, -1)
    for _, h in ipairs(hls) do
      pcall(vim.api.nvim_buf_set_extmark, list_buf, ns, h.row, h.s, {
        end_col = h.e,
        hl_group = h.hl,
      })
    end
    if #filtered > 0 and vim.api.nvim_win_is_valid(list_win) then
      pcall(vim.api.nvim_win_set_cursor, list_win, { selected, 0 })
    end
  end

  local function execute_selected()
    local item = filtered[selected]
    local q = current_query
    close_picker()
    if item then
      vim.schedule(function()
        opts.on_select(item, q)
      end)
    elseif opts.allow_custom and q ~= "" then
      vim.schedule(function()
        opts.on_select(q, q)
      end)
    end
  end

  local function move_sel(delta)
    if #filtered == 0 then
      return
    end
    selected = ((selected - 1 + delta) % #filtered) + 1
    if vim.api.nvim_win_is_valid(list_win) then
      pcall(vim.api.nvim_win_set_cursor, list_win, { selected, 0 })
    end
  end

  vim.api.nvim_buf_attach(input_buf, false, {
    on_lines = function()
      vim.schedule(function()
        if not vim.api.nvim_buf_is_valid(input_buf) then
          return
        end
        local line = vim.api.nvim_buf_get_lines(input_buf, 0, 1, false)[1] or ""
        selected = 1
        render_list(line)
      end)
    end,
  })

  local kopts = { buffer = input_buf, silent = true, nowait = true }
  vim.keymap.set({ "i", "n" }, "<Esc>", close_picker, kopts)
  vim.keymap.set({ "i", "n" }, "<C-c>", close_picker, kopts)
  vim.keymap.set({ "i", "n" }, "<CR>", execute_selected, kopts)
  vim.keymap.set({ "i", "n" }, "<C-j>", function() move_sel(1) end, kopts)
  vim.keymap.set({ "i", "n" }, "<C-n>", function() move_sel(1) end, kopts)
  vim.keymap.set({ "i", "n" }, "<Down>", function() move_sel(1) end, kopts)
  vim.keymap.set({ "i", "n" }, "<C-k>", function() move_sel(-1) end, kopts)
  vim.keymap.set({ "i", "n" }, "<C-p>", function() move_sel(-1) end, kopts)
  vim.keymap.set({ "i", "n" }, "<Up>", function() move_sel(-1) end, kopts)

  render_list("")
  vim.cmd("startinsert")
end

---@param commands table[] List of { label = string, key = string, run = function }
function M.open(commands)
  M.pick({
    title = "Command Palette",
    items = commands,
    on_select = function(cmd)
      if cmd and cmd.run then
        cmd.run()
      end
    end,
  })
end

return M
