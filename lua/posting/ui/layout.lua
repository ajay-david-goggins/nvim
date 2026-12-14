-- =============================================================================
-- lua/posting/ui/layout.lua
-- Posting TUI window geometry, responsive resize, and pane lifecycle manager
-- =============================================================================

local state = require("posting.state")
local config = require("posting.config")
local highlights = require("posting.ui.highlights")

local M = {}

local wins = {} -- { backdrop, header, tabs, sidebar, url, request, response, footer }
local bufs = {} -- matching buffers
local augroup = nil
local on_resize_cb = nil
local posting_tab = nil
local anchor_buf = nil
local prev_tab = nil

local function valid_win(id)
  return id and vim.api.nvim_win_is_valid(id)
end

local function valid_buf(id)
  return id and vim.api.nvim_buf_is_valid(id)
end

--- Create a scratch buffer safe from global auto-save autocmds
---@param name string
---@param modifiable? boolean
---@return integer
function M.create_scratch_buf(name, modifiable)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].buflisted = false
  vim.bo[bufnr].modifiable = modifiable == true
  vim.bo[bufnr].complete = ""
  vim.bo[bufnr].omnifunc = ""
  vim.b[bufnr].cmp_enabled = false
  local ok_cmp, cmp = pcall(require, "cmp")
  if ok_cmp and cmp and cmp.setup and cmp.setup.buffer then
    vim.api.nvim_buf_call(bufnr, function()
      pcall(cmp.setup.buffer, { enabled = false })
    end)
  end
  pcall(vim.api.nvim_buf_set_name, bufnr, "posting://" .. name .. "/" .. bufnr)
  return bufnr
end

---@return table
function M.compute_geometry()
  local st = state.get()
  local cfg = config.get()
  local W = math.max(60, vim.o.columns)
  local H = math.max(20, vim.o.lines - vim.o.cmdheight)

  local show_sb = st.show_sidebar and (st.expanded_panel == nil) and W >= 80
  local sb_w = show_sb and math.min(cfg.sidebar_width or 30, math.max(22, math.floor(W * 0.24))) or 0
  local main_col = sb_w
  local main_w = W - sb_w

  local body_row = 2
  local body_h = H - 3 -- row 0: header, row 1: tabs, row H-1: footer

  local url_h = 3
  local rem_row = body_row + url_h
  local rem_h = math.max(8, body_h - url_h)

  local geo = {
    screen = { w = W, h = H },
    header = { row = 0, col = 0, width = W, height = 1 },
    tabs = { row = 1, col = 0, width = W, height = 1 },
    footer = { row = H - 1, col = 0, width = W, height = 1 },
    sidebar = show_sb and { row = body_row, col = 0, width = sb_w - 2, height = body_h - 2 } or nil,
    url = nil,
    request = nil,
    response = nil,
  }

  if st.expanded_panel == "sidebar" then
    geo.sidebar = { row = body_row, col = 0, width = W - 2, height = body_h - 2 }
    return geo
  elseif st.expanded_panel == "url" then
    geo.url = { row = body_row, col = 0, width = W - 2, height = body_h - 2 }
    return geo
  end

  geo.url = { row = body_row, col = main_col, width = main_w - 2, height = url_h - 2 }

  if st.expanded_panel == "request" then
    geo.request = { row = rem_row, col = main_col, width = main_w - 2, height = rem_h - 2 }
  elseif st.expanded_panel == "response" then
    geo.response = { row = rem_row, col = main_col, width = main_w - 2, height = rem_h - 2 }
  elseif st.layout == "side_by_side" and main_w >= 84 then
    local req_w = math.floor(main_w * 0.5)
    local resp_w = main_w - req_w
    geo.request = { row = rem_row, col = main_col, width = req_w - 2, height = rem_h - 2 }
    geo.response = { row = rem_row, col = main_col + req_w, width = resp_w - 2, height = rem_h - 2 }
  else
    local req_h = math.max(6, math.floor(rem_h * 0.46))
    local resp_h = math.max(6, rem_h - req_h)
    geo.request = { row = rem_row, col = main_col, width = main_w - 2, height = req_h - 2 }
    geo.response = { row = rem_row + req_h, col = main_col, width = main_w - 2, height = resp_h - 2 }
  end

  return geo
end

local function apply_win_opts(winid, pane_name, is_focused, title_text)
  if not valid_win(winid) then
    return
  end
  local border_hl = is_focused and "PostingBorderFocus" or "PostingBorder"
  local title_hl = is_focused and "PostingTitleFocus" or "PostingTitle"
  local bg_hl = pane_name == "sidebar" and "PostingSidebar" or "PostingNormal"

  vim.wo[winid].winhighlight = table.concat({
    "Normal:" .. bg_hl,
    "NormalFloat:" .. bg_hl,
    "FloatBorder:" .. border_hl,
    "FloatTitle:" .. title_hl,
    "CursorLine:PostingTreeSelected",
  }, ",")
  vim.wo[winid].wrap = false
  vim.wo[winid].number = false
  vim.wo[winid].relativenumber = false
  vim.wo[winid].signcolumn = "no"
  vim.wo[winid].foldcolumn = "0"
  vim.wo[winid].cursorcolumn = false
  vim.wo[winid].cursorline = (pane_name == "sidebar")

  if title_text then
    pcall(vim.api.nvim_win_set_config, winid, {
      title = title_text,
      title_pos = "left",
    })
  end
end

local function open_or_update_win(key, g, opts)
  opts = opts or {}
  if not g then
    if valid_win(wins[key]) then
      pcall(vim.api.nvim_win_close, wins[key], true)
    end
    wins[key] = nil
    return nil
  end

  if not valid_buf(bufs[key]) then
    bufs[key] = M.create_scratch_buf(key, opts.modifiable)
  end

  local cfg = {
    relative = "editor",
    row = g.row,
    col = g.col,
    width = math.max(1, g.width),
    height = math.max(1, g.height),
    style = "minimal",
    border = opts.border or "none",
    zindex = opts.zindex or 45,
    focusable = opts.focusable ~= false,
  }
  if opts.title and opts.border and opts.border ~= "none" then
    cfg.title = opts.title
    cfg.title_pos = "left"
  end

  if valid_win(wins[key]) then
    pcall(vim.api.nvim_win_set_config, wins[key], cfg)
    if vim.api.nvim_win_get_buf(wins[key]) ~= bufs[key] then
      vim.api.nvim_win_set_buf(wins[key], bufs[key])
    end
  else
    wins[key] = vim.api.nvim_open_win(bufs[key], false, cfg)
  end

  return wins[key]
end

---@param pane_titles? table
function M.sync_windows(pane_titles)
  pane_titles = pane_titles or {}
  local st = state.get()
  local geo = M.compute_geometry()

  -- Backdrop
  open_or_update_win("backdrop", { row = 0, col = 0, width = geo.screen.w, height = geo.screen.h }, {
    border = "none",
    zindex = 40,
    focusable = false,
  })
  if valid_win(wins.backdrop) then
    vim.wo[wins.backdrop].winhighlight = "Normal:PostingNormal,NormalFloat:PostingNormal"
  end

  -- Chrome bars
  open_or_update_win("header", geo.header, { border = "none", zindex = 45, focusable = false })
  open_or_update_win("tabs", geo.tabs, { border = "none", zindex = 45, focusable = false })
  open_or_update_win("footer", geo.footer, { border = "none", zindex = 45, focusable = false })

  if valid_win(wins.header) then
    vim.wo[wins.header].winhighlight = "Normal:PostingHeader,NormalFloat:PostingHeader"
  end
  if valid_win(wins.tabs) then
    vim.wo[wins.tabs].winhighlight = "Normal:PostingNormal,NormalFloat:PostingNormal"
  end
  if valid_win(wins.footer) then
    vim.wo[wins.footer].winhighlight = "Normal:PostingFooter,NormalFloat:PostingFooter"
  end

  -- Interactive panes
  open_or_update_win("sidebar", geo.sidebar, {
    border = "rounded",
    zindex = 45,
    title = pane_titles.sidebar or " Collection ",
  })
  apply_win_opts(wins.sidebar, "sidebar", st.focused_pane == "sidebar", pane_titles.sidebar)

  open_or_update_win("url", geo.url, {
    border = "rounded",
    zindex = 45,
    modifiable = true,
    title = pane_titles.url or " URL ",
  })
  apply_win_opts(wins.url, "url", st.focused_pane == "url", pane_titles.url)

  open_or_update_win("request", geo.request, {
    border = "rounded",
    zindex = 45,
    title = pane_titles.request or " Request ",
  })
  apply_win_opts(wins.request, "request", st.focused_pane == "request", pane_titles.request)

  open_or_update_win("response", geo.response, {
    border = "rounded",
    zindex = 45,
    title = pane_titles.response or " Response ",
  })
  apply_win_opts(wins.response, "response", st.focused_pane == "response", pane_titles.response)
end

---@param pane string "sidebar" | "url" | "request" | "response"
function M.focus_pane(pane)
  local st = state.get()
  if not valid_win(wins[pane]) then
    -- Fallback if sidebar hidden or panel collapsed
    pane = valid_win(wins.url) and "url" or "request"
  end
  st.focused_pane = pane
  if valid_win(wins[pane]) then
    vim.api.nvim_set_current_win(wins[pane])
  end
  M.update_focus_borders()
end

function M.update_focus_borders()
  local st = state.get()
  for _, name in ipairs({ "sidebar", "url", "request", "response" }) do
    if valid_win(wins[name]) then
      apply_win_opts(wins[name], name, st.focused_pane == name)
    end
  end
end

---@param key string
---@return integer|nil
function M.get_win(key)
  return valid_win(wins[key]) and wins[key] or nil
end

---@param key string
---@return integer|nil
function M.get_buf(key)
  return valid_buf(bufs[key]) and bufs[key] or nil
end

---@return table<string, integer>
function M.all_wins()
  return wins
end

---@return table<string, integer>
function M.all_bufs()
  return bufs
end

---@param cb fun()
function M.on_resize(cb)
  on_resize_cb = cb
end

function M.open_isolated_tab()
  prev_tab = vim.api.nvim_get_current_tabpage()
  vim.cmd("tabnew")
  posting_tab = vim.api.nvim_get_current_tabpage()
  anchor_buf = M.create_scratch_buf("anchor", false)
  local anchor_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(anchor_win, anchor_buf)
  vim.wo[anchor_win].number = false
  vim.wo[anchor_win].relativenumber = false
  vim.wo[anchor_win].signcolumn = "no"
  vim.wo[anchor_win].statusline = " "
end

function M.setup_autocmds()
  if augroup then
    pcall(vim.api.nvim_del_augroup_by_id, augroup)
  end
  augroup = vim.api.nvim_create_augroup("PostingTUI", { clear = true })

  vim.api.nvim_create_autocmd("VimResized", {
    group = augroup,
    callback = function()
      if state.get().is_open and on_resize_cb then
        vim.schedule(on_resize_cb)
      end
    end,
  })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = augroup,
    callback = function()
      highlights.setup()
      if state.get().is_open and on_resize_cb then
        vim.schedule(on_resize_cb)
      end
    end,
  })

  vim.api.nvim_create_autocmd("TabLeave", {
    group = augroup,
    callback = function()
      if state.get().is_open then
        M.close()
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinEnter", {
    group = augroup,
    callback = function()
      if not state.get().is_open then
        return
      end
      local cur = vim.api.nvim_get_current_win()
      for _, name in ipairs({ "sidebar", "url", "request", "response" }) do
        if wins[name] == cur then
          state.get().focused_pane = name
          M.update_focus_borders()
          return
        end
      end
      -- Allow modal dialogs / command palette / pickers (zindex >= 70)
      local cfg = vim.api.nvim_win_get_config(cur)
      if cfg.relative and cfg.relative ~= "" and (cfg.zindex or 0) >= 70 then
        return
      end
      -- Prevent focus from leaking to background file buffers (e.g. .env behind backdrop)
      vim.schedule(function()
        if not state.get().is_open then
          return
        end
        local now_win = vim.api.nvim_get_current_win()
        local now_cfg = vim.api.nvim_win_get_config(now_win)
        if now_cfg.relative and now_cfg.relative ~= "" and (now_cfg.zindex or 0) >= 70 then
          return
        end
        M.focus_pane(state.get().focused_pane or "url")
      end)
    end,
  })
end

function M.close()
  state.get().is_open = false
  if augroup then
    pcall(vim.api.nvim_del_augroup_by_id, augroup)
    augroup = nil
  end
  for k, winid in pairs(wins) do
    if valid_win(winid) then
      pcall(vim.api.nvim_win_close, winid, true)
    end
    wins[k] = nil
  end
  for k, bufnr in pairs(bufs) do
    if valid_buf(bufnr) then
      pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    end
    bufs[k] = nil
  end
  if posting_tab and vim.api.nvim_tabpage_is_valid(posting_tab) and #vim.api.nvim_list_tabpages() > 1 then
    local tab_nr = vim.api.nvim_tabpage_get_number(posting_tab)
    pcall(vim.cmd, tab_nr .. "tabclose!")
  end
  posting_tab = nil
  if anchor_buf and valid_buf(anchor_buf) then
    pcall(vim.api.nvim_buf_delete, anchor_buf, { force = true })
  end
  anchor_buf = nil
  if prev_tab and vim.api.nvim_tabpage_is_valid(prev_tab) then
    pcall(vim.api.nvim_set_current_tabpage, prev_tab)
  end
  prev_tab = nil
end

return M
