-- =============================================================================
-- lua/posting/ui/request.lua
-- Posting Request Panel: 7 tabs (Headers, Body, Path, Query, Auth, Info, Options)
-- =============================================================================

local state = require("posting.state")
local layout = require("posting.ui.layout")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_request")
local syncing = false
local row_map = {} -- 1-based line -> { kind = ..., idx = ... }

M.TABS = {
  { id = "headers", label = "Headers", jump = "Q" },
  { id = "body", label = "Body", jump = "W" },
  { id = "path", label = "Path", jump = "E" },
  { id = "query", label = "Query", jump = "R" },
  { id = "auth", label = "Auth", jump = "T" },
  { id = "info", label = "Info", jump = "Y" },
  { id = "options", label = "Options", jump = "U" },
}

local BODY_HEADER_LINES = 3

---@return table|nil
function M.get_cursor_row_info()
  local winid = layout.get_win("request")
  if not winid then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(winid)[1]
  return row_map[row]
end

---@param delta integer
function M.cycle_tab(delta)
  local st = state.get()
  local cur_idx = 1
  for i, t in ipairs(M.TABS) do
    if t.id == st.request_tab then
      cur_idx = i
      break
    end
  end
  local next_idx = ((cur_idx - 1 + delta) % #M.TABS) + 1
  st.request_tab = M.TABS[next_idx].id
end

function M.attach_body_listener()
  local bufnr = layout.get_buf("request")
  if not bufnr or vim.b[bufnr].posting_attached then
    return
  end
  vim.b[bufnr].posting_attached = true
  vim.api.nvim_buf_attach(bufnr, false, {
    on_lines = function()
      if syncing or not state.get().is_open then
        return
      end
      local st = state.get()
      local req = state.active_request()
      if st.request_tab ~= "body" or req.body.mode ~= "raw" then
        return
      end
      vim.schedule(function()
        if syncing or not vim.api.nvim_buf_is_valid(bufnr) then
          return
        end
        if state.get().request_tab ~= "body" then
          return
        end
        local all_lines = vim.api.nvim_buf_get_lines(bufnr, BODY_HEADER_LINES, -1, false)
        local raw = table.concat(all_lines, "\n")
        if req.body.raw ~= raw then
          req.body.raw = raw
          req.dirty = true
        end
      end)
    end,
  })
end

local function render_kv_table(lines, hls, items, empty_hint)
  if #items == 0 then
    table.insert(lines, "  " .. empty_hint)
    table.insert(hls, { row = #lines - 1, s = 0, e = -1, hl = "PostingMuted" })
    return
  end
  for i, item in ipairs(items) do
    local enabled = item.enabled ~= false
    local chk = enabled and "[✓]" or "[ ]"
    local k = tostring(item.name or "")
    local v = tostring(item.value or "")
    local line = string.format("  %s  %-24s │ %s", chk, k, v)
    local r = #lines
    table.insert(lines, line)
    row_map[r + 1] = { kind = "kv", idx = i, item = item }
    table.insert(hls, {
      row = r,
      s = 2,
      e = 2 + #chk,
      hl = enabled and "PostingTableCheck" or "PostingTableUncheck",
    })
    table.insert(hls, {
      row = r,
      s = 2 + #chk + 2,
      e = 2 + #chk + 2 + 24,
      hl = enabled and "PostingTableKey" or "PostingDisabled",
    })
  end
end

function M.render()
  local bufnr = layout.get_buf("request")
  local winid = layout.get_win("request")
  if not bufnr or not winid then
    return
  end

  local st = state.get()
  local req = state.active_request()
  local width = vim.api.nvim_win_get_width(winid)
  row_map = {}

  local lines = {}
  local hls = {}

  -- Row 0: Sub-tab bar
  local tab_parts = { " " }
  local col = 1
  for _, t in ipairs(M.TABS) do
    local count_badge = ""
    if t.id == "headers" and #req.headers > 0 then
      count_badge = string.format(" (%d)", #req.headers)
    elseif t.id == "query" and #req.params > 0 then
      count_badge = string.format(" (%d)", #req.params)
    elseif t.id == "path" and #req.path_params > 0 then
      count_badge = string.format(" (%d)", #req.path_params)
    end
    local lbl = " " .. t.label .. count_badge .. " "
    local s_col = col
    local e_col = s_col + #lbl
    table.insert(tab_parts, lbl)
    table.insert(hls, {
      row = 0,
      s = s_col,
      e = e_col,
      hl = (st.request_tab == t.id) and "PostingSubTabActive" or "PostingSubTabInactive",
    })
    col = e_col + 1
    table.insert(tab_parts, " ")
  end
  table.insert(lines, table.concat(tab_parts, ""))
  table.insert(lines, string.rep("─", math.max(1, width)))
  table.insert(hls, { row = 1, s = 0, e = -1, hl = "PostingBorder" })

  local editable = false
  local body_ft = ""

  if st.request_tab == "headers" then
    table.insert(lines, "  Enabled  Name                     │ Value   (a: add, e: edit K/V, K/V: one, d: del, M-r: toggle)")
    table.insert(hls, { row = 2, s = 0, e = -1, hl = "PostingMeta" })
    render_kv_table(lines, hls, req.headers, "No headers. Press 'a' to add a header.")
  elseif st.request_tab == "query" then
    table.insert(lines, "  Enabled  Parameter                │ Value   (a: add, e: edit K/V, K/V: one, d: del, M-r: toggle)")
    table.insert(hls, { row = 2, s = 0, e = -1, hl = "PostingMeta" })
    render_kv_table(lines, hls, req.params, "No query parameters. Press 'a' to add one.")
  elseif st.request_tab == "path" then
    table.insert(lines, "  Path Parameter                    │ Value   (auto-detected from URL :param / {param})")
    table.insert(hls, { row = 2, s = 0, e = -1, hl = "PostingMeta" })
    if #req.path_params == 0 then
      table.insert(lines, "  No path parameters in URL (e.g. /users/:id or /users/{id}).")
      table.insert(hls, { row = #lines - 1, s = 0, e = -1, hl = "PostingMuted" })
    else
      for i, p in ipairs(req.path_params) do
        local r = #lines
        table.insert(lines, string.format("  :%-30s │ %s", tostring(p.name or ""), tostring(p.value or "")))
        row_map[r + 1] = { kind = "path", idx = i, item = p }
        table.insert(hls, { row = r, s = 2, e = 33, hl = "PostingTableKey" })
      end
    end
  elseif st.request_tab == "body" then
    local mode = req.body.mode or "none"
    local ct = req.body.content_type or "application/json"
    table.insert(lines, string.format("  Mode: [%s]  Type: [%s]   (m: cycle mode, t: content-type)", mode, ct))
    table.insert(hls, { row = 2, s = 0, e = -1, hl = "PostingMeta" })
    if mode == "none" then
      table.insert(lines, "")
      table.insert(lines, "  No request body. Press 'm' to switch to raw / form / urlencoded.")
      table.insert(hls, { row = 4, s = 0, e = -1, hl = "PostingMuted" })
    elseif mode == "raw" then
      editable = true
      if ct:find("json") then
        body_ft = "json"
      elseif ct:find("xml") or ct:find("html") then
        body_ft = "html"
      end
      local raw_lines = vim.split(req.body.raw or "", "\n", { plain = true })
      if #raw_lines == 0 then
        raw_lines = { "" }
      end
      for _, l in ipairs(raw_lines) do
        table.insert(lines, l)
      end
    else
      -- form or urlencoded
      render_kv_table(lines, hls, req.body.form or {}, "No form fields. Press 'a' to add a field.")
    end
  elseif st.request_tab == "auth" then
    local atype = req.auth.type or "none"
    table.insert(lines, string.format("  Auth Type: [%s]   (m: cycle type, e: edit field)", atype))
    table.insert(hls, { row = 2, s = 0, e = -1, hl = "PostingMeta" })
    if atype == "none" then
      table.insert(lines, "  No authentication configured. Press 'm' to select Bearer, Basic, or Custom.")
      table.insert(hls, { row = 3, s = 0, e = -1, hl = "PostingMuted" })
    elseif atype == "bearer" then
      local r = #lines
      table.insert(lines, "  Token │ " .. (req.auth.bearer.token ~= "" and "•••••••• (press 'e' to edit)" or "<empty>"))
      row_map[r + 1] = { kind = "auth", field = "bearer.token" }
      table.insert(hls, { row = r, s = 2, e = 7, hl = "PostingTableKey" })
    elseif atype == "basic" then
      local r1 = #lines
      table.insert(lines, "  Username │ " .. tostring(req.auth.basic.username or ""))
      row_map[r1 + 1] = { kind = "auth", field = "basic.username" }
      table.insert(hls, { row = r1, s = 2, e = 10, hl = "PostingTableKey" })
      local r2 = #lines
      table.insert(lines, "  Password │ " .. (req.auth.basic.password ~= "" and "••••••••" or "<empty>"))
      row_map[r2 + 1] = { kind = "auth", field = "basic.password" }
      table.insert(hls, { row = r2, s = 2, e = 10, hl = "PostingTableKey" })
    elseif atype == "custom" then
      local r1 = #lines
      table.insert(lines, "  Header │ " .. tostring(req.auth.custom.header or "X-API-Key"))
      row_map[r1 + 1] = { kind = "auth", field = "custom.header" }
      table.insert(hls, { row = r1, s = 2, e = 8, hl = "PostingTableKey" })
      local r2 = #lines
      table.insert(lines, "  Value  │ " .. (req.auth.custom.value ~= "" and "••••••••" or "<empty>"))
      row_map[r2 + 1] = { kind = "auth", field = "custom.value" }
      table.insert(hls, { row = r2, s = 2, e = 8, hl = "PostingTableKey" })
    end
  elseif st.request_tab == "info" then
    table.insert(lines, "  Request Metadata   (press 'e' on a field to edit)")
    table.insert(hls, { row = 2, s = 0, e = -1, hl = "PostingMeta" })
    local r1 = #lines
    table.insert(lines, "  Name        │ " .. tostring(req.name or "Untitled"))
    row_map[r1 + 1] = { kind = "info", field = "name" }
    local r2 = #lines
    table.insert(lines, "  Description │ " .. tostring(req.description or ""))
    row_map[r2 + 1] = { kind = "info", field = "description" }
    table.insert(lines, "  File        │ " .. tostring(req.file_path or "<unsaved>"))
  elseif st.request_tab == "options" then
    table.insert(lines, "  Request Options   (press <CR> or 'e' to toggle/edit)")
    table.insert(hls, { row = 2, s = 0, e = -1, hl = "PostingMeta" })
    local opt_rows = {
      { key = "follow_redirects", label = "Follow Redirects", val = tostring(req.options.follow_redirects ~= false) },
      { key = "verify_ssl", label = "Verify SSL/TLS", val = tostring(req.options.verify_ssl ~= false) },
      { key = "substitute_variables", label = "Substitute Body Variables", val = tostring(req.options.substitute_variables ~= false) },
      { key = "timeout", label = "Timeout (seconds)", val = tostring(req.options.timeout or 30) },
      { key = "proxy", label = "HTTP Proxy", val = tostring(req.options.proxy or "") },
    }
    for _, o in ipairs(opt_rows) do
      local r = #lines
      table.insert(lines, string.format("  %-26s │ %s", o.label, o.val))
      row_map[r + 1] = { kind = "option", key = o.key }
      table.insert(hls, { row = r, s = 2, e = 28, hl = "PostingTableKey" })
    end
  end

  syncing = true
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = editable
  if body_ft ~= "" then
    pcall(vim.treesitter.start, bufnr, body_ft)
  else
    pcall(vim.treesitter.stop, bufnr)
  end

  -- Strict mode guard: only allow Visual mode in Body (raw) tab
  local v_rhs = editable and false or "<Nop>"
  for _, vkey in ipairs({ "v", "V", "<C-v>" }) do
    if editable then
      pcall(vim.keymap.del, "n", vkey, { buffer = bufnr })
    else
      vim.keymap.set("n", vkey, v_rhs, { buffer = bufnr, silent = true, nowait = true })
    end
  end

  syncing = false

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for _, h in ipairs(hls) do
    local line_str = lines[h.row + 1] or ""
    local end_col = h.e == -1 and #line_str or math.min(h.e, #line_str)
    if h.s < end_col then
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, h.row, h.s, {
        end_col = end_col,
        hl_group = h.hl,
      })
    end
  end
end

return M
