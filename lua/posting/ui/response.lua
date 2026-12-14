-- =============================================================================
-- lua/posting/ui/response.lua
-- Posting Response Panel: Status bar + 4 tabs (Body, Headers, Cookies, Trace)
-- =============================================================================

local state = require("posting.state")
local layout = require("posting.ui.layout")
local highlights = require("posting.ui.highlights")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_response")
local pretty_mode = true

M.TABS = {
  { id = "body", label = "Body" },
  { id = "headers", label = "Headers" },
  { id = "cookies", label = "Cookies" },
  { id = "trace", label = "Trace" },
}

function M.toggle_pretty()
  pretty_mode = not pretty_mode
  M.render()
end

---@param delta integer
function M.cycle_tab(delta)
  local st = state.get()
  local cur_idx = 1
  for i, t in ipairs(M.TABS) do
    if t.id == st.response_tab then
      cur_idx = i
      break
    end
  end
  local next_idx = ((cur_idx - 1 + delta) % #M.TABS) + 1
  st.response_tab = M.TABS[next_idx].id
end

local function format_bytes(n)
  n = tonumber(n) or 0
  if n < 1024 then
    return n .. " B"
  elseif n < 1048576 then
    return string.format("%.2f KB", n / 1024)
  end
  return string.format("%.2f MB", n / 1048576)
end

local function pretty_json(raw)
  if vim.fn.executable("jq") == 1 then
    local res = vim.system({ "jq", "." }, { stdin = raw, text = true }):wait()
    if res.code == 0 and res.stdout and res.stdout ~= "" then
      return res.stdout, true
    end
  end
  local ok, decoded = pcall(vim.json.decode, raw)
  if ok and decoded ~= nil then
    local ok_py, py_out = pcall(function()
      if vim.fn.executable("python3") == 1 then
        local r = vim.system({ "python3", "-m", "json.tool" }, { stdin = raw, text = true }):wait()
        if r.code == 0 then
          return r.stdout
        end
      end
      return nil
    end)
    if ok_py and py_out then
      return py_out, true
    end
  end
  return raw, false
end

local function apply_jq_filter(raw, filter)
  if not filter or filter == "" then
    return raw, nil
  end
  if vim.fn.executable("jq") ~= 1 then
    return raw, "jq executable not found"
  end
  local res = vim.system({ "jq", filter }, { stdin = raw, text = true }):wait()
  if res.code == 0 then
    return res.stdout or "", nil
  end
  return raw, vim.trim(res.stderr or "Invalid jq filter")
end

function M.render()
  local bufnr = layout.get_buf("response")
  local winid = layout.get_win("response")
  if not bufnr or not winid then
    return
  end

  local st = state.get()
  local req = state.active_request()
  local resp = req.response
  local width = vim.api.nvim_win_get_width(winid)

  local lines = {}
  local hls = {}

  -- Row 0: Tabs + Status summary on right
  local tab_parts = { " " }
  local col = 1
  for _, t in ipairs(M.TABS) do
    local badge = ""
    if resp and t.id == "headers" and resp.headers then
      badge = string.format(" (%d)", #resp.headers)
    elseif resp and t.id == "cookies" and resp.cookies then
      badge = string.format(" (%d)", #resp.cookies)
    end
    local lbl = " " .. t.label .. badge .. " "
    table.insert(tab_parts, lbl)
    table.insert(hls, {
      row = 0,
      s = col,
      e = col + #lbl,
      hl = (st.response_tab == t.id) and "PostingSubTabActive" or "PostingSubTabInactive",
    })
    col = col + #lbl + 1
    table.insert(tab_parts, " ")
  end

  local left_str = table.concat(tab_parts, "")
  local right_str = ""
  local status_s, status_e, status_hl
  if req.in_flight_id then
    right_str = " ⏳ Sending... "
    status_hl = "PostingStatus4xx"
    status_s = #left_str + 2
    status_e = status_s + #right_str
  elseif resp then
    local st_badge = resp.error and " ERR "
      or string.format(" %s %s ", tostring(resp.status or 0), tostring(resp.status_text or ""))
    local meta = string.format("  %d ms  •  %s ", math.floor(resp.duration_ms or 0), format_bytes(resp.size_bytes))
    right_str = st_badge .. meta
    status_hl = highlights.status_hl(resp.status)
    local pad = math.max(1, width - vim.fn.strdisplaywidth(left_str) - vim.fn.strdisplaywidth(right_str))
    left_str = left_str .. string.rep(" ", pad)
    status_s = #left_str
    status_e = status_s + #st_badge
    right_str = st_badge .. meta
  end

  table.insert(lines, left_str .. right_str)
  if status_s and status_e then
    table.insert(hls, { row = 0, s = status_s, e = status_e, hl = status_hl })
  end

  table.insert(lines, string.rep("─", math.max(1, width)))
  table.insert(hls, { row = 1, s = 0, e = -1, hl = "PostingBorder" })

  local ft = ""
  if req.in_flight_id then
    table.insert(lines, "")
    table.insert(lines, "  ⏳ Waiting for response... (Press Esc or :PostingCancel to abort)")
    table.insert(hls, { row = 3, s = 0, e = -1, hl = "PostingMeta" })
  elseif not resp then
    table.insert(lines, "")
    table.insert(lines, "  No response yet.")
    table.insert(lines, "  Press Ctrl+J (or F5) to send the request.")
    table.insert(hls, { row = 3, s = 0, e = -1, hl = "PostingMuted" })
    table.insert(hls, { row = 4, s = 0, e = -1, hl = "PostingMuted" })
  elseif resp.error then
    table.insert(lines, "")
    table.insert(lines, "  Request Error:")
    table.insert(hls, { row = 3, s = 0, e = -1, hl = "PostingStatusErr" })
    for _, err_line in ipairs(vim.split(tostring(resp.error), "\n", { plain = true })) do
      table.insert(lines, "  " .. err_line)
    end
  else
    if st.response_tab == "body" then
      local body_text = tostring(resp.raw_body or resp.body or "")
      if st.response_filter and st.response_filter ~= "" then
        local filtered, ferr = apply_jq_filter(body_text, st.response_filter)
        table.insert(lines, "  Filter (jq): " .. st.response_filter .. (ferr and ("  [ERR: " .. ferr .. "]") or ""))
        table.insert(hls, { row = #lines - 1, s = 0, e = -1, hl = ferr and "PostingStatusErr" or "PostingMetaVal" })
        if not ferr then
          body_text = filtered
        end
      end
      local is_json = false
      if pretty_mode and #body_text > 0 then
        local formatted, ok_json = pretty_json(body_text)
        body_text = formatted
        is_json = ok_json
      end
      if is_json then
        ft = "json"
      elseif body_text:match("^%s*<") then
        ft = "html"
      end
      for _, l in ipairs(vim.split(body_text, "\n", { plain = true })) do
        table.insert(lines, l)
      end
    elseif st.response_tab == "headers" then
      if not resp.headers or #resp.headers == 0 then
        table.insert(lines, "  No response headers.")
        table.insert(hls, { row = #lines - 1, s = 0, e = -1, hl = "PostingMuted" })
      else
        for _, h in ipairs(resp.headers) do
          local r = #lines
          table.insert(lines, string.format("  %-28s │ %s", tostring(h.name or ""), tostring(h.value or "")))
          table.insert(hls, { row = r, s = 2, e = 30, hl = "PostingTableKey" })
        end
      end
    elseif st.response_tab == "cookies" then
      if not resp.cookies or #resp.cookies == 0 then
        table.insert(lines, "  No cookies returned in Set-Cookie headers.")
        table.insert(hls, { row = #lines - 1, s = 0, e = -1, hl = "PostingMuted" })
      else
        for _, c in ipairs(resp.cookies) do
          local r = #lines
          table.insert(lines, string.format("  %-24s │ %s", tostring(c.name or ""), tostring(c.value or "")))
          table.insert(hls, { row = r, s = 2, e = 26, hl = "PostingTableKey" })
        end
      end
    elseif st.response_tab == "trace" then
      local t = resp.timings or {}
      local rows = {
        { "Final URL", resp.effective_url or req.url },
        { "HTTP Version", resp.http_version or "HTTP/1.1" },
        { "Remote IP", resp.remote_ip or "-" },
        { "DNS Lookup", string.format("%.1f ms", t.dns_ms or 0) },
        { "TCP Connect", string.format("%.1f ms", t.connect_ms or 0) },
        { "TLS Handshake", string.format("%.1f ms", t.tls_ms or 0) },
        { "TTFB", string.format("%.1f ms", t.ttfb_ms or 0) },
        { "Total Duration", string.format("%.1f ms", resp.duration_ms or 0) },
        { "Redirects", tostring(resp.redirect_count or 0) },
      }
      for _, row in ipairs(rows) do
        local r = #lines
        table.insert(lines, string.format("  %-20s │ %s", row[1], tostring(row[2] or "")))
        table.insert(hls, { row = r, s = 2, e = 22, hl = "PostingTableKey" })
      end
    end
  end

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false

  if ft ~= "" then
    pcall(vim.treesitter.start, bufnr, ft)
  else
    pcall(vim.treesitter.stop, bufnr)
  end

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
