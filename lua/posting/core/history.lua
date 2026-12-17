-- =============================================================================
-- lua/posting/core/history.lua
-- Persistent request/response history (max 100 entries) with secret redaction
-- =============================================================================

local variables = require("posting.core.variables")

local M = {}

local MAX_ENTRIES = 100
local MAX_BODY_BYTES = 16384
local REDACTED = "[REDACTED]"

---@type table[]
local entries = {}
local loaded = false

---@return string
local function history_path()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "posting_history.json")
end

--- Redact userinfo and sensitive query params from a URL
---@param url string|nil
---@return string
local function redact_url(url)
  if type(url) ~= "string" or url == "" then
    return ""
  end
  local out = url:gsub("^([%a][%w%+%-%.]*://)([^/%?#]+)@", "%1" .. REDACTED .. "@")
  local base_and_q, frag = out:match("^([^#]*)(#.*)$")
  if not base_and_q then
    base_and_q = out
    frag = ""
  end
  local base, query = base_and_q:match("^([^%?]*)%?(.*)$")
  if base and query then
    local parts = {}
    for seg in (query .. "&"):gmatch("([^&]*)&") do
      local eq = seg:find("=", 1, true)
      if eq then
        local k = seg:sub(1, eq - 1)
        if variables.is_secret_name(k) or k:lower() == "auth" or k:lower() == "code" then
          table.insert(parts, k .. "=" .. REDACTED)
        else
          table.insert(parts, seg)
        end
      elseif seg ~= "" then
        table.insert(parts, seg)
      end
    end
    out = base .. "?" .. table.concat(parts, "&") .. frag
  end
  return out
end

--- Redact sensitive headers in a `{ name, value }` list
---@param headers table[]|nil
---@return table[]
local function redact_headers(headers)
  if type(headers) ~= "table" then
    return {}
  end
  local out = {}
  for _, h in ipairs(headers) do
    if type(h) == "table" and h.name then
      local copy = vim.deepcopy(h)
      if variables.is_secret_name(h.name) then
        copy.value = REDACTED
      elseif type(copy.value) == "string" then
        copy.value = copy.value:gsub("^([Bb][Ee][Aa][Rr][Ee][Rr]%s+).+$", "%1" .. REDACTED)
        copy.value = copy.value:gsub("^([Bb][Aa][Ss][Ii][Cc]%s+).+$", "%1" .. REDACTED)
      end
      table.insert(out, copy)
    end
  end
  return out
end

--- Recursively redact sensitive keys in decoded JSON tables
---@param tbl any
---@param force? boolean
---@return any
local function redact_json_value(tbl, force)
  if type(tbl) ~= "table" then
    return force and REDACTED or tbl
  end
  if vim.islist(tbl) then
    local arr = {}
    for i, item in ipairs(tbl) do
      arr[i] = redact_json_value(item, force)
    end
    return arr
  end
  local out = {}
  for k, v in pairs(tbl) do
    local sens = force or (type(k) == "string" and variables.is_secret_name(k))
    if type(v) == "table" then
      out[k] = redact_json_value(v, sens)
    elseif sens and v ~= nil then
      out[k] = REDACTED
    else
      out[k] = v
    end
  end
  return out
end

--- Redact sensitive fields in a body string and truncate to MAX_BODY_BYTES
---@param body string|nil
---@return string
local function redact_body(body)
  if type(body) ~= "string" or body == "" then
    return ""
  end
  local out = body
  if out:match("^%s*[%{%[]") then
    local ok, decoded = pcall(vim.json.decode, out)
    if ok and type(decoded) == "table" then
      local ok_enc, encoded = pcall(vim.json.encode, redact_json_value(decoded, false))
      if ok_enc and type(encoded) == "string" then
        out = encoded
      end
    end
  end
  if #out > MAX_BODY_BYTES then
    out = out:sub(1, MAX_BODY_BYTES) .. "\n... [truncated]"
  end
  return out
end

--- Build a redacted snapshot of a request
---@param req table
---@return table
local function redact_request(req)
  local auth = type(req.auth) == "table" and vim.deepcopy(req.auth) or {}
  if type(auth.bearer) == "table" and auth.bearer.token and auth.bearer.token ~= "" then
    auth.bearer.token = REDACTED
  end
  if type(auth.basic) == "table" and auth.basic.password and auth.basic.password ~= "" then
    auth.basic.password = REDACTED
  end
  if type(auth.custom) == "table" and auth.custom.value and auth.custom.value ~= "" then
    auth.custom.value = REDACTED
  end

  local body = type(req.body) == "table" and vim.deepcopy(req.body) or {}
  if type(body.raw) == "string" then
    body.raw = redact_body(body.raw)
  end
  if type(body.form) == "table" then
    for _, row in ipairs(body.form) do
      if type(row) == "table" and variables.is_secret_name(row.name) then
        row.value = REDACTED
      end
    end
  end

  return {
    name = req.name or "Untitled",
    method = tostring(req.method or "GET"):upper(),
    url = redact_url(req.url),
    headers = redact_headers(req.headers),
    params = vim.deepcopy(req.params or {}),
    path_params = vim.deepcopy(req.path_params or {}),
    body = body,
    auth = auth,
    file_path = req.file_path,
  }
end

--- Build a redacted snapshot of a response
---@param resp table|nil
---@return table|nil
local function redact_response(resp)
  if type(resp) ~= "table" then
    return nil
  end
  local cookies = {}
  for _, c in ipairs(resp.cookies or {}) do
    if type(c) == "table" then
      local copy = vim.deepcopy(c)
      copy.value = REDACTED
      table.insert(cookies, copy)
    end
  end
  return {
    status = resp.status or 0,
    status_text = resp.status_text or "",
    headers = redact_headers(resp.headers),
    cookies = cookies,
    body = redact_body(resp.body or resp.raw_body),
    size_bytes = resp.size_bytes or 0,
    duration_ms = resp.duration_ms or 0,
    timings = vim.deepcopy(resp.timings or {}),
    redirect_count = resp.redirect_count or 0,
    effective_url = redact_url(resp.effective_url),
    error = resp.error,
  }
end

--- Persist current entries list to disk
---@return boolean
local function save_to_disk()
  local path = history_path()
  local parent = vim.fs.dirname(path)
  if parent and parent ~= "" then
    vim.fn.mkdir(parent, "p")
  end
  local ok_enc, encoded = pcall(vim.json.encode, entries)
  if not ok_enc or type(encoded) ~= "string" then
    return false
  end
  local f = io.open(path, "w")
  if not f then
    return false
  end
  f:write(encoded)
  f:close()
  return true
end

--- Load history entries from disk.
---@return table[]
function M.load()
  local path = history_path()
  local f = io.open(path, "r")
  if not f then
    entries = {}
    loaded = true
    return entries
  end
  local raw = f:read("*a") or ""
  f:close()

  if vim.trim(raw) == "" then
    entries = {}
    loaded = true
    return entries
  end

  local ok, decoded = pcall(vim.json.decode, raw)
  if ok and type(decoded) == "table" and vim.islist(decoded) then
    entries = decoded
  else
    entries = {}
  end
  loaded = true
  return entries
end

--- Append a request/response pair (redacted) to history and persist up to 100 entries.
---@param req table
---@param resp table|nil
---@return table[]
function M.append(req, resp)
  if not loaded then
    M.load()
  end
  if type(req) ~= "table" then
    return entries
  end

  local red_req = redact_request(req)
  local red_resp = redact_response(resp)

  local entry = {
    id = tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999)),
    timestamp = os.date("%H:%M:%S"),
    date = os.date("%Y-%m-%d"),
    name = red_req.name,
    method = red_req.method,
    url = red_req.url,
    status = red_resp and red_resp.status or 0,
    status_text = red_resp and red_resp.status_text or "",
    duration_ms = red_resp and red_resp.duration_ms or 0,
    size_bytes = red_resp and red_resp.size_bytes or 0,
    error = red_resp and red_resp.error or nil,
    request = red_req,
    response = red_resp,
  }

  table.insert(entries, 1, entry)
  while #entries > MAX_ENTRIES do
    table.remove(entries)
  end

  save_to_disk()
  return entries
end

--- Return all history entries (newest first).
---@return table[]
function M.list()
  if not loaded then
    M.load()
  end
  return entries
end

--- Remove a single history entry by id and persist.
---@param id string
---@return boolean
function M.remove(id)
  if not loaded then
    M.load()
  end
  if not id then
    return false
  end
  for i, e in ipairs(entries) do
    if e.id == id then
      table.remove(entries, i)
      return save_to_disk()
    end
  end
  return false
end

--- Clear all history entries in memory and on disk.
---@return boolean
function M.clear()
  entries = {}
  loaded = true
  return save_to_disk()
end

return M
