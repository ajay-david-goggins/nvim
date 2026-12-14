-- =============================================================================
-- lua/postman/ui/layout.lua
-- Adaptive Split/Float Window Manager & E95-Safe Buffer Lifecycle
-- (Level 4 -> config)
-- =============================================================================

local config = require("postman.config")

local M = {}

M.LAYOUTS = { "auto", "split-vertical", "split-horizontal", "float", "compact" }
M.VALID_LAYOUTS = {
  auto = true,
  ["split-vertical"] = true,
  ["split-horizontal"] = true,
  float = true,
  compact = true,
}

local panels = {}
local name_seq = 0

---@return string
function M.get_layout()
  local ui_cfg = config.get().ui or {}
  return ui_cfg.layout or "auto"
end

---@param layout_name string
---@return boolean, table|string
function M.set_layout(layout_name)
  if type(layout_name) ~= "string" or not M.VALID_LAYOUTS[layout_name] then
    return false, "Invalid layout '" .. tostring(layout_name) .. "' (expected: " .. table.concat(M.LAYOUTS, ", ") .. ")"
  end
  local cfg = config.get()
  cfg.ui = cfg.ui or {}
  cfg.ui.layout = layout_name
  return true, M.resolve_layout({ layout = layout_name })
end

---@return string, table
function M.cycle_layout()
  local cur = M.get_layout()
  local next_layout = M.LAYOUTS[1]
  for i, name in ipairs(M.LAYOUTS) do
    if name == cur then
      next_layout = M.LAYOUTS[(i % #M.LAYOUTS) + 1]
      break
    end
  end
  M.set_layout(next_layout)
  return next_layout, M.resolve_layout({ layout = next_layout })
end

---@return boolean
function M.is_workspace_open()
  local s = panels.studio
  local r = panels.response
  return (s ~= nil and M.is_valid_win(s.winid)) or (r ~= nil and M.is_valid_win(r.winid))
end

---@return integer
local function find_normal_win()
  local cur = vim.api.nvim_get_current_win()
  if M.is_valid_win(cur) then
    local wcfg = vim.api.nvim_win_get_config(cur)
    if not wcfg.relative or wcfg.relative == "" then
      return cur
    end
  end
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    local wcfg = vim.api.nvim_win_get_config(winid)
    if not wcfg.relative or wcfg.relative == "" then
      return winid
    end
  end
  return 0
end

---@param bufnr any
---@return boolean
function M.is_valid_buf(bufnr)
  return type(bufnr) == "number" and vim.api.nvim_buf_is_valid(bufnr)
end

---@param winid any
---@return boolean
function M.is_valid_win(winid)
  return type(winid) == "number" and vim.api.nvim_win_is_valid(winid)
end

--- Escape `%` characters so arbitrary strings are safe inside `winbar` / statusline
---@param text any
---@return string
function M.escape_statusline(text)
  return (tostring(text or ""):gsub("%%", "%%%%"))
end

--- Resolve effective layout mode and geometry constraints from config + terminal size
---@param opts? { layout?: string, compact_columns?: integer, columns?: integer, lines?: integer, border?: string|table }
---@return table
function M.resolve_layout(opts)
  opts = opts or {}
  local cfg = config.get()
  local ui_cfg = cfg.ui or {}

  local requested = opts.layout or ui_cfg.layout or "auto"
  local compact_columns = opts.compact_columns or ui_cfg.compact_columns or 110
  local columns = opts.columns or vim.o.columns
  local lines = opts.lines or vim.o.lines
  local border = opts.border or ui_cfg.border or "rounded"

  local mode
  if requested == "auto" then
    mode = (columns >= compact_columns) and "split-vertical" or "split-horizontal"
  elseif requested == "compact" then
    mode = "split-horizontal"
  elseif requested == "split-vertical" or requested == "split-horizontal" or requested == "float" then
    mode = requested
  else
    mode = (columns >= compact_columns) and "split-vertical" or "split-horizontal"
  end

  local compact = (columns < compact_columns) or (requested == "compact")

  return {
    mode = mode,
    requested = requested,
    compact = compact,
    columns = columns,
    lines = lines,
    compact_columns = compact_columns,
    border = border,
  }
end

--- Apply non-file buffer options so global auto-save autocmds never write UI buffers to disk
---@param bufnr integer
---@param opts? { filetype?: string, modifiable?: boolean, buflisted?: boolean }
function M.apply_safe_buffer_opts(bufnr, opts)
  if not M.is_valid_buf(bufnr) then
    return
  end
  opts = opts or {}
  vim.bo[bufnr].buftype = "nofile"
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].swapfile = false
  vim.bo[bufnr].buflisted = (opts.buflisted == true)
  if opts.modifiable ~= nil then
    vim.bo[bufnr].modifiable = opts.modifiable
  end
  if type(opts.filetype) == "string" and opts.filetype ~= "" then
    vim.bo[bufnr].filetype = opts.filetype
  end
end

---@param bufnr integer
---@param base_name string
local function assign_unique_name(bufnr, base_name)
  if type(base_name) ~= "string" or base_name == "" then
    return
  end
  local ok = pcall(vim.api.nvim_buf_set_name, bufnr, base_name)
  if ok then
    return
  end
  for _ = 1, 32 do
    name_seq = name_seq + 1
    local candidate = string.format("%s #%d", base_name, name_seq)
    if pcall(vim.api.nvim_buf_set_name, bufnr, candidate) then
      return
    end
  end
end

--- Set buffer-local keymaps using Neovim v0.13 `{ buf = bufnr }` option
---@param bufnr integer
---@param mappings table[]
function M.set_keymaps(bufnr, mappings)
  if not M.is_valid_buf(bufnr) or type(mappings) ~= "table" then
    return
  end
  for _, m in ipairs(mappings) do
    local mode = m.mode or m[1] or "n"
    local lhs = m.lhs or m[2]
    local rhs = m.rhs or m[3]
    local desc = m.desc or m[4]
    if lhs and rhs then
      vim.keymap.set(mode, lhs, rhs, {
        buf = bufnr,
        silent = true,
        nowait = m.nowait ~= false,
        desc = desc,
      })
    end
  end
end

--- Safely update a window's winbar
---@param winid integer
---@param text string|nil
function M.set_winbar(winid, text)
  if not M.is_valid_win(winid) then
    return
  end
  pcall(function()
    vim.wo[winid].winbar = text or ""
  end)
end

---@param role string
---@param bufnr integer
---@param winid integer
---@param on_wipe? fun(bufnr: integer)
---@param resolved? table
local function attach_lifecycle(role, bufnr, winid, on_wipe, resolved)
  local existing = panels[role]
  if existing and existing.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, existing.augroup)
  end

  local augroup = vim.api.nvim_create_augroup(string.format("PostmanUILayout_%s_%d", role, bufnr), { clear = true })
  panels[role] = {
    role = role,
    bufnr = bufnr,
    winid = winid,
    mode = resolved and resolved.mode or nil,
    requested = resolved and resolved.requested or nil,
    compact = resolved and resolved.compact or false,
    on_wipe = on_wipe,
    augroup = augroup,
  }

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = augroup,
    buf = bufnr,
    once = true,
    callback = function()
      local rec = panels[role]
      if rec and rec.bufnr == bufnr then
        local cb = rec.on_wipe
        panels[role] = nil
        if type(cb) == "function" then
          pcall(cb, bufnr)
        end
      end
      pcall(vim.api.nvim_del_augroup_by_id, augroup)
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = augroup,
    pattern = tostring(winid),
    once = true,
    callback = function()
      local rec = panels[role]
      if rec and rec.winid == winid then
        rec.winid = nil
        if M.is_valid_buf(bufnr) and #vim.fn.win_findbuf(bufnr) == 0 then
          local cb = rec.on_wipe
          panels[role] = nil
          if type(cb) == "function" then
            pcall(cb, bufnr)
          end
          pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
        end
      end
    end,
  })
end

---@param resolved table
---@param opts table
---@return table
local function build_float_config(resolved, opts)
  local max_w = math.max(20, resolved.columns - 4)
  local max_h = math.max(6, resolved.lines - 4)

  local width = opts.width or math.floor(resolved.columns * (opts.width_ratio or 0.80))
  local height = opts.height or math.floor(resolved.lines * (opts.height_ratio or 0.78))
  width = math.max(20, math.min(width, max_w))
  height = math.max(6, math.min(height, max_h))

  local row = opts.row
  if row == nil then
    row = math.max(0, math.floor((resolved.lines - height) / 2) - 1)
  end
  local col = opts.col
  if col == nil then
    col = math.max(0, math.floor((resolved.columns - width) / 2))
  end

  row = math.max(0, math.min(row, math.max(0, resolved.lines - height - 1)))
  col = math.max(0, math.min(col, math.max(0, resolved.columns - width)))

  local win_cfg = {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = opts.style or "minimal",
    border = resolved.border,
  }

  if type(opts.title) == "string" and opts.title ~= "" then
    win_cfg.title = opts.title
    win_cfg.title_pos = opts.title_pos or "center"
  end

  return win_cfg
end

---@param winid integer
---@param resolved table
---@param opts table
local function apply_window_opts(winid, resolved, opts)
  if not M.is_valid_win(winid) then
    return
  end
  local is_float = (resolved.mode == "float")
  if opts.number ~= nil then
    vim.wo[winid].number = opts.number
  else
    vim.wo[winid].number = not is_float
  end
  vim.wo[winid].relativenumber = false
  vim.wo[winid].wrap = (opts.wrap == true)
  vim.wo[winid].signcolumn = opts.signcolumn or "no"
  vim.wo[winid].foldenable = false
  vim.wo[winid].cursorline = (opts.cursorline == true)
  if opts.winfixbuf ~= nil then
    pcall(function()
      vim.wo[winid].winfixbuf = opts.winfixbuf
    end)
  end
end

--- Open or reuse a managed UI panel by `role`
---@param role string
---@param opts? table
---@return integer, integer, table
function M.open_panel(role, opts)
  opts = opts or {}
  local resolved = M.resolve_layout(opts)
  local existing = panels[role]

  if existing and opts.reuse ~= false then
    if
      M.is_valid_win(existing.winid)
      and M.is_valid_buf(existing.bufnr)
      and existing.mode == resolved.mode
      and existing.compact == resolved.compact
    then
      if resolved.mode == "float" and opts.reconfigure_float then
        pcall(vim.api.nvim_win_set_config, existing.winid, build_float_config(resolved, opts))
      end
      if opts.enter ~= false then
        vim.api.nvim_set_current_win(existing.winid)
      end
      if opts.on_wipe then
        existing.on_wipe = opts.on_wipe
      end
      existing.requested = resolved.requested
      M.apply_safe_buffer_opts(existing.bufnr, opts)
      apply_window_opts(existing.winid, resolved, opts)
      return existing.bufnr, existing.winid, resolved
    end
  end

  -- Clean up any stale or mode-changed state for this role before recreating
  if existing then
    M.close_panel(role)
  end

  local bufnr = vim.api.nvim_create_buf(false, true)
  M.apply_safe_buffer_opts(bufnr, opts)
  assign_unique_name(bufnr, opts.name or string.format("[Postman %s]", role))

  local winid
  local enter = (opts.enter ~= false)

  if resolved.mode == "float" then
    local float_cfg = build_float_config(resolved, opts)
    winid = vim.api.nvim_open_win(bufnr, enter, float_cfg)
  elseif resolved.mode == "split-vertical" then
    local anchor_win = M.is_valid_win(opts.anchor_win) and opts.anchor_win or find_normal_win()
    local split_dir = opts.split_dir or "right"
    local max_w = math.max(20, resolved.columns - 10)
    local target_w = opts.width or math.floor(resolved.columns * (opts.width_ratio or 0.48))
    target_w = math.max(20, math.min(target_w, max_w))

    winid = vim.api.nvim_open_win(bufnr, enter, {
      split = split_dir,
      win = anchor_win,
      width = target_w,
    })
    pcall(vim.api.nvim_win_resize, winid, target_w, -1)
  else
    -- split-horizontal / compact
    local anchor_win = M.is_valid_win(opts.anchor_win) and opts.anchor_win or find_normal_win()
    local split_dir = opts.split_dir or "below"
    local max_h = math.max(5, resolved.lines - 5)
    local default_ratio = resolved.compact and 0.36 or 0.44
    local target_h = opts.height or math.floor(resolved.lines * (opts.height_ratio or default_ratio))
    target_h = math.max(5, math.min(target_h, max_h))

    winid = vim.api.nvim_open_win(bufnr, enter, {
      split = split_dir,
      win = anchor_win,
      height = target_h,
    })
    pcall(vim.api.nvim_win_resize, winid, -1, target_h)
  end

  apply_window_opts(winid, resolved, opts)
  attach_lifecycle(role, bufnr, winid, opts.on_wipe, resolved)

  return bufnr, winid, resolved
end

--- Open coordinated Studio + Response workspace panes adaptively for current terminal dimensions
---@param opts? table
---@return { studio: { bufnr: integer, winid: integer }, response: { bufnr: integer, winid: integer }, layout: table }
function M.open_workspace_panes(opts)
  opts = opts or {}
  local resolved = M.resolve_layout(opts)

  local cur_studio = panels.studio
  local cur_resp = panels.response
  local mode_changed = (cur_studio and (cur_studio.mode ~= resolved.mode or cur_studio.compact ~= resolved.compact))
    or (cur_resp and (cur_resp.mode ~= resolved.mode or cur_resp.compact ~= resolved.compact))
  if mode_changed or opts.force_reopen then
    local norm_win = find_normal_win()
    if
      M.is_valid_win(norm_win)
      and norm_win ~= (cur_studio and cur_studio.winid)
      and norm_win ~= (cur_resp and cur_resp.winid)
    then
      pcall(vim.api.nvim_set_current_win, norm_win)
    end
    M.close_workspace()
  end

  local studio_buf, studio_win
  local resp_buf, resp_win
  local shared_dims = {
    columns = opts.columns,
    lines = opts.lines,
    compact_columns = opts.compact_columns,
    border = opts.border,
  }

  if resolved.mode == "float" then
    local usable_w = math.max(44, resolved.columns - 4)
    local usable_h = math.max(12, resolved.lines - 4)
    if resolved.compact then
      local half_h = math.max(6, math.floor((usable_h - 2) / 2))
      studio_buf, studio_win = M.open_panel(
        "studio",
        vim.tbl_extend("force", shared_dims, {
          layout = "float",
          name = "[Postman Request Studio]",
          title = " Request Studio ",
          width = usable_w,
          height = half_h,
          row = 1,
          col = 2,
          reconfigure_float = true,
          enter = true,
        })
      )
      resp_buf, resp_win = M.open_panel(
        "response",
        vim.tbl_extend("force", shared_dims, {
          layout = "float",
          name = "[Postman Response]",
          title = " Response ",
          width = usable_w,
          height = usable_h - half_h - 2,
          row = half_h + 3,
          col = 2,
          reconfigure_float = true,
          enter = false,
        })
      )
    else
      local left_w = math.floor((usable_w - 3) * 0.48)
      local right_w = usable_w - left_w - 3
      studio_buf, studio_win = M.open_panel(
        "studio",
        vim.tbl_extend("force", shared_dims, {
          layout = "float",
          name = "[Postman Request Studio]",
          title = " Request Studio ",
          width = left_w,
          height = usable_h,
          row = 1,
          col = 2,
          reconfigure_float = true,
          enter = true,
        })
      )
      resp_buf, resp_win = M.open_panel(
        "response",
        vim.tbl_extend("force", shared_dims, {
          layout = "float",
          name = "[Postman Response]",
          title = " Response ",
          width = right_w,
          height = usable_h,
          row = 1,
          col = left_w + 4,
          reconfigure_float = true,
          enter = false,
        })
      )
    end
  elseif resolved.mode == "split-vertical" then
    local pane_w = math.max(30, math.floor(resolved.columns * 0.40))
    studio_buf, studio_win = M.open_panel(
      "studio",
      vim.tbl_extend("force", shared_dims, {
        layout = "split-vertical",
        split_dir = "right",
        width = pane_w,
        name = "[Postman Request Studio]",
        enter = true,
      })
    )
    resp_buf, resp_win = M.open_panel(
      "response",
      vim.tbl_extend("force", shared_dims, {
        layout = "split-vertical",
        split_dir = "right",
        anchor_win = studio_win,
        width = pane_w,
        name = "[Postman Response]",
        enter = false,
      })
    )
  else
    local ratio = resolved.compact and 0.34 or 0.38
    local pane_h = math.max(6, math.floor((resolved.lines - 4) * ratio))
    studio_buf, studio_win = M.open_panel(
      "studio",
      vim.tbl_extend("force", shared_dims, {
        layout = resolved.requested == "compact" and "compact" or "split-horizontal",
        split_dir = "below",
        height = pane_h,
        name = "[Postman Request Studio]",
        enter = true,
      })
    )
    resp_buf, resp_win = M.open_panel(
      "response",
      vim.tbl_extend("force", shared_dims, {
        layout = resolved.requested == "compact" and "compact" or "split-horizontal",
        split_dir = "below",
        anchor_win = studio_win,
        height = pane_h,
        name = "[Postman Response]",
        enter = false,
      })
    )
  end

  if M.is_valid_win(studio_win) then
    vim.api.nvim_set_current_win(studio_win)
  end

  return {
    studio = { bufnr = studio_buf, winid = studio_win },
    response = { bufnr = resp_buf, winid = resp_win },
    layout = resolved,
  }
end

--- Return tracked panel record `{ bufnr, winid, role }` if present
---@param role string
---@return table|nil
function M.get_panel(role)
  return panels[role]
end

--- Close a specific managed panel and wipe its buffer cleanly
---@param role string
function M.close_panel(role)
  local rec = panels[role]
  if not rec then
    return
  end
  panels[role] = nil
  if rec.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, rec.augroup)
  end
  local bufnr = rec.bufnr
  local winid = rec.winid
  local cb = rec.on_wipe

  if M.is_valid_win(winid) then
    pcall(vim.api.nvim_win_close, winid, true)
  end
  if type(cb) == "function" and M.is_valid_buf(bufnr) then
    pcall(cb, bufnr)
  end
  if M.is_valid_buf(bufnr) then
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end
end

--- Close workspace panels (`studio` and `response`)
function M.close_workspace()
  M.close_panel("response")
  M.close_panel("studio")
end

--- Close all managed Postman UI panels
function M.close_all()
  local roles = vim.tbl_keys(panels)
  for _, role in ipairs(roles) do
    M.close_panel(role)
  end
end

return M
