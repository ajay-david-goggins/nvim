-- =============================================================================
-- lua/postman/runner.lua
-- Asynchronous cURL Executor, Metrics Profiler, Cookie/Hop Parser & Fencing
-- (Level 3 -> config, env, auth, history, utils/validate, utils/redact, utils/json)
-- =============================================================================

local config = require("postman.config")
local env = require("postman.env")
local auth = require("postman.auth")
local history = require("postman.history")
local validate = require("postman.utils.validate")
local redact = require("postman.utils.redact")
local json = require("postman.utils.json")

local M = {
  last_request = nil,
  last_response = nil,
}

local WRITE_OUT_FORMAT = table.concat({
  "%{time_namelookup}",
  "%{time_connect}",
  "%{time_appconnect}",
  "%{time_pretransfer}",
  "%{time_starttransfer}",
  "%{time_total}",
  "%{size_download}",
  "%{num_redirects}",
  "%{url_effective}",
  "%{ssl_verify_result}",
  "%{http_code}",
  "%{content_type}",
}, "\n")

local seq_counter = 0
local active_requests = {}
local active_temp_files = {}

local cleanup_group = vim.api.nvim_create_augroup("PostmanRunnerCleanup", { clear = true })
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = cleanup_group,
  callback = function()
    for _, state in pairs(active_requests) do
      state.cancelled = true
      if state.sys_obj then
        pcall(function()
          state.sys_obj:kill("sigterm")
        end)
        pcall(function()
          state.sys_obj:close()
        end)
      end
    end
    active_requests = {}
    for path, _ in pairs(active_temp_files) do
      pcall(vim.uv.fs_unlink, path)
      active_temp_files[path] = nil
    end
  end,
})

---@param files string[]|nil
local function cleanup_temp_files(files)
  if type(files) ~= "table" then
    return
  end
  for _, path in ipairs(files) do
    if type(path) == "string" and path ~= "" then
      pcall(vim.uv.fs_unlink, path)
      active_temp_files[path] = nil
    end
  end
end

---@param path string
---@return string
local function read_temp_file(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end
  local st = vim.uv.fs_stat(path)
  if not st or st.size <= 0 then
    return ""
  end
  local fd = vim.uv.fs_open(path, "r", 0)
  if not fd then
    return ""
  end
  local data = vim.uv.fs_read(fd, st.size, 0)
  vim.uv.fs_close(fd)
  return data or ""
end

---@param path string
---@param data string
---@return boolean, string|nil
local function write_temp_file(path, data)
  local fd, oerr = vim.uv.fs_open(path, "w", validate.SECURE_FILE_MODE)
  if not fd then
    return false, "Failed to open temp file: " .. tostring(oerr)
  end
  local offset = 0
  local total = #data
  while offset < total do
    local chunk = offset == 0 and data or data:sub(offset + 1)
    local written, werr = vim.uv.fs_write(fd, chunk, -1)
    if not written then
      vim.uv.fs_close(fd)
      return false, "Failed to write temp file: " .. tostring(werr)
    end
    offset = offset + written
  end
  vim.uv.fs_close(fd)
  pcall(vim.uv.fs_chmod, path, validate.SECURE_FILE_MODE)
  return true, nil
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

---@param seconds number|nil
---@return string
local function format_duration(seconds)
  if not seconds or seconds < 0 then
    return "0ms"
  end
  local ms = math.floor(seconds * 1000 + 0.5)
  if ms >= 1000 then
    return string.format("%.2fs", seconds)
  end
  return string.format("%dms", ms)
end

---@param raw_headers string
---@return table[]
local function parse_header_hops(raw_headers)
  if type(raw_headers) ~= "string" or raw_headers == "" then
    return {}
  end

  local normalized = raw_headers:gsub("\r\n", "\n")
  local hops = {}
  local pos = 1
  local len = #normalized

  while pos <= len do
    local sep_s, sep_e = normalized:find("\n\n+", pos)
    local block
    if sep_s then
      block = normalized:sub(pos, sep_s - 1)
      pos = sep_e + 1
    else
      block = normalized:sub(pos)
      pos = len + 1
    end

    local trimmed_block = vim.trim(block)
    if trimmed_block ~= "" then
      local status_line = ""
      local headers = {}
      for line in (trimmed_block .. "\n"):gmatch("([^\n]*)\n") do
        if line:match("^HTTP/") then
          status_line = line
        else
          local hk, hv = line:match("^([^:%s]+)%s*:%s*(.*)$")
          if hk then
            table.insert(headers, { key = hk, value = hv })
          end
        end
      end
      if status_line ~= "" or #headers > 0 then
        table.insert(hops, {
          status_line = status_line,
          headers = headers,
          raw = trimmed_block,
        })
      end
    end
  end

  return hops
end

---@param header_list table[]
---@return table[]
local function parse_set_cookies(header_list)
  local cookies = {}
  for _, h in ipairs(header_list or {}) do
    if type(h.key) == "string" and h.key:lower() == "set-cookie" and type(h.value) == "string" then
      local raw_cookie = h.value
      local segments = vim.split(raw_cookie, ";", { plain = true })
      local first = segments[1] or ""
      local eq = first:find("=", 1, true)
      if eq then
        local cname = vim.trim(first:sub(1, eq - 1))
        local cval = vim.trim(first:sub(eq + 1))
        local cookie = {
          name = cname,
          value = cval,
          domain = nil,
          path = nil,
          expires = nil,
          http_only = false,
          secure = false,
          same_site = nil,
        }
        for i = 2, #segments do
          local attr = vim.trim(segments[i])
          if attr ~= "" then
            local aeq = attr:find("=", 1, true)
            if aeq then
              local ak = vim.trim(attr:sub(1, aeq - 1)):lower()
              local av = vim.trim(attr:sub(aeq + 1))
              if ak == "domain" then
                cookie.domain = av
              elseif ak == "path" then
                cookie.path = av
              elseif ak == "expires" then
                cookie.expires = av
              elseif ak == "samesite" then
                cookie.same_site = av
              end
            else
              local flag = attr:lower()
              if flag == "httponly" then
                cookie.http_only = true
              elseif flag == "secure" then
                cookie.secure = true
              end
            end
          end
        end
        if cname ~= "" then
          table.insert(cookies, cookie)
        end
      end
    end
  end
  return cookies
end

---@param raw_body string
---@param content_type string
---@return boolean
local function detect_binary(raw_body, content_type)
  if type(raw_body) ~= "string" or raw_body == "" then
    return false
  end
  if raw_body:find("%z") ~= nil then
    return true
  end
  local ct = (content_type or ""):lower()
  if
    ct:match("^image/")
    or ct:match("^audio/")
    or ct:match("^video/")
    or ct:find("application/octet-stream", 1, true)
    or ct:find("application/pdf", 1, true)
    or ct:find("application/zip", 1, true)
    or ct:find("application/gzip", 1, true)
    or ct:match("^font/")
  then
    return true
  end
  local sample = #raw_body > 4096 and raw_body:sub(1, 4096) or raw_body
  if sample:find("[\1-\8\11\12\14-\31]") ~= nil then
    return true
  end
  return false
end

---@param raw_body string
---@param content_type string
---@return string
local function format_binary_summary(raw_body, content_type)
  local lines = {
    string.format("[Binary Payload: %s (%d bytes)]", format_bytes(#raw_body), #raw_body),
    string.format("Content-Type: %s", content_type ~= "" and content_type or "unknown"),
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
    local hex_str = table.concat(hex_parts, " ")
    local pad = string.rep(" ", (16 - #hex_parts) * 3)
    table.insert(lines, string.format("%04x: %s%s  |%s|", offset - 1, hex_str, pad, table.concat(ascii_parts)))
  end
  if #raw_body > 256 then
    table.insert(lines, string.format("... (%d more bytes omitted)", #raw_body - 256))
  end
  return table.concat(lines, "\n")
end

---@param req_snapshot table
---@param hops table[]
---@param body_preview string
---@param is_binary boolean
---@return string
local function build_raw_http(req_snapshot, hops, body_preview, is_binary)
  local parts = {}
  table.insert(parts, string.format("%s %s", req_snapshot.method, req_snapshot.url))
  for _, h in ipairs(req_snapshot.header_list or {}) do
    if h.enabled ~= false then
      table.insert(parts, string.format("%s: %s", h.key, h.value))
    end
  end
  if req_snapshot.body and req_snapshot.body ~= "" then
    table.insert(parts, "")
    local req_b = #req_snapshot.body > 8192 and (req_snapshot.body:sub(1, 8192) .. "\n... [truncated]")
      or req_snapshot.body
    table.insert(parts, req_b)
  end
  table.insert(parts, "")

  for idx, hop in ipairs(hops) do
    table.insert(parts, string.format("--- [Hop %d] ---", idx))
    if hop.status_line ~= "" then
      table.insert(parts, hop.status_line)
    end
    for _, h in ipairs(hop.headers or {}) do
      table.insert(parts, string.format("%s: %s", h.key, h.value))
    end
    table.insert(parts, "")
  end

  if is_binary then
    table.insert(parts, body_preview)
  elseif body_preview ~= "" then
    local cap = math.min(#body_preview, 16384)
    local snippet = body_preview:sub(1, cap)
    if #body_preview > cap then
      snippet = snippet .. "\n... [truncated]"
    end
    table.insert(parts, snippet)
  end

  return table.concat(parts, "\n")
end

---@param ordered_headers table[]
---@param headers_map table<string, string>
local function sync_ordered_headers(ordered_headers, headers_map)
  local seen = {}
  local result = {}
  for _, h in ipairs(ordered_headers) do
    local lower = h.key:lower()
    local matched_val = nil
    for mk, mv in pairs(headers_map) do
      if type(mk) == "string" and mk:lower() == lower then
        matched_val = mv
        seen[mk] = true
        break
      end
    end
    if matched_val ~= nil then
      table.insert(result, { key = h.key, value = matched_val, enabled = true })
    end
  end
  local extra_keys = {}
  for mk, _ in pairs(headers_map) do
    if not seen[mk] then
      table.insert(extra_keys, mk)
    end
  end
  table.sort(extra_keys)
  for _, mk in ipairs(extra_keys) do
    table.insert(result, { key = mk, value = headers_map[mk], enabled = true })
  end
  return result
end

---@param headers_map table<string, string>
---@return string|nil
local function find_content_type_header(headers_map)
  for k, v in pairs(headers_map) do
    if type(k) == "string" and k:lower() == "content-type" then
      return tostring(v)
    end
  end
  return nil
end

---@param str string
---@return string
local function percent_decode(str)
  return (str:gsub("+", " "):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

---@param key string
---@return boolean
local function is_sensitive_query_key(key)
  if redact.is_sensitive_key(key) then
    return true
  end
  local lower = key:lower()
  return lower == "auth" or lower == "code"
end

---@param seen table<string, boolean>
---@param out string[]
---@param val any
local function add_secret_value(seen, out, val)
  if type(val) ~= "string" then
    return
  end
  if #val >= redact.MIN_SECRET_LENGTH and val ~= redact.REDACTED and not seen[val] then
    seen[val] = true
    table.insert(out, val)
  end
  local trimmed = vim.trim(val)
  if #trimmed >= redact.MIN_SECRET_LENGTH and trimmed ~= redact.REDACTED and not seen[trimmed] then
    seen[trimmed] = true
    table.insert(out, trimmed)
  end
end

---@param seen table<string, boolean>
---@param out string[]
---@param key string
---@param val string
local function add_sensitive_field_value(seen, out, key, val)
  if type(val) ~= "string" or val == "" then
    return
  end
  add_secret_value(seen, out, val)

  local bearer_tok = val:match("^[Bb][Ee][Aa][Rr][Ee][Rr]%s+(.+)$")
  if bearer_tok then
    add_secret_value(seen, out, bearer_tok)
  end

  local basic_tok = val:match("^[Bb][Aa][Ss][Ii][Cc]%s+(.+)$")
  if basic_tok then
    add_secret_value(seen, out, basic_tok)
    local ok_dec, decoded = pcall(vim.base64.decode, vim.trim(basic_tok))
    if ok_dec and type(decoded) == "string" and decoded ~= "" then
      add_secret_value(seen, out, decoded)
      local bu, bp = decoded:match("^([^:]*):(.*)$")
      if bu then
        add_secret_value(seen, out, bu)
      end
      if bp then
        add_secret_value(seen, out, bp)
      end
    end
  end

  local key_lower = type(key) == "string" and key:lower() or ""
  if key_lower == "cookie" or key_lower == "set-cookie" then
    for _, seg in ipairs(vim.split(val, ";", { plain = true })) do
      local eq = seg:find("=", 1, true)
      if eq then
        local ck = vim.trim(seg:sub(1, eq - 1)):lower()
        local cv = vim.trim(seg:sub(eq + 1))
        if ck ~= "path" and ck ~= "domain" and ck ~= "expires" and ck ~= "max-age" and ck ~= "samesite" then
          add_secret_value(seen, out, cv)
          local unquoted = cv:match('^"(.*)"$')
          if unquoted then
            add_secret_value(seen, out, unquoted)
          end
        end
      end
    end
  end
end

---@param seen table<string, boolean>
---@param out string[]
---@param url string|nil
local function extract_url_secrets(seen, out, url)
  if type(url) ~= "string" or url == "" then
    return
  end

  local userinfo = url:match("^[%a][%w%+%-%.]*://([^/@%?#]+)@")
  if userinfo and userinfo ~= redact.REDACTED then
    add_secret_value(seen, out, userinfo)
    local u, p = userinfo:match("^([^:]*):(.*)$")
    if u then
      add_secret_value(seen, out, u)
      add_secret_value(seen, out, percent_decode(u))
      add_secret_value(seen, out, p)
      add_secret_value(seen, out, percent_decode(p))
    else
      add_secret_value(seen, out, percent_decode(userinfo))
    end
  end

  local query = url:match("^[^%?]*%?([^#]*)")
  if query and query ~= "" then
    local start = 1
    while start <= #query + 1 do
      local amp = query:find("&", start, true)
      local seg = amp and query:sub(start, amp - 1) or query:sub(start)
      local eq = seg:find("=", 1, true)
      if eq then
        local raw_k = seg:sub(1, eq - 1)
        local raw_v = seg:sub(eq + 1)
        if is_sensitive_query_key(percent_decode(raw_k)) then
          add_secret_value(seen, out, raw_v)
          add_secret_value(seen, out, percent_decode(raw_v))
        end
      end
      if not amp then
        break
      end
      start = amp + 1
    end
  end
end

---@param seen table<string, boolean>
---@param out string[]
---@param tbl table
---@param force_sensitive boolean
local function extract_json_secrets(seen, out, tbl, force_sensitive)
  if type(tbl) ~= "table" then
    return
  end
  if vim.islist(tbl) then
    if #tbl == 2 and type(tbl[1]) == "string" and type(tbl[2]) == "string" and redact.is_sensitive_key(tbl[1]) then
      add_sensitive_field_value(seen, out, tbl[1], tbl[2])
    end
    for _, item in ipairs(tbl) do
      if type(item) == "table" then
        extract_json_secrets(seen, out, item, force_sensitive)
      elseif force_sensitive and type(item) == "string" then
        add_secret_value(seen, out, item)
      end
    end
    return
  end

  for k, v in pairs(tbl) do
    local sens = force_sensitive or (type(k) == "string" and redact.is_sensitive_key(k))
    if type(v) == "table" then
      extract_json_secrets(seen, out, v, sens)
    elseif sens and type(v) == "string" then
      add_sensitive_field_value(seen, out, tostring(k), v)
    end
  end
end

---@param seen table<string, boolean>
---@param out string[]
---@param body string|nil
---@param mode_or_ct string|nil
local function extract_body_secrets(seen, out, body, mode_or_ct)
  if type(body) ~= "string" or body == "" then
    return
  end
  local mode = type(mode_or_ct) == "string" and mode_or_ct:lower() or ""
  if mode:find("json", 1, true) or body:match("^%s*[%{%[]") then
    local ok, decoded = pcall(vim.json.decode, body)
    if ok and type(decoded) == "table" then
      extract_json_secrets(seen, out, decoded, false)
    else
      for k, v in body:gmatch('"([^"\\]+)"%s*:%s*"([^"\\]*)"') do
        if redact.is_sensitive_key(k) then
          add_sensitive_field_value(seen, out, k, v)
        end
      end
    end
    return
  end

  if mode:find("x%-www%-form%-urlencoded") or mode == "urlencoded" then
    local start = 1
    while start <= #body + 1 do
      local amp = body:find("&", start, true)
      local seg = amp and body:sub(start, amp - 1) or body:sub(start)
      local eq = seg:find("=", 1, true)
      if eq then
        local raw_k = seg:sub(1, eq - 1)
        local raw_v = seg:sub(eq + 1)
        if redact.is_sensitive_key(percent_decode(raw_k)) then
          add_secret_value(seen, out, raw_v)
          add_secret_value(seen, out, percent_decode(raw_v))
        end
      end
      if not amp then
        break
      end
      start = amp + 1
    end
  end
end

---@param req_snapshot table
---@param resolved_auth table|nil
---@param interp_query_params table[]|nil
---@param interp_form_parts table[]|nil
---@param interp_urlencoded table[]|nil
---@return string[]
local function collect_request_secrets(
  req_snapshot,
  resolved_auth,
  interp_query_params,
  interp_form_parts,
  interp_urlencoded
)
  local seen = {}
  local out = {}

  if type(resolved_auth) == "table" then
    local atype = type(resolved_auth.type) == "string" and resolved_auth.type:lower() or ""
    if atype == "bearer" then
      local raw_tok = (resolved_auth.bearer and resolved_auth.bearer.token) or resolved_auth.token or ""
      add_secret_value(seen, out, env.interpolate(tostring(raw_tok)))
    elseif atype == "basic" then
      local raw_user = (resolved_auth.basic and resolved_auth.basic.username) or resolved_auth.username or ""
      local raw_pass = (resolved_auth.basic and resolved_auth.basic.password) or resolved_auth.password or ""
      local u = env.interpolate(tostring(raw_user))
      local p = env.interpolate(tostring(raw_pass))
      add_secret_value(seen, out, u)
      add_secret_value(seen, out, p)
      if u ~= "" or p ~= "" then
        add_secret_value(seen, out, vim.base64.encode(u .. ":" .. p))
      end
    elseif atype == "apikey" then
      local ak = resolved_auth.apikey or resolved_auth
      add_secret_value(seen, out, env.interpolate(tostring(ak.value or "")))
    end
  end

  extract_url_secrets(seen, out, req_snapshot.url)
  extract_url_secrets(seen, out, req_snapshot.raw_url)

  for _, qp in ipairs(interp_query_params or {}) do
    if type(qp) == "table" and type(qp.key) == "string" and is_sensitive_query_key(qp.key) then
      add_secret_value(seen, out, tostring(qp.value or ""))
    end
  end

  for _, h in ipairs(req_snapshot.header_list or {}) do
    if type(h) == "table" and type(h.key) == "string" and redact.is_sensitive_key(h.key) then
      add_sensitive_field_value(seen, out, h.key, tostring(h.value or ""))
    end
  end
  for k, v in pairs(req_snapshot.headers or {}) do
    if type(k) == "string" and redact.is_sensitive_key(k) then
      add_sensitive_field_value(seen, out, k, tostring(v or ""))
    end
  end

  local ct = find_content_type_header(req_snapshot.headers or {}) or req_snapshot.body_mode
  extract_body_secrets(seen, out, req_snapshot.body, ct)
  if req_snapshot.formatted_body and req_snapshot.formatted_body ~= req_snapshot.body then
    extract_body_secrets(seen, out, req_snapshot.formatted_body, ct)
  end

  for _, part in ipairs(interp_form_parts or {}) do
    if type(part) == "table" and type(part.key) == "string" and redact.is_sensitive_key(part.key) then
      add_sensitive_field_value(seen, out, part.key, tostring(part.value or ""))
    end
  end

  for _, kv in ipairs(interp_urlencoded or {}) do
    if type(kv) == "table" and type(kv.key) == "string" and redact.is_sensitive_key(kv.key) then
      add_secret_value(seen, out, tostring(kv.value or ""))
    end
  end

  return out
end

---@param a string[]|nil
---@param b string[]|nil
---@return string[]
local function merge_secret_lists(a, b)
  local seen = {}
  local out = {}
  for _, list in ipairs({ a, b }) do
    if type(list) == "table" then
      for _, val in ipairs(list) do
        add_secret_value(seen, out, val)
      end
    end
  end
  return out
end

---@param stdout string
---@param fallback_seconds number
---@return table
local function parse_write_out(stdout, fallback_seconds)
  local raw = (stdout or ""):gsub("\r", "")
  local lines = vim.split(raw, "\n", { plain = true })
  local t_dns = tonumber(lines[1]) or 0
  local t_conn = tonumber(lines[2]) or 0
  local t_app = tonumber(lines[3]) or 0
  local t_pre = tonumber(lines[4]) or 0
  local t_start = tonumber(lines[5]) or 0
  local t_total = tonumber(lines[6]) or fallback_seconds
  local size_dl = tonumber(lines[7]) or 0
  local redirects = tonumber(lines[8]) or 0
  local eff_url = lines[9] or ""
  local ssl_verify = tonumber(lines[10]) or 0
  local http_code = tonumber(lines[11]) or 0
  local content_type = lines[12] or ""

  return {
    t_dns = t_dns,
    t_conn = t_conn,
    t_app = t_app,
    t_pre = t_pre,
    t_start = t_start,
    t_total = t_total,
    size_download = math.floor(size_dl),
    num_redirects = math.floor(redirects),
    url_effective = eff_url,
    ssl_verify_result = math.floor(ssl_verify),
    http_code = math.floor(http_code),
    content_type = content_type,
  }
end

--- Return the most recent completed PostmanResponse
---@return table|nil
function M.get_last_response()
  return M.last_response
end

---@param sys_obj table|nil
local function terminate_sys_obj(sys_obj)
  if not sys_obj then
    return
  end
  local ok_closing, is_closing = pcall(function()
    return sys_obj:is_closing()
  end)
  if not ok_closing or not is_closing then
    pcall(function()
      sys_obj:kill("sigterm")
    end)
  end
  pcall(function()
    sys_obj:close()
  end)
end

--- Cancel an active request by ID, or cancel all active requests when ID is omitted
---@param request_id? string|integer
---@return boolean
function M.cancel(request_id)
  if type(request_id) == "number" then
    request_id = tostring(request_id)
  end
  if type(request_id) == "string" and request_id ~= "" then
    local state = active_requests[request_id]
    if not state then
      return false
    end
    state.cancelled = true
    terminate_sys_obj(state.sys_obj)
    active_requests[request_id] = nil
    cleanup_temp_files(state.temp_files)
    return true
  end

  local any = false
  for id, state in pairs(active_requests) do
    any = true
    state.cancelled = true
    terminate_sys_obj(state.sys_obj)
    cleanup_temp_files(state.temp_files)
    active_requests[id] = nil
  end
  return any
end

--- Execute a PostmanRequest asynchronously via `vim.system` + `curl`
---@param request_item table
---@param callback_or_opts? fun(resp: table|nil, err: string|nil)|table
---@return { id: string, cancel: fun(): boolean }
function M.execute(request_item, callback_or_opts)
  local opts = type(callback_or_opts) == "table" and callback_or_opts or {}
  local cb = type(callback_or_opts) == "function" and callback_or_opts
    or opts.callback
    or opts.on_complete
    or function() end

  local function fail_early(err_msg)
    vim.schedule(function()
      cb(nil, err_msg)
    end)
    return {
      id = "0",
      cancel = function()
        return false
      end,
    }
  end

  if type(request_item) ~= "table" then
    return fail_early("No request provided")
  end

  local method, merr = validate.method(request_item.method or "GET")
  if not method then
    return fail_early(merr or "Invalid HTTP method")
  end

  local cfg = config.get()
  local raw_url_tpl = tostring(request_item.url or "")
  local current_url = env.interpolate(raw_url_tpl)

  local interp_qp = {}
  if type(request_item.query_params) == "table" and #request_item.query_params > 0 then
    for _, qp in ipairs(request_item.query_params) do
      if type(qp) == "table" and qp.key ~= nil then
        local enabled = (qp.enabled == nil or qp.enabled == true) and not qp.disabled
        if enabled then
          table.insert(interp_qp, {
            key = env.interpolate(tostring(qp.key)),
            value = env.interpolate(tostring(qp.value or "")),
            enabled = true,
          })
        end
      end
    end
    local base_part, frag = current_url:match("^([^%?#]*)[%?]?[^#]*(#?.*)$")
    if base_part then
      local encoded_q = validate.encode_urlencoded_pairs(interp_qp)
      current_url = base_part .. (encoded_q ~= "" and ("?" .. encoded_q) or "") .. (frag or "")
    end
  end

  -- Build interpolated headers preserving header_list order when available
  local headers_map = {}
  local ordered_headers = {}
  if type(request_item.header_list) == "table" and #request_item.header_list > 0 then
    for _, h in ipairs(request_item.header_list) do
      if type(h) == "table" and h.key ~= nil then
        local enabled = (h.enabled == nil or h.enabled == true) and not h.disabled
        if enabled then
          local rk = env.interpolate(tostring(h.key))
          local rv = env.interpolate(tostring(h.value or ""))
          local hok, herr = validate.header(rk, rv)
          if not hok then
            return fail_early(herr or "Invalid header")
          end
          headers_map[rk] = rv
          table.insert(ordered_headers, { key = rk, value = rv, enabled = true })
        end
      end
    end
  elseif type(request_item.headers) == "table" then
    local keys = vim.tbl_keys(request_item.headers)
    table.sort(keys)
    for _, k in ipairs(keys) do
      local rk = env.interpolate(tostring(k))
      local rv = env.interpolate(tostring(request_item.headers[k] or ""))
      local hok, herr = validate.header(rk, rv)
      if not hok then
        return fail_early(herr or "Invalid header")
      end
      headers_map[rk] = rv
      table.insert(ordered_headers, { key = rk, value = rv, enabled = true })
    end
  end

  -- Resolve & apply auth dynamically
  local resolved_auth = auth.resolve(request_item, opts.ancestors, opts.collection)
  local applied_auth = auth.apply(resolved_auth, current_url, headers_map, env.interpolate)
  current_url = applied_auth.url
  headers_map = applied_auth.headers
  ordered_headers = sync_ordered_headers(ordered_headers, headers_map)

  for _, h in ipairs(ordered_headers) do
    local hok, herr = validate.header(h.key, h.value)
    if not hok then
      return fail_early(herr or "Invalid auth header")
    end
  end

  local valid_url, uerr = validate.url(current_url)
  if not valid_url then
    return fail_early(uerr or "Invalid request URL")
  end

  -- Body handling
  local body_mode =
    tostring(request_item.body_mode or (request_item.body and request_item.body ~= "" and "raw" or "none")):lower()
  local resolved_body = nil
  local pretty_req_body = nil
  local form_args = {}
  local interp_form_parts = {}
  local snapshot_formdata = {}
  local interp_urlencoded = {}
  local req_body_file = nil
  local temp_files = {}

  local can_send_body = (method ~= "GET" and method ~= "HEAD")
  if body_mode == "urlencoded" then
    if type(request_item.urlencoded) == "table" and #request_item.urlencoded > 0 then
      for _, item in ipairs(request_item.urlencoded) do
        if type(item) == "table" and item.key ~= nil then
          local enabled = (item.enabled == nil or item.enabled == true) and not item.disabled
          if enabled then
            table.insert(interp_urlencoded, {
              key = env.interpolate(tostring(item.key)),
              value = env.interpolate(tostring(item.value or "")),
              enabled = true,
            })
          end
        end
      end
      resolved_body = validate.encode_urlencoded_pairs(interp_urlencoded)
    elseif type(request_item.body) == "string" and request_item.body ~= "" then
      resolved_body = env.interpolate(request_item.body)
    end
    if (can_send_body or (resolved_body and resolved_body ~= "")) and not find_content_type_header(headers_map) then
      headers_map["Content-Type"] = "application/x-www-form-urlencoded"
      table.insert(ordered_headers, {
        key = "Content-Type",
        value = "application/x-www-form-urlencoded",
        enabled = true,
      })
    end
  elseif body_mode == "formdata" then
    -- Strip bare `Content-Type: multipart/form-data` (without boundary) so curl generates a valid boundary
    local existing_ct = find_content_type_header(headers_map)
    if existing_ct and vim.trim(existing_ct):lower() == "multipart/form-data" then
      for k, _ in pairs(headers_map) do
        if type(k) == "string" and k:lower() == "content-type" then
          headers_map[k] = nil
        end
      end
      for i = #ordered_headers, 1, -1 do
        if type(ordered_headers[i].key) == "string" and ordered_headers[i].key:lower() == "content-type" then
          table.remove(ordered_headers, i)
        end
      end
    end

    if can_send_body then
      for _, part in ipairs(request_item.formdata or {}) do
        if type(part) == "table" and part.key ~= nil then
          local enabled = (part.enabled == nil or part.enabled == true) and not part.disabled
          if enabled then
            local pkey = env.interpolate(tostring(part.key))
            if pkey == "" or pkey:find("[%z\r\n=]") then
              return fail_early("Invalid multipart form key: " .. tostring(pkey))
            end
            if part.type == "file" then
              local raw_src = env.interpolate(tostring(part.src or part.value or ""))
              if raw_src:find("[%z\1-\31\127;]") then
                return fail_early("Invalid characters in multipart file path")
              end
              local safe_src, serr = validate.safe_path(raw_src, {
                must_exist = true,
                check_readable = true,
              })
              if not safe_src then
                return fail_early(serr or "Invalid multipart file path")
              end
              table.insert(snapshot_formdata, { key = pkey, type = "file", src = safe_src, value = "", enabled = true })
              table.insert(form_args, "-F")
              table.insert(form_args, pkey .. "=@" .. safe_src)
            else
              local pval = env.interpolate(tostring(part.value or ""))
              if pval:find("%z") then
                return fail_early("Multipart text field contains NUL byte")
              end
              table.insert(interp_form_parts, { key = pkey, value = pval })
              table.insert(snapshot_formdata, { key = pkey, type = "text", value = pval, enabled = true })
              table.insert(form_args, "--form-string")
              table.insert(form_args, pkey .. "=" .. pval)
            end
          end
        end
      end
    end
  elseif body_mode == "json" or body_mode == "raw" then
    if type(request_item.body) == "string" and request_item.body ~= "" then
      resolved_body = env.interpolate(request_item.body)
      if not find_content_type_header(headers_map) then
        if body_mode == "json" or resolved_body:match("^%s*[%{%[]") then
          headers_map["Content-Type"] = "application/json"
          table.insert(ordered_headers, {
            key = "Content-Type",
            value = "application/json",
            enabled = true,
          })
        end
      end
      if body_mode == "json" or resolved_body:match("^%s*[%{%[]") then
        local formatted, ok = json.pretty_format(resolved_body, {
          max_bytes = (cfg.ui and cfg.ui.max_pretty_bytes) or 524288,
        })
        pretty_req_body = ok and formatted or resolved_body
      else
        pretty_req_body = resolved_body
      end
    end
  end

  local tls_insecure = (cfg.tls and cfg.tls.insecure == true)
    or (request_item.insecure == true)
    or (opts.insecure == true)
  local timeout = opts.timeout or request_item.timeout or cfg.timeout or 30
  local follow_redirects = (cfg.follow_redirects ~= false) and (request_item.follow_redirects ~= false)
  local max_redirects = cfg.max_redirects or 10

  local header_file, herr = validate.create_secure_temp_file("postman_hdr")
  if not header_file then
    return fail_early(herr or "Failed to create header temp file")
  end
  active_temp_files[header_file] = true
  table.insert(temp_files, header_file)

  local resp_body_file, berr = validate.create_secure_temp_file("postman_body")
  if not resp_body_file then
    cleanup_temp_files(temp_files)
    return fail_early(berr or "Failed to create response temp file")
  end
  active_temp_files[resp_body_file] = true
  table.insert(temp_files, resp_body_file)

  if can_send_body and body_mode ~= "formdata" and resolved_body and resolved_body ~= "" then
    local rerr
    req_body_file, rerr = validate.create_secure_temp_file("postman_req")
    if not req_body_file then
      cleanup_temp_files(temp_files)
      return fail_early(rerr or "Failed to create request body temp file")
    end
    active_temp_files[req_body_file] = true
    table.insert(temp_files, req_body_file)
    local wok, werr = write_temp_file(req_body_file, resolved_body)
    if not wok then
      cleanup_temp_files(temp_files)
      return fail_early(werr or "Failed to write request body temp file")
    end
  end

  local cmd = {
    "curl",
    "-sS",
    "-D",
    header_file,
    "-o",
    resp_body_file,
  }
  if method == "HEAD" then
    table.insert(cmd, "--head")
  else
    table.insert(cmd, "-X")
    table.insert(cmd, method)
  end
  vim.list_extend(cmd, {
    "--max-time",
    tostring(timeout),
    "--write-out",
    WRITE_OUT_FORMAT,
    "--proto",
    "=http,https",
    "--proto-redir",
    "=http,https",
  })

  if follow_redirects then
    table.insert(cmd, "-L")
    table.insert(cmd, "--max-redirs")
    table.insert(cmd, tostring(max_redirects))
  end

  if tls_insecure then
    table.insert(cmd, "-k")
  elseif cfg.tls and type(cfg.tls.ca_cert) == "string" and cfg.tls.ca_cert ~= "" then
    local safe_ca, cerr = validate.safe_path(cfg.tls.ca_cert, {
      must_exist = true,
      check_readable = true,
    })
    if not safe_ca then
      cleanup_temp_files(temp_files)
      return fail_early(cerr or "Invalid tls.ca_cert path")
    end
    table.insert(cmd, "--cacert")
    table.insert(cmd, safe_ca)
  end

  for _, h in ipairs(ordered_headers) do
    table.insert(cmd, "-H")
    table.insert(cmd, h.key .. ": " .. h.value)
  end

  if req_body_file then
    table.insert(cmd, "--data-binary")
    table.insert(cmd, "@" .. req_body_file)
  elseif #form_args > 0 then
    for _, arg in ipairs(form_args) do
      table.insert(cmd, arg)
    end
  end

  table.insert(cmd, "--")
  table.insert(cmd, valid_url)

  local req_snapshot = {
    id = request_item.id,
    name = request_item.name or "API Request",
    method = method,
    url = valid_url,
    raw_url = raw_url_tpl,
    query_params = interp_qp,
    headers = headers_map,
    header_list = ordered_headers,
    body_mode = body_mode,
    body = resolved_body,
    formatted_body = pretty_req_body or resolved_body,
    urlencoded = interp_urlencoded,
    formdata = snapshot_formdata,
    auth = resolved_auth,
    auth_type = applied_auth.auth_type,
    tls_insecure = tls_insecure,
    timestamp = os.date("%H:%M:%S"),
    date = os.date("%Y-%m-%d"),
  }
  M.last_request = req_snapshot

  local request_secrets =
    collect_request_secrets(req_snapshot, resolved_auth, interp_qp, interp_form_parts, interp_urlencoded)
  local secret_values = merge_secret_lists(env.get_secret_values(), request_secrets)
  local safe_notice_url = redact.redact_url(valid_url, secret_values)
  local tls_notice = tls_insecure and " [TLS INSECURE]" or ""
  if not opts.silent then
    vim.notify(
      string.format("[%s] %s%s...", method, safe_notice_url, tls_notice),
      vim.log.levels.INFO,
      { title = "Postman" }
    )
  end

  seq_counter = seq_counter + 1
  local req_id = tostring(seq_counter)
  local state = {
    id = req_id,
    cancelled = false,
    sys_obj = nil,
    temp_files = temp_files,
  }
  active_requests[req_id] = state

  local start_time = vim.uv.hrtime()

  local ok_spawn, sys_or_err = pcall(vim.system, cmd, { text = false }, function(result)
    local elapsed_ns = vim.uv.hrtime() - start_time
    local fallback_seconds = elapsed_ns / 1e9

    vim.schedule(function()
      active_requests[req_id] = nil

      if state.cancelled then
        cleanup_temp_files(state.temp_files)
        return
      end

      local raw_headers = read_temp_file(header_file)
      local raw_body = (method == "HEAD") and "" or read_temp_file(resp_body_file)
      cleanup_temp_files(state.temp_files)

      if result.code ~= 0 then
        local current_secrets = merge_secret_lists(env.get_secret_values(), request_secrets)
        local err_text = (result.stderr and result.stderr ~= "") and result.stderr or "Connection failed"
        local safe_err = redact.redact_text(vim.trim(err_text), current_secrets)
        cb(nil, string.format("cURL Error (%s): %s", tostring(result.code), safe_err))
        return
      end

      local metrics = parse_write_out(result.stdout or "", fallback_seconds)
      local hops = parse_header_hops(raw_headers)
      local final_hop = hops[#hops] or { status_line = "", headers = {}, raw = "" }

      local resp_headers_map = {}
      local resp_header_list = final_hop.headers or {}
      for _, h in ipairs(resp_header_list) do
        resp_headers_map[h.key] = h.value
      end

      local cookies = parse_set_cookies(resp_header_list)
      local content_type = metrics.content_type ~= "" and metrics.content_type
        or (resp_headers_map["Content-Type"] or resp_headers_map["content-type"] or "")

      local is_binary = detect_binary(raw_body, content_type)
      local is_json = false
      local display_body = raw_body
      local is_truncated = false

      if is_binary then
        display_body = format_binary_summary(raw_body, content_type)
      else
        local ct_lower = content_type:lower()
        is_json = ct_lower:find("json", 1, true) ~= nil or raw_body:match("^%s*[%{%[]") ~= nil
        local max_pretty = (cfg.ui and cfg.ui.max_pretty_bytes) or 524288
        if is_json and #raw_body <= max_pretty then
          local pretty, pok = json.pretty_format(raw_body, { max_bytes = max_pretty })
          if pok then
            display_body = pretty
          end
        end
        display_body = display_body:gsub("\r\n", "\n"):gsub("\r", "")

        local large_limit = (cfg.ui and cfg.ui.large_response_bytes) or 524288
        if #display_body > large_limit then
          display_body = display_body:sub(1, large_limit)
          is_truncated = true
        end
      end

      local t_dns_ms = math.max(0, metrics.t_dns * 1000)
      local t_conn_ms = math.max(0, (metrics.t_conn - metrics.t_dns) * 1000)
      local t_tls_ms = (metrics.t_app > 0) and math.max(0, (metrics.t_app - metrics.t_conn) * 1000) or 0
      local t_ttfb_ms = math.max(0, (metrics.t_start - metrics.t_pre) * 1000)
      local t_xfer_ms = math.max(0, (metrics.t_total - metrics.t_start) * 1000)
      local t_total_ms = math.max(0, metrics.t_total * 1000)

      local timeline_hops = {}
      for _, hop in ipairs(hops) do
        table.insert(timeline_hops, {
          status_line = hop.status_line,
          headers = hop.headers,
        })
      end

      local size_bytes = metrics.size_download > 0 and metrics.size_download or #raw_body
      local status_code = metrics.http_code
      local status_line = (final_hop.status_line ~= "") and final_hop.status_line or ("HTTP " .. tostring(status_code))

      local raw_http = build_raw_http(req_snapshot, hops, display_body, is_binary)

      local resp_data = {
        request_id = req_id,
        status_code = status_code,
        status_line = status_line,
        time_duration = format_duration(metrics.t_total),
        size_formatted = format_bytes(size_bytes),
        size_bytes = size_bytes,
        duration_ms = t_total_ms,
        content_type = content_type,
        headers_raw = final_hop.raw or "",
        headers = resp_headers_map,
        header_list = resp_header_list,
        cookies = cookies,
        body = display_body,
        raw_body = raw_body,
        raw_http = raw_http,
        is_json = is_json,
        is_binary = is_binary,
        is_truncated = is_truncated,
        timeline = {
          dns_ms = t_dns_ms,
          connect_ms = t_conn_ms,
          tls_ms = t_tls_ms,
          ttfb_ms = t_ttfb_ms,
          transfer_ms = t_xfer_ms,
          total_ms = t_total_ms,
          redirect_count = metrics.num_redirects,
          effective_url = metrics.url_effective ~= "" and metrics.url_effective or valid_url,
          ssl_verify_result = metrics.ssl_verify_result,
          tls_verified = (not tls_insecure) and (metrics.ssl_verify_result == 0),
          hops = timeline_hops,
        },
        request = req_snapshot,
        timestamp = os.date("%H:%M:%S"),
        date = os.date("%Y-%m-%d"),
      }

      if state.cancelled then
        return
      end

      M.last_response = resp_data

      if
        type(request_item.extract) == "table"
        and #request_item.extract > 0
        and status_code >= 200
        and status_code < 300
      then
        local extract_res = env.apply_extractions(request_item.extract, raw_body, opts.extract_opts)
        resp_data.extractions = extract_res
        if extract_res and type(extract_res.errors) == "table" and #extract_res.errors > 0 and not opts.silent then
          vim.notify(
            "Extraction warning: " .. table.concat(extract_res.errors, "; "),
            vim.log.levels.WARN,
            { title = "Postman" }
          )
        end
      end

      history.add(req_snapshot, resp_data, {
        secret_values = merge_secret_lists(env.get_secret_values(), request_secrets),
      })

      cb(resp_data, nil)
    end)
  end)

  if not ok_spawn then
    active_requests[req_id] = nil
    cleanup_temp_files(temp_files)
    return fail_early("Failed to spawn curl: " .. tostring(sys_or_err))
  end

  state.sys_obj = sys_or_err

  return {
    id = req_id,
    cancel = function()
      return M.cancel(req_id)
    end,
  }
end

--- Execute a single-link request chain following `next_request_id` with cycle/hop guard
---@param request_item table
---@param opts? table|fun(resp: table|nil, err: string|nil, responses?: table[])
---@param callback? fun(resp: table|nil, err: string|nil, responses?: table[])
---@return { id: string, cancel: fun(): boolean }
function M.execute_chain(request_item, opts, callback)
  if type(opts) == "function" and callback == nil then
    callback = opts
    opts = {}
  end
  opts = type(opts) == "table" and opts or {}
  local cb = callback or opts.callback or opts.on_complete or function() end
  local max_hops = opts.max_hops or 10
  local visited = {}
  local responses = {}
  local current_handle = nil
  local chain_cancelled = false

  local function resolve_next(next_id)
    if type(opts.resolve_request) == "function" then
      return opts.resolve_request(next_id)
    end
    if type(opts.collection) == "table" and type(opts.collection.requests) == "table" then
      for _, r in ipairs(opts.collection.requests) do
        if r.id == next_id then
          return r, nil
        end
      end
    end
    return nil, nil
  end

  local function emit_error(err_msg, is_sync)
    if is_sync then
      vim.schedule(function()
        if not chain_cancelled then
          cb(nil, err_msg, responses)
        end
      end)
    else
      cb(nil, err_msg, responses)
    end
  end

  local function step(req, depth, step_ancestors)
    if chain_cancelled then
      return
    end
    local is_first = (depth == 1)
    if type(req) ~= "table" then
      emit_error("Invalid request in chain", is_first)
      return
    end
    if req.id and req.id ~= "" then
      if visited[req.id] then
        emit_error("Request chain cycle detected at ID: " .. tostring(req.id), is_first)
        return
      end
      visited[req.id] = true
    end
    if depth > max_hops then
      emit_error("Request chain exceeded max_hops (" .. tostring(max_hops) .. ")", is_first)
      return
    end

    local exec_opts = vim.tbl_extend("force", opts, {
      ancestors = step_ancestors,
      on_complete = nil,
      callback = function(resp, err)
        if chain_cancelled then
          return
        end
        if err or not resp then
          cb(nil, err or "Chain step failed", responses)
          return
        end
        table.insert(responses, resp)

        local next_id = req.next_request_id
        if type(next_id) == "string" and next_id ~= "" then
          local next_req, next_ancestors = resolve_next(next_id)
          if not next_req then
            cb(nil, "Next chained request not found: " .. next_id, responses)
            return
          end
          step(next_req, depth + 1, next_ancestors)
          return
        end

        cb(resp, nil, responses)
      end,
    })

    current_handle = M.execute(req, exec_opts)
  end

  step(request_item, 1, opts.ancestors)

  return {
    id = current_handle and current_handle.id or "0",
    cancel = function()
      chain_cancelled = true
      if current_handle and current_handle.cancel then
        return current_handle.cancel()
      end
      return false
    end,
  }
end

return M
