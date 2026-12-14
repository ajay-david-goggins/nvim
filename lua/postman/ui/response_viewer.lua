-- =============================================================================
-- lua/postman/ui/response_viewer.lua
-- 6-Tab Adaptive Response Viewer, Search (Buffer + Raw) & JSONPath Inspector
-- (Level 6 -> config, ui/layout, utils/treesitter, utils/json, utils/redact,
--  env, runner)
-- =============================================================================

local config = require("postman.config")
local layout = require("postman.ui.layout")
local treesitter = require("postman.utils.treesitter")
local json = require("postman.utils.json")
local redact = require("postman.utils.redact")
local env = require("postman.env")
local runner = require("postman.runner")

local M = {
  current_tab = "body",
  last_rendered = nil,
}

M.TABS = {
  { key = "1", id = "body", label = "Body" },
  { key = "2", id = "headers", label = "Headers" },
  { key = "3", id = "cookies", label = "Cookies" },
  { key = "4", id = "request", label = "Request" },
  { key = "5", id = "timeline", label = "Timeline" },
  { key = "6", id = "raw", label = "Raw" },
}

local TAB_ALIASES = {
  response = "body",
  body = "body",
  headers = "headers",
  cookies = "cookies",
  request = "request",
  timeline = "timeline",
  raw = "raw",
}

local SEARCH_NS = vim.api.nvim_create_namespace("postman_response_search")

local callbacks = {
  on_open_studio = nil,
  on_extract_var = nil,
  on_execute = nil,
  on_cancel = nil,
  on_layout_change = nil,
}

local search_state = {
  query = "",
  buffer_matches = {},
  raw_matches = {},
  total_matches = 0,
  cursor_idx = 0,
}

--- Inject cross-panel callbacks from `postman.ui`
---@param opts? table
function M.configure(opts)
  if type(opts) ~= "table" then
    return
  end
  local keys = { "on_open_studio", "on_extract_var", "on_execute", "on_cancel", "on_layout_change" }
  for _, k in ipairs(keys) do
    if type(opts[k]) == "function" then
      callbacks[k] = opts[k]
    end
  end
end

---@param tab any
---@return string
local function normalize_tab(tab)
  local lower = type(tab) == "string" and tab:lower() or "body"
  return TAB_ALIASES[lower] or "body"
end

---@param bytes number|nil
---@return string
local function format_bytes(bytes)
  if not bytes or bytes <= 0 then
    return "0 B"
  end
  local units = { "B", "KB", "MB", "GB" }
  local i = 1
  local val = bytes
  while val >= 1024 and i < #units do
    val = val / 1024
    i = i + 1
  end
  if i == 1 then
    return string.format("%d B", math.floor(val))
  end
  return string.format("%.2f %s", val, units[i])
end

---@param str any
---@return string
local function sanitize_text(str)
  if type(str) ~= "string" then
    return ""
  end
  return (str:gsub("%z", "\\0"):gsub("\r\n", "\n"):gsub("\r", ""))
end

---@param raw_body string
---@param content_type string
---@return string
local function build_binary_summary(raw_body, content_type)
  local lines = {
    string.format("[Binary Payload: %s (%d bytes)]", format_bytes(#raw_body), #raw_body),
    string.format("Content-Type: %s", (content_type and content_type ~= "") and content_type or "unknown"),
    "",
    "Hex Preview (first 256 bytes):",
  }
  local limit = math.min(#raw_body, 256)
  for offset = 1, limit, 16 do
    local hex_parts = {}
    local ascii_parts = {}
    for j = offset, math.min(offset + 15, limit) do
      local b = raw_body:byte(j)
      table.insert(hex_parts, string.format("%02x", b))
      table.insert(ascii_parts, (b >= 32 and b <= 126) and string.char(b) or ".")
    end
    local pad = string.rep(" ", (16 - #hex_parts) * 3)
    table.insert(
      lines,
      string.format("%04x: %s%s  |%s|", offset - 1, table.concat(hex_parts, " "), pad, table.concat(ascii_parts))
    )
  end
  if #raw_body > 256 then
    table.insert(lines, string.format("... (%d more bytes omitted)", #raw_body - 256))
  end
  return table.concat(lines, "\n")
end

---@param val any
---@return boolean
local function has_redacted_value(val)
  local marker = redact.REDACTED or "[REDACTED]"
  if type(val) == "string" then
    return val:find(marker, 1, true) ~= nil
  end
  if type(val) ~= "table" then
    return false
  end
  for k, v in pairs(val) do
    if has_redacted_value(k) or has_redacted_value(v) then
      return true
    end
  end
  return false
end

---@param resp table
---@param req table
---@return boolean
local function is_redacted_snapshot(resp, req)
  if resp.redacted == true or req.redacted == true then
    return true
  end
  return has_redacted_value(req.auth)
    or has_redacted_value(req.headers)
    or has_redacted_value(req.header_list)
    or has_redacted_value(req.query_params)
    or has_redacted_value(req.urlencoded)
    or has_redacted_value(req.formdata)
    or has_redacted_value(req.body)
    or has_redacted_value(req.formatted_body)
    or has_redacted_value(req.raw_url)
    or has_redacted_value(req.url)
end

---@param resp table
---@param active_tab string
---@param truncated boolean
---@param preview_bytes integer
---@return string
local function build_winbar(resp, active_tab, truncated, preview_bytes)
  local code = tonumber(resp.status_code) or 0
  local status_hl = (code >= 200 and code < 300) and "%#DiagnosticOk#"
    or (code >= 300 and code < 400) and "%#DiagnosticWarn#"
    or "%#DiagnosticError#"

  local time_str = layout.escape_statusline(resp.time_duration or "0ms")
  local size_str = layout.escape_statusline(resp.size_formatted or format_bytes(resp.size_bytes or 0))
  local req = type(resp.request) == "table" and resp.request or {}

  local parts = {
    string.format("%s [%d] %%*", status_hl, code),
    string.format("%s | %s", time_str, size_str),
  }

  if req.tls_insecure == true then
    table.insert(parts, "%#DiagnosticWarn#[TLS INSECURE]%*")
  end

  if truncated or resp.is_truncated then
    local total_bytes = tonumber(resp.size_bytes)
      or (type(resp.raw_body) == "string" and #resp.raw_body)
      or preview_bytes
    table.insert(
      parts,
      string.format(
        "%%#DiagnosticWarn#[Truncated: showing %s of %s]%%*",
        layout.escape_statusline(format_bytes(preview_bytes)),
        layout.escape_statusline(format_bytes(total_bytes))
      )
    )
  end

  local tab_parts = {}
  for _, t in ipairs(M.TABS) do
    local hl = (t.id == active_tab) and "%#TabLineSel#" or "%#TabLine#"
    table.insert(tab_parts, string.format("%s [%s] %s %%*", hl, t.key, t.label))
  end

  return table.concat(parts, " ") .. "  " .. table.concat(tab_parts, " ")
end

---@param resp table
---@param cfg table
---@return string[], string, boolean, integer, boolean
local function render_body_tab(resp, cfg)
  local ui_cfg = cfg.ui or {}
  local large_limit = ui_cfg.large_response_bytes or 524288
  local max_pretty = ui_cfg.max_pretty_bytes or 524288

  if resp.is_binary then
    local text = type(resp.body) == "string" and resp.body or ""
    if text == "" or text:find("%z") then
      text = build_binary_summary(type(resp.raw_body) == "string" and resp.raw_body or text, resp.content_type or "")
    end
    local safe = sanitize_text(text)
    return vim.split(safe, "\n", { plain = true }), "text", false, #safe, false
  end

  local text = type(resp.body) == "string" and resp.body or ""
  if text == "" and type(resp.raw_body) == "string" and resp.raw_body ~= "" then
    text = resp.raw_body
  end

  local ct = tostring(resp.content_type or ""):lower()
  local looks_json = resp.is_json == true or ct:find("json", 1, true) ~= nil or text:match("^%s*[%{%[]") ~= nil

  if looks_json and #text <= max_pretty and not text:find("\n", 1, true) then
    local formatted, ok = json.pretty_format(text, { max_bytes = max_pretty })
    if ok then
      text = formatted
    end
  end

  local safe = sanitize_text(text)
  local truncated = resp.is_truncated == true
  if #safe > large_limit then
    safe = safe:sub(1, large_limit)
    truncated = true
  end

  local ft = "text"
  if looks_json then
    ft = "json"
  elseif ct:find("html", 1, true) then
    ft = "html"
  elseif ct:find("xml", 1, true) then
    ft = "xml"
  end

  local lines = safe ~= "" and vim.split(safe, "\n", { plain = true }) or { "" }
  return lines, ft, truncated, #safe, true
end

---@param resp table
---@return string[], string
local function render_headers_tab(resp)
  local lines = {
    "HTTP Status: " .. sanitize_text(resp.status_line or tostring(resp.status_code or "")),
    string.rep("-", 72),
  }

  if type(resp.header_list) == "table" and #resp.header_list > 0 then
    for _, h in ipairs(resp.header_list) do
      if type(h) == "table" and h.key ~= nil then
        table.insert(lines, string.format("%s: %s", sanitize_text(h.key), sanitize_text(h.value or "")))
      end
    end
  elseif type(resp.headers_raw) == "string" and resp.headers_raw ~= "" then
    for _, hl in ipairs(vim.split(sanitize_text(resp.headers_raw), "\n", { plain = true })) do
      if hl ~= "" then
        table.insert(lines, hl)
      end
    end
  elseif type(resp.headers) == "table" then
    local keys = vim.tbl_keys(resp.headers)
    table.sort(keys)
    for _, k in ipairs(keys) do
      table.insert(lines, string.format("%s: %s", sanitize_text(k), sanitize_text(resp.headers[k] or "")))
    end
  else
    table.insert(lines, "(No headers recorded)")
  end

  return lines, "text"
end

---@param resp table
---@return string[], string
local function render_cookies_tab(resp)
  local cookies = type(resp.cookies) == "table" and resp.cookies or {}
  if #cookies == 0 then
    return {
      "Cookies (Set-Cookie)",
      string.rep("-", 72),
      "(No Set-Cookie headers in response)",
    },
      "text"
  end

  local rows = {
    { "Name", "Value", "Domain", "Path", "HttpOnly", "Secure", "SameSite", "Expires" },
  }
  for _, c in ipairs(cookies) do
    table.insert(rows, {
      sanitize_text(c.name or ""),
      sanitize_text(c.value or ""),
      sanitize_text(c.domain or "-"),
      sanitize_text(c.path or "-"),
      c.http_only and "true" or "false",
      c.secure and "true" or "false",
      sanitize_text(c.same_site or "-"),
      sanitize_text(c.expires or "-"),
    })
  end

  local widths = { 4, 5, 6, 4, 8, 6, 8, 7 }
  for _, r in ipairs(rows) do
    for idx, col_val in ipairs(r) do
      widths[idx] = math.min(40, math.max(widths[idx] or 4, #col_val))
    end
  end

  local function format_row(r)
    local cells = {}
    for idx, col_val in ipairs(r) do
      local w = widths[idx]
      local s = #col_val > w and (col_val:sub(1, w - 1) .. "…") or col_val
      table.insert(cells, s .. string.rep(" ", math.max(0, w - #s)))
    end
    return table.concat(cells, " | ")
  end

  local lines = {
    format_row(rows[1]),
    string.rep("-", #format_row(rows[1])),
  }
  for i = 2, #rows do
    table.insert(lines, format_row(rows[i]))
  end
  return lines, "text"
end

---@param resp table
---@return string[], string
local function render_request_tab(resp)
  local req = type(resp.request) == "table" and resp.request or {}
  local lines = {
    string.format("%s %s", tostring(req.method or "GET"), sanitize_text(req.url or "")),
    string.format(
      "Auth: %s  |  TLS: %s",
      tostring(req.auth_type or "none"),
      req.tls_insecure and "INSECURE (verification disabled)" or "Verified"
    ),
    string.rep("-", 72),
    "Headers:",
  }

  if type(req.header_list) == "table" and #req.header_list > 0 then
    for _, h in ipairs(req.header_list) do
      if type(h) == "table" and h.enabled ~= false then
        table.insert(lines, string.format("  %s: %s", sanitize_text(h.key), sanitize_text(h.value or "")))
      end
    end
  elseif type(req.headers) == "table" and next(req.headers) ~= nil then
    local keys = vim.tbl_keys(req.headers)
    table.sort(keys)
    for _, k in ipairs(keys) do
      table.insert(lines, string.format("  %s: %s", sanitize_text(k), sanitize_text(req.headers[k] or "")))
    end
  else
    table.insert(lines, "  (No headers)")
  end

  table.insert(lines, "")
  table.insert(lines, "Body:")
  local req_body = req.formatted_body or req.body
  if type(req_body) == "string" and req_body ~= "" then
    for _, bl in ipairs(vim.split(sanitize_text(req_body), "\n", { plain = true })) do
      table.insert(lines, bl)
    end
  else
    table.insert(lines, "(No Request Body Sent)")
  end

  return lines, "text"
end

---@param resp table
---@return string[], string
local function render_timeline_tab(resp)
  local tl = type(resp.timeline) == "table" and resp.timeline or {}
  local lines = {
    "Request Timing & Network Breakdown",
    string.rep("-", 72),
    string.format("  DNS Lookup:        %.2f ms", tonumber(tl.dns_ms) or 0),
    string.format("  TCP Connect:       %.2f ms", tonumber(tl.connect_ms) or 0),
    string.format("  TLS Handshake:     %.2f ms", tonumber(tl.tls_ms) or 0),
    string.format("  TTFB (Waiting):    %.2f ms", tonumber(tl.ttfb_ms) or 0),
    string.format("  Content Transfer:  %.2f ms", tonumber(tl.transfer_ms) or 0),
    string.format("  Total Duration:    %.2f ms", tonumber(tl.total_ms) or tonumber(resp.duration_ms) or 0),
    "",
    "Connection & Redirect Metadata",
    string.rep("-", 72),
    string.format("  Redirects:         %d", tonumber(tl.redirect_count) or 0),
    string.format("  Effective URL:     %s", sanitize_text(tl.effective_url or "")),
    string.format(
      "  TLS Verified:      %s (ssl_verify_result=%s)",
      tostring(tl.tls_verified == true),
      tostring(tl.ssl_verify_result ~= nil and tl.ssl_verify_result or "n/a")
    ),
  }

  local hops = type(tl.hops) == "table" and tl.hops or {}
  if #hops > 0 then
    table.insert(lines, "")
    table.insert(lines, string.format("Redirect / Response Hops (%d)", #hops))
    table.insert(lines, string.rep("-", 72))
    for i, hop in ipairs(hops) do
      table.insert(lines, string.format("Hop %d: %s", i, sanitize_text(hop.status_line or "")))
      for _, h in ipairs(hop.headers or {}) do
        table.insert(lines, string.format("  %s: %s", sanitize_text(h.key), sanitize_text(h.value or "")))
      end
    end
  end

  return lines, "text"
end

---@param resp table
---@return string[], string
local function render_raw_tab(resp)
  local raw = type(resp.raw_http) == "string" and resp.raw_http or ""
  if raw == "" then
    return { "(No raw HTTP exchange recorded)" }, "text"
  end
  local safe = sanitize_text(raw)
  return vim.split(safe, "\n", { plain = true }), "text"
end

---@param resp table
---@param active_tab string
---@return string
local function get_copy_text(resp, active_tab)
  if active_tab == "headers" then
    return sanitize_text(resp.headers_raw or "")
  elseif active_tab == "cookies" then
    local lines = render_cookies_tab(resp)
    return table.concat(lines, "\n")
  elseif active_tab == "request" then
    local req = type(resp.request) == "table" and resp.request or {}
    return sanitize_text(req.formatted_body or req.body or "")
  elseif active_tab == "timeline" then
    local lines = render_timeline_tab(resp)
    return table.concat(lines, "\n")
  elseif active_tab == "raw" then
    return sanitize_text(resp.raw_http or "")
  end
  return sanitize_text(resp.body or "")
end

---@param step integer
---@return string
local function cycle_tab_id(step)
  local current = normalize_tab(M.current_tab)
  local idx = 1
  for i, t in ipairs(M.TABS) do
    if t.id == current then
      idx = i
      break
    end
  end
  local next_idx = ((idx - 1 + step) % #M.TABS) + 1
  return M.TABS[next_idx].id
end

--- Clear active search highlights in the Response Viewer buffer
function M.clear_search()
  search_state = {
    query = "",
    buffer_matches = {},
    raw_matches = {},
    total_matches = 0,
    cursor_idx = 0,
  }
  local panel = layout.get_panel("response")
  if panel and layout.is_valid_buf(panel.bufnr) then
    pcall(vim.api.nvim_buf_clear_namespace, panel.bufnr, SEARCH_NS, 0, -1)
  end
end

---@param step integer
function M.jump_search(step)
  local matches = search_state.buffer_matches or {}
  if #matches == 0 then
    if search_state.total_matches > 0 then
      vim.notify(
        string.format(
          "All %d match(es) for '%s' are in the truncated raw_body beyond preview",
          search_state.total_matches,
          search_state.query
        ),
        vim.log.levels.INFO,
        { title = "Postman Search" }
      )
    end
    return
  end
  local panel = layout.get_panel("response")
  if not panel or not layout.is_valid_win(panel.winid) then
    return
  end
  local idx = search_state.cursor_idx or 0
  if idx == 0 then
    idx = step >= 0 and 1 or #matches
  else
    idx = ((idx - 1 + step) % #matches) + 1
  end
  search_state.cursor_idx = idx
  local m = matches[idx]
  pcall(vim.api.nvim_win_set_cursor, panel.winid, { m.lnum + 1, m.col })
end

--- Search across both the Response Viewer buffer preview AND the full `raw_body`
---@param query string
---@param opts? { case_sensitive?: boolean, resp?: table, silent?: boolean, max_raw_matches?: integer }
---@return table
function M.search(query, opts)
  opts = opts or {}
  local resp = opts.resp or M.last_rendered
  local q = type(query) == "string" and query or ""

  if q == "" then
    M.clear_search()
    return {
      query = "",
      total_matches = 0,
      buffer_matches = {},
      raw_matches = {},
      truncated = false,
    }
  end

  local case_sensitive = opts.case_sensitive == true
  local needle = case_sensitive and q or q:lower()
  local max_raw = opts.max_raw_matches or 1000

  local buffer_matches = {}
  local panel = layout.get_panel("response")
  if panel and layout.is_valid_buf(panel.bufnr) then
    pcall(vim.api.nvim_buf_clear_namespace, panel.bufnr, SEARCH_NS, 0, -1)
    local buf_lines = vim.api.nvim_buf_get_lines(panel.bufnr, 0, -1, false)
    for lidx, line in ipairs(buf_lines) do
      local hay = case_sensitive and line or line:lower()
      local pos = 1
      while pos <= #hay do
        local s_idx, e_idx = hay:find(needle, pos, true)
        if not s_idx then
          break
        end
        local lnum = lidx - 1
        local col = s_idx - 1
        local end_col = e_idx
        table.insert(buffer_matches, {
          lnum = lnum,
          col = col,
          end_col = end_col,
          line = lidx,
          text = line,
        })
        pcall(vim.api.nvim_buf_set_extmark, panel.bufnr, SEARCH_NS, lnum, col, {
          end_col = end_col,
          hl_group = "Search",
          priority = 200,
        })
        pos = e_idx + 1
      end
    end
  end

  local raw_matches = {}
  local raw_source = ""
  if type(resp) == "table" then
    raw_source = (type(resp.raw_body) == "string" and resp.raw_body ~= "") and resp.raw_body
      or (type(resp.body) == "string" and resp.body or "")
  end

  local total_raw = 0
  if raw_source ~= "" then
    local hay_raw = case_sensitive and raw_source or raw_source:lower()
    local pos = 1
    local cur_line = 1
    local last_nl_offset = 0
    while pos <= #hay_raw do
      local s_idx, e_idx = hay_raw:find(needle, pos, true)
      if not s_idx then
        break
      end
      total_raw = total_raw + 1
      if #raw_matches < max_raw then
        -- Count newlines between last_nl_offset and s_idx
        local chunk = raw_source:sub(last_nl_offset + 1, s_idx - 1)
        local nl_count = 0
        local last_nl_rel = 0
        for nl in chunk:gmatch("()\n") do
          nl_count = nl_count + 1
          last_nl_rel = nl
        end
        cur_line = cur_line + nl_count
        local line_start = (nl_count > 0) and (last_nl_offset + last_nl_rel) or last_nl_offset
        last_nl_offset = line_start
        local col0 = s_idx - line_start - 1
        local prev_start = math.max(1, s_idx - 20)
        local prev_end = math.min(#raw_source, e_idx + 20)
        local snippet = sanitize_text(raw_source:sub(prev_start, prev_end)):gsub("\n", " ")
        table.insert(raw_matches, {
          offset = s_idx,
          line = cur_line,
          col = col0,
          preview = snippet,
        })
      end
      pos = e_idx + 1
    end
  end

  local truncated = type(resp) == "table" and resp.is_truncated == true or false
  local total_matches = math.max(total_raw, #buffer_matches)

  search_state = {
    query = q,
    buffer_matches = buffer_matches,
    raw_matches = raw_matches,
    total_matches = total_matches,
    cursor_idx = 0,
  }

  if #buffer_matches > 0 then
    M.jump_search(1)
  end

  if not opts.silent then
    if truncated and total_matches > #buffer_matches then
      vim.notify(
        string.format(
          "Search '%s': %d match(es) in full raw_body (%d in truncated buffer preview)",
          q,
          total_matches,
          #buffer_matches
        ),
        vim.log.levels.INFO,
        { title = "Postman Search" }
      )
    else
      vim.notify(
        string.format("Search '%s': %d match(es)", q, total_matches),
        total_matches > 0 and vim.log.levels.INFO or vim.log.levels.WARN,
        { title = "Postman Search" }
      )
    end
  end

  return {
    query = q,
    total_matches = total_matches,
    buffer_matches = buffer_matches,
    raw_matches = raw_matches,
    truncated = truncated,
  }
end

---@param path string
---@return string
local function extract_path_leaf(path)
  local quoted = path:match("%[['\"]([^'\"]+)['\"]%]%s*$")
  if quoted then
    return quoted
  end
  return path:match("[^%.%[%]]+$") or ""
end

---@param path any
---@return boolean
local function is_sensitive_path(path)
  if type(path) ~= "string" then
    return false
  end
  local trimmed = vim.trim(path)
  if trimmed == "" then
    return false
  end

  local i = 1
  local len = #trimmed
  if trimmed:sub(1, 1) == "$" then
    i = 2
    if trimmed:sub(2, 2) == "." then
      i = 3
    end
  end

  while i <= len do
    local ch = trimmed:sub(i, i)
    if ch == "." then
      i = i + 1
    elseif ch == "[" then
      local close = trimmed:find("]", i + 1, true)
      if not close then
        break
      end
      local inner = vim.trim(trimmed:sub(i + 1, close - 1))
      local quoted = inner:match('^"(.*)"$') or inner:match("^'(.*)'$")
      if quoted then
        if redact.is_sensitive_key(quoted) then
          return true
        end
      else
        local idx = tonumber(inner)
        if idx == nil or math.floor(idx) ~= idx then
          if inner ~= "" and redact.is_sensitive_key(inner) then
            return true
          end
        end
      end
      i = close + 1
    else
      local next_delim = trimmed:find("[%.%[]", i)
      local seg = next_delim and trimmed:sub(i, next_delim - 1) or trimmed:sub(i)
      if seg ~= "" and redact.is_sensitive_key(seg) then
        return true
      end
      i = next_delim or (len + 1)
    end
  end

  return false
end

---@param val any
---@param path string
---@return boolean
local function is_jsonpath_result_sensitive(val, path)
  if is_sensitive_path(path) then
    return true
  end
  local secrets = env.get_secret_values()
  if type(val) == "string" then
    for _, s in ipairs(secrets) do
      if s == val or (#s >= redact.MIN_SECRET_LENGTH and val:find(s, 1, true) ~= nil) then
        return true
      end
    end
  elseif type(val) == "table" then
    local encoded = json.encode(val)
    if encoded then
      local red = redact.redact_body(encoded, "application/json", secrets)
      if red ~= encoded then
        return true
      end
    end
  end
  return false
end

--- Evaluate JSONPath against full `raw_body` (via `utils/json.lua`), mask sensitive results,
--- and optionally save into `runtime` or `env` scope (never leaking secrets in `vim.notify`).
---@param path string
---@param opts? { resp?: table, reveal?: boolean, save_var?: { var: string, scope?: "runtime"|"env", confirm_persist?: boolean } }
---@return { ok: boolean, path: string, value: any, display: string, secret: boolean, masked: boolean, saved?: boolean, err?: string }
function M.query_jsonpath(path, opts)
  opts = opts or {}
  local resp = opts.resp or M.last_rendered
  if type(path) ~= "string" or vim.trim(path) == "" then
    return {
      ok = false,
      path = tostring(path or ""),
      display = "",
      secret = false,
      masked = false,
      err = "Empty JSONPath",
    }
  end
  if type(resp) ~= "table" then
    return { ok = false, path = path, display = "", secret = false, masked = false, err = "No active response" }
  end

  local raw_source = (type(resp.raw_body) == "string" and resp.raw_body ~= "") and resp.raw_body or resp.body
  if type(raw_source) ~= "string" or vim.trim(raw_source) == "" then
    return {
      ok = false,
      path = path,
      display = "",
      secret = false,
      masked = false,
      err = "Response body is empty",
    }
  end

  local decoded, derr = json.decode(raw_source)
  if decoded == nil and derr then
    return { ok = false, path = path, display = "", secret = false, masked = false, err = derr }
  end

  local val, xerr = json.extract_path(decoded, path)
  if val == nil then
    return {
      ok = false,
      path = path,
      display = "",
      secret = false,
      masked = false,
      err = xerr or ("Path not found: " .. path),
    }
  end

  local raw_str
  local formatted
  if type(val) == "table" then
    raw_str = json.encode(val) or ""
    local pretty, pok = json.pretty_format(raw_str, { validate = false })
    formatted = pok and pretty or raw_str
  else
    raw_str = tostring(val)
    formatted = raw_str
  end

  local is_secret = is_jsonpath_result_sensitive(val, path)
  local display = formatted
  local masked = false
  if is_secret and opts.reveal ~= true then
    masked = true
    if type(val) == "table" then
      local red = redact.redact_body(raw_str, "application/json", env.get_secret_values()) or redact.MASK
      local pretty_red, pok = json.pretty_format(red, { validate = false })
      display = pok and pretty_red or red
    else
      display = redact.mask_value(raw_str)
    end
  end

  local saved = false
  if type(opts.save_var) == "table" and type(opts.save_var.var) == "string" and vim.trim(opts.save_var.var) ~= "" then
    local var_name = vim.trim(opts.save_var.var)
    local scope = (opts.save_var.scope == "env" or opts.save_var.scope == "environment") and "env" or "runtime"
    local var_secret = is_secret or redact.is_sensitive_key(var_name)

    if scope == "env" and var_secret and opts.save_var.confirm_persist ~= true then
      return {
        ok = false,
        path = path,
        value = masked and display or val,
        display = display,
        secret = true,
        masked = masked,
        saved = false,
        err = "Refused to persist secret variable '" .. var_name .. "' to env file without explicit confirmation",
      }
    end

    env.set_var(var_name, raw_str, scope, { secret = var_secret, silent = true })
    if scope == "env" and env.active_env_file then
      local sok, serr = env.save_env(env.active_env_file, { force = true })
      if not sok then
        return {
          ok = false,
          path = path,
          value = masked and display or val,
          display = display,
          secret = var_secret,
          masked = masked,
          saved = false,
          err = "Failed to save env file: " .. tostring(serr),
        }
      end
    end
    saved = true
  end

  return {
    ok = true,
    path = path,
    value = masked and display or val,
    display = display,
    secret = is_secret,
    masked = masked,
    saved = saved,
  }
end

--- Open interactive JSONPath Inspector float for the active response
---@param resp? table
---@param initial_path? string
function M.open_jsonpath_inspector(resp, initial_path)
  local target_resp = resp or M.last_rendered
  if type(target_resp) ~= "table" then
    vim.notify("No active response to inspect", vim.log.levels.WARN, { title = "Postman JSONPath" })
    return
  end

  local function show_result(path)
    local reveal = false

    local function render_inspector()
      local res = M.query_jsonpath(path, { resp = target_resp, reveal = reveal })
      if not res.ok then
        vim.notify("JSONPath error: " .. tostring(res.err), vim.log.levels.WARN, { title = "Postman JSONPath" })
        return
      end

      local lines = {
        "JSONPath: " .. path .. (res.secret and "  [sensitive]" or ""),
        "Keys: s Save Runtime  |  S Save Env  |  R Toggle Reveal  |  / New Query  |  q Close",
        string.rep("-", 72),
      }
      for _, l in ipairs(vim.split(sanitize_text(res.display), "\n", { plain = true })) do
        table.insert(lines, l)
      end

      local bufnr, winid = layout.open_panel("jsonpath", {
        layout = "float",
        title = " Postman JSONPath Inspector ",
        name = "[Postman JSONPath]",
        filetype = "text",
        modifiable = true,
        wrap = true,
        width = math.min(vim.o.columns - 4, 88),
        height = math.min(vim.o.lines - 4, math.max(8, #lines + 2)),
        reconfigure_float = true,
      })

      vim.bo[bufnr].modifiable = true
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      vim.bo[bufnr].modifiable = false
      vim.bo[bufnr].modified = false

      local default_var = extract_path_leaf(path)
      if default_var == "" then
        default_var = "extracted"
      end

      local function save_to_scope(scope)
        vim.ui.input(
          { prompt = string.format("Save to %s variable name: ", scope), default = default_var },
          function(vname)
            if not vname or vim.trim(vname) == "" then
              return
            end
            local trimmed = vim.trim(vname)
            local need_confirm = (scope == "env") and (res.secret or redact.is_sensitive_key(trimmed))
            if need_confirm then
              vim.ui.select({ "Cancel", "Yes, persist secret to env file" }, {
                prompt = "Confirm persisting secret variable '" .. trimmed .. "' to env file?",
              }, function(choice)
                if choice and choice:sub(1, 3) == "Yes" then
                  local sres = M.query_jsonpath(path, {
                    resp = target_resp,
                    save_var = { var = trimmed, scope = "env", confirm_persist = true },
                  })
                  if sres.ok and sres.saved then
                    vim.notify(
                      string.format("Saved '%s' to env variable '%s' (masked)", path, trimmed),
                      vim.log.levels.INFO,
                      { title = "Postman JSONPath" }
                    )
                  else
                    vim.notify(
                      tostring(sres.err or "Save failed"),
                      vim.log.levels.ERROR,
                      { title = "Postman JSONPath" }
                    )
                  end
                end
              end)
            else
              local sres = M.query_jsonpath(path, {
                resp = target_resp,
                save_var = { var = trimmed, scope = scope, confirm_persist = (scope == "env") },
              })
              if sres.ok and sres.saved then
                vim.notify(
                  string.format("Saved '%s' to %s variable '%s'", path, scope, trimmed),
                  vim.log.levels.INFO,
                  { title = "Postman JSONPath" }
                )
              else
                vim.notify(tostring(sres.err or "Save failed"), vim.log.levels.ERROR, { title = "Postman JSONPath" })
              end
            end
          end
        )
      end

      layout.set_keymaps(bufnr, {
        {
          "n",
          "R",
          function()
            reveal = not reveal
            render_inspector()
          end,
          "Toggle secret reveal",
        },
        {
          "n",
          "s",
          function()
            save_to_scope("runtime")
          end,
          "Save result to runtime variable",
        },
        {
          "n",
          "S",
          function()
            save_to_scope("env")
          end,
          "Save result to env variable",
        },
        {
          "n",
          "/",
          function()
            layout.close_panel("jsonpath")
            M.open_jsonpath_inspector(target_resp)
          end,
          "Query new JSONPath",
        },
        {
          "n",
          "q",
          function()
            layout.close_panel("jsonpath")
          end,
          "Close JSONPath inspector",
        },
        {
          "n",
          "<Esc>",
          function()
            layout.close_panel("jsonpath")
          end,
          "Close JSONPath inspector",
        },
      })

      return bufnr, winid
    end

    render_inspector()
  end

  if type(initial_path) == "string" and vim.trim(initial_path) ~= "" then
    show_result(vim.trim(initial_path))
    return
  end

  vim.ui.input({
    prompt = "JSONPath query (e.g. data.token, items[0].id): ",
    default = "data",
  }, function(input_path)
    if not input_path or vim.trim(input_path) == "" then
      return
    end
    show_result(vim.trim(input_path))
  end)
end

--- Switch active tab and re-render last response if available
---@param tab string
function M.switch_tab(tab)
  M.current_tab = normalize_tab(tab)
  if M.last_rendered then
    M.render(M.last_rendered)
  end
end

--- Render a PostmanResponse into the managed 6-tab Response Viewer panel
---@param resp table
---@param opts? table
---@return integer|nil, integer|nil
function M.render(resp, opts)
  if type(resp) ~= "table" then
    return nil, nil
  end
  opts = opts or {}

  M.last_rendered = resp
  if opts.tab then
    M.current_tab = normalize_tab(opts.tab)
  else
    M.current_tab = normalize_tab(M.current_tab)
  end

  local cfg = config.get()
  local ui_cfg = cfg.ui or {}
  local ts_cfg = ui_cfg.treesitter or {}
  local ts_max_bytes = ts_cfg.max_bytes or 262144

  local bufnr, winid = layout.open_panel("response", {
    layout = opts.layout,
    columns = opts.columns,
    lines = opts.lines,
    split_dir = opts.split_dir or "right",
    anchor_win = opts.anchor_win,
    width = opts.width,
    height = opts.height,
    width_ratio = opts.width_ratio or 0.48,
    height_ratio = opts.height_ratio or 0.45,
    title = opts.title or " Postman Response ",
    name = "[Postman Response]",
    modifiable = true,
    number = true,
    enter = opts.enter ~= false,
    on_wipe = function(wiped_buf)
      treesitter.detach(wiped_buf)
    end,
  })

  local lines, ft
  local truncated = false
  local preview_bytes = 0
  local allow_wrap = false

  if M.current_tab == "headers" then
    lines, ft = render_headers_tab(resp)
  elseif M.current_tab == "cookies" then
    lines, ft = render_cookies_tab(resp)
  elseif M.current_tab == "request" then
    lines, ft = render_request_tab(resp)
  elseif M.current_tab == "timeline" then
    lines, ft = render_timeline_tab(resp)
  elseif M.current_tab == "raw" then
    lines, ft = render_raw_tab(resp)
  else
    lines, ft, truncated, preview_bytes, allow_wrap = render_body_tab(resp, cfg)
  end

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].modified = false
  vim.bo[bufnr].filetype = ft

  if M.current_tab == "body" then
    local body_bytes = preview_bytes
    if resp.is_binary or body_bytes > ts_max_bytes then
      vim.wo[winid].wrap = false
      treesitter.detach(bufnr)
    else
      vim.wo[winid].wrap = allow_wrap and (ft == "text" or ft == "html" or ft == "xml")
      if ts_cfg.enabled ~= false and ft ~= "text" then
        treesitter.attach(bufnr, ft, body_bytes)
      else
        treesitter.detach(bufnr)
      end
    end
  else
    vim.wo[winid].wrap = false
    treesitter.detach(bufnr)
  end

  local winbar = build_winbar(resp, M.current_tab, truncated, preview_bytes)
  layout.set_winbar(winid, winbar)

  local keymaps = {
    {
      "n",
      "q",
      function()
        layout.close_panel("response")
      end,
      "Close response viewer",
    },
    {
      "n",
      "<Tab>",
      function()
        M.switch_tab(cycle_tab_id(1))
      end,
      "Next response tab",
    },
    {
      "n",
      "<S-Tab>",
      function()
        M.switch_tab(cycle_tab_id(-1))
      end,
      "Previous response tab",
    },
    {
      "n",
      "/",
      function()
        vim.ui.input({ prompt = "Search response (buffer + raw_body): ", default = search_state.query }, function(q)
          if q == nil then
            return
          end
          M.search(q, { resp = resp })
        end)
      end,
      "Search response body and raw_body",
    },
    {
      "n",
      "n",
      function()
        M.jump_search(1)
      end,
      "Next search match",
    },
    {
      "n",
      "N",
      function()
        M.jump_search(-1)
      end,
      "Previous search match",
    },
    {
      "n",
      "<Esc>",
      function()
        M.clear_search()
      end,
      "Clear search highlights",
    },
    {
      "n",
      "J",
      function()
        M.open_jsonpath_inspector(resp)
      end,
      "Open JSONPath Inspector",
    },
    {
      "n",
      "e",
      function()
        if type(callbacks.on_open_studio) == "function" then
          callbacks.on_open_studio(resp.request)
        end
      end,
      "Edit request in Studio",
    },
    {
      "n",
      "x",
      function()
        if type(callbacks.on_extract_var) == "function" then
          callbacks.on_extract_var(resp)
        else
          M.open_jsonpath_inspector(resp)
        end
      end,
      "Extract variable from response",
    },
    {
      "n",
      "y",
      function()
        local text = get_copy_text(resp, M.current_tab)
        pcall(vim.fn.setreg, "+", text)
        pcall(vim.fn.setreg, '"', text)
        vim.notify("Copied " .. M.current_tab .. " tab to clipboard", vim.log.levels.INFO, { title = "Postman" })
      end,
      "Copy active tab content",
    },
    {
      "n",
      "X",
      function()
        if type(callbacks.on_cancel) == "function" then
          callbacks.on_cancel()
        else
          runner.cancel()
        end
      end,
      "Cancel active request",
    },
    {
      "n",
      "gl",
      function()
        if type(callbacks.on_layout_change) == "function" then
          callbacks.on_layout_change()
        else
          local next_l = layout.cycle_layout()
          vim.notify("Workspace layout: " .. tostring(next_l), vim.log.levels.INFO, { title = "Postman Layout" })
        end
      end,
      "Cycle workspace layout",
    },
    {
      "n",
      "r",
      function()
        local req = resp.request or runner.last_request
        if type(req) ~= "table" then
          return
        end
        if is_redacted_snapshot(resp, req) then
          vim.notify(
            "Cannot re-run request directly: snapshot contains redacted secrets (press 'e' to edit in Studio and re-enter credentials).",
            vim.log.levels.WARN,
            { title = "Postman" }
          )
          return
        end
        local safe_url = redact.redact_url(req.url or "", env.get_secret_values())
        vim.notify(
          string.format("Re-running [%s] %s...", tostring(req.method or "GET"), safe_url),
          vim.log.levels.INFO,
          { title = "Postman" }
        )
        local exec_req = {
          id = req.id,
          name = req.name or "Last Request",
          method = req.method,
          url = req.raw_url or req.url,
          query_params = type(req.query_params) == "table" and vim.deepcopy(req.query_params) or nil,
          headers = type(req.headers) == "table" and vim.deepcopy(req.headers) or nil,
          header_list = type(req.header_list) == "table" and vim.deepcopy(req.header_list) or nil,
          auth = type(req.auth) == "table" and vim.deepcopy(req.auth) or nil,
          body_mode = req.body_mode,
          body = req.body,
          urlencoded = type(req.urlencoded) == "table" and vim.deepcopy(req.urlencoded) or nil,
          formdata = type(req.formdata) == "table" and vim.deepcopy(req.formdata) or nil,
          insecure = req.tls_insecure == true or req.insecure == true,
        }
        local exec_opts = {
          silent = true,
          callback = function(new_resp, err)
            if err then
              vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Postman" })
            else
              M.render(new_resp)
            end
          end,
        }
        if type(callbacks.on_execute) == "function" then
          callbacks.on_execute(exec_req, exec_opts)
        else
          runner.execute(exec_req, exec_opts)
        end
      end,
      "Re-run request",
    },
  }

  for _, t in ipairs(M.TABS) do
    table.insert(keymaps, {
      "n",
      t.key,
      function()
        M.switch_tab(t.id)
      end,
      "Switch to " .. t.label .. " tab",
    })
  end

  layout.set_keymaps(bufnr, keymaps)

  if opts.enter ~= false and layout.is_valid_win(winid) then
    vim.api.nvim_set_current_win(winid)
    pcall(vim.api.nvim_win_set_cursor, winid, { 1, 0 })
  end

  return bufnr, winid
end

--- Close the Response Viewer panel
function M.close()
  M.clear_search()
  layout.close_panel("response")
end

return M
