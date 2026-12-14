-- =============================================================================
-- lua/postman/history.lua
-- Redacted, Secure (0600), Lazy-Loaded Request History Store
-- (Level 2 -> config, utils/validate, utils/redact)
-- =============================================================================

local config = require("postman.config")
local validate = require("postman.utils.validate")
local redact = require("postman.utils.redact")

local M = {}

local loaded = false
local loaded_file = nil
local entries = {}
local seq = 0

---@param path string
---@return boolean, string|nil
local function ensure_parent_dir(path)
  local parent = vim.fs.dirname(path)
  if not parent or parent == "" then
    return false, "Invalid parent directory for: " .. tostring(path)
  end
  if vim.uv.fs_stat(parent) == nil then
    local ok = pcall(vim.fn.mkdir, parent, "p")
    if not ok or vim.uv.fs_stat(parent) == nil then
      return false, "Failed to create directory: " .. parent
    end
  end
  return true, nil
end

---@param filepath string
---@return string|nil
local function read_file_if_exists(filepath)
  local norm = vim.fs.abspath(vim.fs.normalize(filepath))
  local st = vim.uv.fs_stat(norm)
  if not st or st.type ~= "file" then
    return nil
  end
  local fd = vim.uv.fs_open(norm, "r", 0)
  if not fd then
    return nil
  end
  local content = vim.uv.fs_read(fd, st.size, 0)
  vim.uv.fs_close(fd)
  return content
end

---@return table
local function history_cfg()
  local cfg = config.get()
  return cfg.history or {}
end

local function ensure_loaded()
  local hcfg = history_cfg()
  local target_file = hcfg.file
  if loaded and loaded_file == target_file then
    return
  end

  entries = {}
  loaded = true
  loaded_file = target_file

  if type(target_file) ~= "string" or target_file == "" then
    return
  end

  local content = read_file_if_exists(target_file)
  if not content or content == "" then
    return
  end

  local ok, data = pcall(vim.json.decode, content)
  if ok and type(data) == "table" and vim.islist(data) then
    entries = data
  end
end

---@return boolean, string|nil
local function save_to_disk()
  local hcfg = history_cfg()
  local target_file = hcfg.file
  if type(target_file) ~= "string" or target_file == "" then
    return false, "History file path is not configured"
  end

  local ok_dir, dir_err = ensure_parent_dir(target_file)
  if not ok_dir then
    return false, dir_err
  end

  local ok_enc, encoded = pcall(vim.json.encode, entries)
  if not ok_enc or not encoded then
    return false, "Failed to encode history JSON"
  end

  return validate.write_secure_file(target_file, encoded, { force = true })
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

---@param seen table<string, boolean>
---@param out string[]
---@param req table|nil
local function extract_secrets_from_request(seen, out, req)
  if type(req) ~= "table" then
    return
  end

  if type(req.auth) == "table" then
    if type(req.auth.bearer) == "table" then
      if vim.islist(req.auth.bearer) then
        for _, item in ipairs(req.auth.bearer) do
          if type(item) == "table" and item.key == "token" and item.value ~= nil then
            add_secret_value(seen, out, tostring(item.value))
          end
        end
      elseif req.auth.bearer.token ~= nil then
        add_secret_value(seen, out, tostring(req.auth.bearer.token))
      end
    end
    if req.auth.token ~= nil then
      add_secret_value(seen, out, tostring(req.auth.token))
    end

    local u = type(req.auth.basic) == "table" and not vim.islist(req.auth.basic) and req.auth.basic.username or nil
    local p = type(req.auth.basic) == "table" and not vim.islist(req.auth.basic) and req.auth.basic.password or nil
    if type(req.auth.basic) == "table" and vim.islist(req.auth.basic) then
      for _, item in ipairs(req.auth.basic) do
        if type(item) == "table" then
          if item.key == "username" and u == nil then
            u = item.value
          elseif item.key == "password" and p == nil then
            p = item.value
          end
        end
      end
    end
    u = tostring(u ~= nil and u or req.auth.username or "")
    p = tostring(p ~= nil and p or req.auth.password or "")
    add_secret_value(seen, out, u)
    add_secret_value(seen, out, p)
    if u ~= "" or p ~= "" then
      add_secret_value(seen, out, vim.base64.encode(u .. ":" .. p))
    end

    if type(req.auth.apikey) == "table" then
      if vim.islist(req.auth.apikey) then
        for _, item in ipairs(req.auth.apikey) do
          if type(item) == "table" and item.key == "value" and item.value ~= nil then
            add_secret_value(seen, out, tostring(item.value))
          end
        end
      elseif req.auth.apikey.value ~= nil then
        add_secret_value(seen, out, tostring(req.auth.apikey.value))
      end
    end
    if req.auth.value ~= nil then
      add_secret_value(seen, out, tostring(req.auth.value))
    end
  end

  extract_url_secrets(seen, out, req.url)
  extract_url_secrets(seen, out, req.raw_url)

  for _, qp in ipairs(req.query_params or {}) do
    if type(qp) == "table" and type(qp.key) == "string" and is_sensitive_query_key(qp.key) and qp.value ~= nil then
      add_secret_value(seen, out, tostring(qp.value))
    end
  end

  if type(req.header_list) == "table" then
    for _, h in ipairs(req.header_list) do
      if type(h) == "table" and type(h.key) == "string" and redact.is_sensitive_key(h.key) and h.value ~= nil then
        add_sensitive_field_value(seen, out, h.key, tostring(h.value))
      end
    end
  end
  if type(req.headers) == "table" then
    for k, v in pairs(req.headers) do
      if type(k) == "string" and redact.is_sensitive_key(k) and v ~= nil then
        add_sensitive_field_value(seen, out, k, tostring(v))
      end
    end
  end

  for _, kv in ipairs(req.urlencoded or {}) do
    if type(kv) == "table" and type(kv.key) == "string" and redact.is_sensitive_key(kv.key) and kv.value ~= nil then
      add_secret_value(seen, out, tostring(kv.value))
    end
  end
  for _, part in ipairs(req.formdata or {}) do
    if
      type(part) == "table"
      and part.type ~= "file"
      and type(part.key) == "string"
      and redact.is_sensitive_key(part.key)
      and part.value ~= nil
    then
      add_sensitive_field_value(seen, out, part.key, tostring(part.value))
    end
  end

  local ct = (type(req.headers) == "table" and (req.headers["Content-Type"] or req.headers["content-type"]))
    or req.body_mode
  extract_body_secrets(seen, out, req.body, ct)
  if req.formatted_body and req.formatted_body ~= req.body then
    extract_body_secrets(seen, out, req.formatted_body, ct)
  end
end

---@param pairs_list table[]|nil
---@param secret_values string[]|nil
---@return table[]|nil
local function redact_kv_list(pairs_list, secret_values)
  if type(pairs_list) ~= "table" then
    return nil
  end
  local out = {}
  for _, item in ipairs(pairs_list) do
    if type(item) == "table" then
      local copy = vim.deepcopy(item)
      local k = tostring(copy.key or "")
      if redact.is_sensitive_key(k) then
        if copy.value ~= nil then
          copy.value = redact.REDACTED
        end
      elseif type(copy.value) == "string" then
        copy.value = redact.redact_secret_values(copy.value, secret_values)
      end
      table.insert(out, copy)
    end
  end
  return out
end

---@param auth_obj table|nil
---@return table|nil
local function redact_auth_snapshot(auth_obj)
  if type(auth_obj) ~= "table" then
    return nil
  end
  local copy = vim.deepcopy(auth_obj)
  local auth_type = type(copy.type) == "string" and copy.type:lower() or ""

  if type(copy.bearer) == "table" then
    if vim.islist(copy.bearer) then
      for _, item in ipairs(copy.bearer) do
        if type(item) == "table" and (item.key == "token" or item.type == "string") then
          if item.value ~= nil and item.value ~= "" then
            item.value = redact.REDACTED
          end
        end
      end
    elseif copy.bearer.token ~= nil and copy.bearer.token ~= "" then
      copy.bearer.token = redact.REDACTED
    end
  end

  if type(copy.basic) == "table" then
    if vim.islist(copy.basic) then
      for _, item in ipairs(copy.basic) do
        if type(item) == "table" and (item.key == "username" or item.key == "password") then
          if item.value ~= nil and item.value ~= "" then
            item.value = redact.REDACTED
          end
        end
      end
    else
      if copy.basic.password ~= nil and copy.basic.password ~= "" then
        copy.basic.password = redact.REDACTED
      end
      if copy.basic.username ~= nil and copy.basic.username ~= "" then
        copy.basic.username = redact.REDACTED
      end
    end
  end

  if type(copy.apikey) == "table" then
    if vim.islist(copy.apikey) then
      for _, item in ipairs(copy.apikey) do
        if type(item) == "table" and item.key == "value" then
          if item.value ~= nil and item.value ~= "" then
            item.value = redact.REDACTED
          end
        end
      end
    elseif copy.apikey.value ~= nil and copy.apikey.value ~= "" then
      copy.apikey.value = redact.REDACTED
    end
  end

  -- Flat auth fields supported by auth.lua (redacted regardless of length)
  if copy.token ~= nil and copy.token ~= "" then
    copy.token = redact.REDACTED
  end
  if copy.username ~= nil and copy.username ~= "" then
    copy.username = redact.REDACTED
  end
  if copy.password ~= nil and copy.password ~= "" then
    copy.password = redact.REDACTED
  end
  if copy.value ~= nil and copy.value ~= "" then
    copy.value = redact.REDACTED
  end
  if copy.key ~= nil and copy.key ~= "" then
    if auth_type == "apikey" or (type(copy.key) == "string" and redact.is_sensitive_key(copy.key)) then
      copy.key = redact.REDACTED
    end
  end

  copy.raw = nil
  return copy
end

---@param req table|nil
---@param secret_values string[]|nil
---@param max_body_bytes integer
---@return table
local function redact_request_snapshot(req, secret_values, max_body_bytes)
  local snap = redact.redact_request(req or {}, secret_values) or {}
  if snap.query_params then
    snap.query_params = redact_kv_list(snap.query_params, secret_values)
  end
  if snap.urlencoded then
    snap.urlencoded = redact_kv_list(snap.urlencoded, secret_values)
  end
  if snap.formdata then
    snap.formdata = redact_kv_list(snap.formdata, secret_values)
  end
  if snap.auth then
    snap.auth = redact_auth_snapshot(snap.auth)
  end
  if type(snap.raw_url) == "string" then
    snap.raw_url = redact.redact_url(snap.raw_url, secret_values)
  end
  if type(snap.body) == "string" and #snap.body > max_body_bytes then
    snap.body = snap.body:sub(1, max_body_bytes)
    snap.is_truncated = true
  end
  if type(snap.formatted_body) == "string" and #snap.formatted_body > max_body_bytes then
    snap.formatted_body = snap.formatted_body:sub(1, max_body_bytes)
    snap.is_truncated = true
  end
  return snap
end

---@param raw_http string
---@param secret_values string[]|nil
---@return string
local function redact_raw_http_text(raw_http, secret_values)
  local red_raw = raw_http:gsub("([^\r\n]+)", function(line)
    local prefix, hk = line:match("^([<>]?%s*)([%w%-_%.]+)%s*:")
    if hk and redact.is_sensitive_key(hk) then
      return prefix .. hk .. ": " .. redact.REDACTED
    end
    return line
  end)
  red_raw = red_raw:gsub('("([^"\\]+)"%s*:%s*)"([^"\\]*)"', function(prefix, key, _)
    if redact.is_sensitive_key(key) then
      return prefix .. '"' .. redact.REDACTED .. '"'
    end
    return nil
  end)
  return redact.redact_text(red_raw, secret_values)
end

--- Force reload history from the currently configured file
function M.reload()
  loaded = false
  loaded_file = nil
  ensure_loaded()
end

--- Append a request/response snapshot to persistent redacted history
---@param request_snapshot table|nil
---@param response_snapshot table|nil
---@param opts? { secret_values?: string[] }
---@return table|nil
function M.add(request_snapshot, response_snapshot, opts)
  opts = opts or {}
  local hcfg = history_cfg()
  if hcfg.enabled == false then
    return nil
  end

  ensure_loaded()

  local should_redact = hcfg.redact_secrets ~= false
  local max_body_bytes = hcfg.max_body_bytes or 16384
  local provided_secrets = vim.islist(opts) and opts or (opts.secret_values or {})
  local seen_secrets = {}
  local all_secrets = {}
  for _, sv in ipairs(provided_secrets) do
    add_secret_value(seen_secrets, all_secrets, sv)
  end
  extract_secrets_from_request(seen_secrets, all_secrets, request_snapshot)
  if type(response_snapshot) == "table" and type(response_snapshot.request) == "table" then
    extract_secrets_from_request(seen_secrets, all_secrets, response_snapshot.request)
  end

  local req_snap
  local resp_snap
  if should_redact then
    req_snap = redact_request_snapshot(request_snapshot, all_secrets, max_body_bytes)

    local resp_work = vim.deepcopy(response_snapshot or {})
    local nested_req = resp_work.request
    resp_work.request = nil
    local ct = resp_work.content_type or ""

    if type(resp_work.body) == "string" and resp_work.body ~= "" then
      resp_work.body = redact.redact_body(resp_work.body, ct, all_secrets)
      if #resp_work.body > max_body_bytes then
        resp_work.body = resp_work.body:sub(1, max_body_bytes)
        resp_work.is_truncated = true
      end
    end
    if type(resp_work.raw_body) == "string" and resp_work.raw_body ~= "" then
      resp_work.raw_body = redact.redact_body(resp_work.raw_body, ct, all_secrets)
      if #resp_work.raw_body > max_body_bytes then
        resp_work.raw_body = resp_work.raw_body:sub(1, max_body_bytes)
        resp_work.is_truncated = true
      end
    end
    if type(resp_work.raw_http) == "string" and resp_work.raw_http ~= "" then
      local red_raw = redact_raw_http_text(resp_work.raw_http, all_secrets)
      if #red_raw > max_body_bytes then
        red_raw = red_raw:sub(1, max_body_bytes)
      end
      resp_work.raw_http = red_raw
    end

    resp_snap = redact.redact_response(resp_work, all_secrets) or {}
    if type(nested_req) == "table" then
      resp_snap.request = redact_request_snapshot(nested_req, all_secrets, max_body_bytes)
    end
  else
    req_snap = vim.deepcopy(request_snapshot or {})
    if type(req_snap.body) == "string" and #req_snap.body > max_body_bytes then
      req_snap.body = req_snap.body:sub(1, max_body_bytes)
      req_snap.is_truncated = true
    end
    if type(req_snap.formatted_body) == "string" and #req_snap.formatted_body > max_body_bytes then
      req_snap.formatted_body = req_snap.formatted_body:sub(1, max_body_bytes)
      req_snap.is_truncated = true
    end

    resp_snap = vim.deepcopy(response_snapshot or {})
    if type(resp_snap.body) == "string" and #resp_snap.body > max_body_bytes then
      resp_snap.body = resp_snap.body:sub(1, max_body_bytes)
      resp_snap.is_truncated = true
    end
    if type(resp_snap.raw_body) == "string" and #resp_snap.raw_body > max_body_bytes then
      resp_snap.raw_body = resp_snap.raw_body:sub(1, max_body_bytes)
      resp_snap.is_truncated = true
    end
    if type(resp_snap.raw_http) == "string" and #resp_snap.raw_http > max_body_bytes then
      resp_snap.raw_http = resp_snap.raw_http:sub(1, max_body_bytes)
    end
  end

  seq = seq + 1
  local method = tostring(req_snap.method or "GET"):upper()
  local url = tostring(req_snap.url or "")
  local raw_url_src = (request_snapshot and request_snapshot.raw_url) or url
  local raw_url = should_redact and redact.redact_url(tostring(raw_url_src), all_secrets) or tostring(raw_url_src)

  local entry_id = vim.fn.sha256(string.format("%d:%d:%s:%s", vim.uv.hrtime(), seq, method, url))
  local entry = {
    id = entry_id,
    name = req_snap.name or "API Request",
    method = method,
    url = url,
    raw_url = raw_url,
    status_code = tonumber(resp_snap.status_code) or 0,
    time = resp_snap.time_duration or "0ms",
    duration_ms = tonumber(resp_snap.duration_ms) or 0,
    timestamp = resp_snap.timestamp or req_snap.timestamp or os.date("%H:%M:%S"),
    date = resp_snap.date or req_snap.date or os.date("%Y-%m-%d"),
    redacted = should_redact,
    request = req_snap,
    response = resp_snap,
  }

  local max_entries = hcfg.max_entries or 50
  if max_entries > 0 then
    table.insert(entries, 1, entry)
    while #entries > max_entries do
      table.remove(entries)
    end
  end

  save_to_disk()
  return entry
end

---@param status_code integer
---@param filter_status any
---@return boolean
local function matches_status(status_code, filter_status)
  if filter_status == nil then
    return true
  end
  if type(filter_status) == "number" then
    return status_code == filter_status
  end
  if type(filter_status) == "string" then
    local lower = filter_status:lower()
    local class_digit = lower:match("^(%d)xx$")
    if class_digit then
      local base = tonumber(class_digit) * 100
      return status_code >= base and status_code < (base + 100)
    end
    local num = tonumber(lower)
    if num then
      return status_code == num
    end
  end
  return true
end

--- List recorded history entries with optional filtering
---@param filter_opts? { method?: string, status?: integer|string, status_class?: string, query?: string, search?: string, limit?: integer }
---@return table[]
function M.list(filter_opts)
  ensure_loaded()
  filter_opts = filter_opts or {}

  local limit = tonumber(filter_opts.limit)
  if limit and limit <= 0 then
    return {}
  end

  local method_filter = type(filter_opts.method) == "string" and filter_opts.method ~= "" and filter_opts.method:upper()
    or nil
  local search = filter_opts.query or filter_opts.search
  local search_lower = (type(search) == "string" and search ~= "") and search:lower() or nil

  local result = {}
  for _, entry in ipairs(entries) do
    local ok = true
    local code = tonumber(entry.status_code) or 0
    if method_filter and tostring(entry.method or ""):upper() ~= method_filter then
      ok = false
    end
    if ok and filter_opts.status ~= nil and not matches_status(code, filter_opts.status) then
      ok = false
    end
    if ok and filter_opts.status_class ~= nil and not matches_status(code, filter_opts.status_class) then
      ok = false
    end
    if ok and search_lower then
      local haystack = string
        .format(
          "%s %s %s %s %s",
          tostring(entry.name or ""),
          tostring(entry.method or ""),
          tostring(entry.url or ""),
          tostring(entry.raw_url or ""),
          tostring(entry.status_code or "")
        )
        :lower()
      if not haystack:find(search_lower, 1, true) then
        ok = false
      end
    end

    if ok then
      table.insert(result, vim.deepcopy(entry))
      if limit and #result >= limit then
        break
      end
    end
  end

  return result
end

--- Delete a single history entry by ID and persist atomically at 0600
---@param id string
---@return boolean, string|nil
function M.delete(id)
  if type(id) ~= "string" or id == "" then
    return false, "Invalid history entry id"
  end
  ensure_loaded()

  local removed = false
  for i = #entries, 1, -1 do
    if entries[i].id == id then
      table.remove(entries, i)
      removed = true
      break
    end
  end

  if not removed then
    return false, "History entry not found: " .. id
  end

  return save_to_disk()
end

--- Clear all recorded history entries in memory and on disk
---@return boolean, string|nil
function M.clear()
  entries = {}
  loaded = true
  loaded_file = history_cfg().file
  return save_to_disk()
end

--- Convert a history entry back into a replayable PostmanRequest table
---@param entry table|nil
---@return table|nil
function M.to_replay_request(entry)
  if type(entry) ~= "table" then
    return nil
  end
  local req = type(entry.request) == "table" and entry.request or {}
  local raw_url = (type(entry.raw_url) == "string" and entry.raw_url ~= "") and entry.raw_url
    or (type(req.raw_url) == "string" and req.raw_url ~= "") and req.raw_url
    or entry.url
    or req.url
    or ""

  local body_mode = req.body_mode
  if not body_mode or body_mode == "" then
    body_mode = (req.body and req.body ~= "") and "raw" or "none"
  end

  return {
    id = tostring(entry.id or req.id or ""),
    name = tostring(entry.name or req.name or "History Replay"),
    method = tostring(entry.method or req.method or "GET"):upper(),
    url = raw_url,
    raw_url = raw_url,
    query_params = vim.deepcopy(req.query_params or {}),
    headers = vim.deepcopy(req.headers or {}),
    header_list = vim.deepcopy(req.header_list or {}),
    body_mode = body_mode,
    body = req.body,
    urlencoded = vim.deepcopy(req.urlencoded or {}),
    formdata = vim.deepcopy(req.formdata or {}),
    auth = type(req.auth) == "table" and vim.deepcopy(req.auth) or nil,
    redacted = entry.redacted == true,
    insecure = (req.tls_insecure == true) or (req.insecure == true),
  }
end

return M
