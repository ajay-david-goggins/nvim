-- =============================================================================
-- lua/postman/auth.lua
-- Authentication Parser, Inheritance Resolver & Credential Applicator
-- (Level 2 -> config, utils/validate)
-- =============================================================================

local config = require("postman.config")
local validate = require("postman.utils.validate")

local M = {}

---@param entries any
---@param target_key string
---@return string|nil
local function find_kv(entries, target_key)
  if type(entries) ~= "table" then
    return nil
  end
  if not vim.islist(entries) then
    if entries[target_key] ~= nil then
      return tostring(entries[target_key])
    end
    return nil
  end
  for _, item in ipairs(entries) do
    if type(item) == "table" and item.key == target_key then
      return tostring(item.value or "")
    end
  end
  return nil
end

--- Convert a Postman v2.1 auth object into canonical PostmanAuth
---@param auth_raw table|nil
---@return table|nil
function M.from_postman(auth_raw)
  if type(auth_raw) ~= "table" or not auth_raw.type then
    return nil
  end

  local auth_type = tostring(auth_raw.type):lower()
  if auth_type == "noauth" then
    return { type = "noauth", raw = vim.deepcopy(auth_raw) }
  elseif auth_type == "inherit" then
    return { type = "inherit", raw = vim.deepcopy(auth_raw) }
  elseif auth_type == "bearer" then
    local token = find_kv(auth_raw.bearer, "token")
    if token == nil and type(auth_raw.bearer) == "table" and vim.islist(auth_raw.bearer) then
      for _, b in ipairs(auth_raw.bearer) do
        if type(b) == "table" and b.type == "string" and b.value ~= nil then
          token = tostring(b.value)
          break
        end
      end
    end
    return {
      type = "bearer",
      bearer = { token = token or "" },
      raw = vim.deepcopy(auth_raw),
    }
  elseif auth_type == "basic" then
    return {
      type = "basic",
      basic = {
        username = find_kv(auth_raw.basic, "username") or "",
        password = find_kv(auth_raw.basic, "password") or "",
      },
      raw = vim.deepcopy(auth_raw),
    }
  elseif auth_type == "apikey" then
    local target = (find_kv(auth_raw.apikey, "in") or find_kv(auth_raw.apikey, "target") or "header"):lower()
    if target ~= "query" then
      target = "header"
    end
    return {
      type = "apikey",
      apikey = {
        key = find_kv(auth_raw.apikey, "key") or "",
        value = find_kv(auth_raw.apikey, "value") or "",
        target = target,
      },
      raw = vim.deepcopy(auth_raw),
    }
  end

  -- Preserve unsupported Postman v2.1 auth types (oauth2, awsv4, digest, etc.) passively
  return {
    type = auth_type,
    raw = vim.deepcopy(auth_raw),
  }
end

---@param auth_tbl table
---@return string
local function extract_bearer_token(auth_tbl)
  if type(auth_tbl.bearer) == "table" then
    if not vim.islist(auth_tbl.bearer) and auth_tbl.bearer.token ~= nil then
      return tostring(auth_tbl.bearer.token)
    end
    local kv = find_kv(auth_tbl.bearer, "token")
    if kv ~= nil then
      return kv
    end
  end
  if auth_tbl.token ~= nil then
    return tostring(auth_tbl.token)
  end
  return ""
end

---@param auth_tbl table
---@return string, string
local function extract_basic_creds(auth_tbl)
  local user, pass = nil, nil
  if type(auth_tbl.basic) == "table" then
    if not vim.islist(auth_tbl.basic) then
      user = auth_tbl.basic.username
      pass = auth_tbl.basic.password
    else
      user = find_kv(auth_tbl.basic, "username")
      pass = find_kv(auth_tbl.basic, "password")
    end
  end
  if user == nil then
    user = auth_tbl.username
  end
  if pass == nil then
    pass = auth_tbl.password
  end
  return tostring(user or ""), tostring(pass or "")
end

---@param auth_tbl table
---@return string, string, string
local function extract_apikey_creds(auth_tbl)
  local key, value, target = nil, nil, nil
  if type(auth_tbl.apikey) == "table" then
    if not vim.islist(auth_tbl.apikey) then
      key = auth_tbl.apikey.key
      value = auth_tbl.apikey.value
      target = auth_tbl.apikey.target or auth_tbl.apikey["in"]
    else
      key = find_kv(auth_tbl.apikey, "key")
      value = find_kv(auth_tbl.apikey, "value")
      target = find_kv(auth_tbl.apikey, "in") or find_kv(auth_tbl.apikey, "target")
    end
  end
  if key == nil then
    key = auth_tbl.key
  end
  if value == nil then
    value = auth_tbl.value
  end
  if target == nil then
    target = auth_tbl.target or auth_tbl["in"]
  end
  local norm_target = tostring(target or "header"):lower()
  if norm_target ~= "query" then
    norm_target = "header"
  end
  return tostring(key or ""), tostring(value or ""), norm_target
end

--- Convert canonical PostmanAuth back into Postman v2.1 auth JSON structure
---@param auth_obj table|nil
---@return table|nil
function M.to_postman(auth_obj)
  if type(auth_obj) ~= "table" or not auth_obj.type then
    return nil
  end
  local atype = tostring(auth_obj.type):lower()
  if atype == "inherit" then
    return nil
  elseif atype == "noauth" then
    return { type = "noauth" }
  elseif atype == "bearer" then
    local token = extract_bearer_token(auth_obj)
    return {
      type = "bearer",
      bearer = {
        { key = "token", value = token, type = "string" },
      },
    }
  elseif atype == "basic" then
    local user, pass = extract_basic_creds(auth_obj)
    return {
      type = "basic",
      basic = {
        { key = "username", value = user, type = "string" },
        { key = "password", value = pass, type = "string" },
      },
    }
  elseif atype == "apikey" then
    local key, value, target = extract_apikey_creds(auth_obj)
    return {
      type = "apikey",
      apikey = {
        { key = "key", value = key, type = "string" },
        { key = "value", value = value, type = "string" },
        { key = "in", value = target, type = "string" },
      },
    }
  end
  if type(auth_obj.raw) == "table" then
    return vim.deepcopy(auth_obj.raw)
  end
  local copy = vim.deepcopy(auth_obj)
  copy.type = atype
  return copy
end

--- Resolve effective auth across Request -> Folder ancestors (nearest first) -> Collection.
--- Stops inheritance immediately if an explicit `noauth` is encountered.
---@param request table|nil
---@param ancestors? table[]
---@param collection? table|nil
---@return table
function M.resolve(request, ancestors, collection)
  local candidates = {}
  if type(request) == "table" and request.auth ~= nil then
    table.insert(candidates, request.auth)
  end
  if type(ancestors) == "table" then
    for i = #ancestors, 1, -1 do
      local folder = ancestors[i]
      if type(folder) == "table" and folder.auth ~= nil then
        table.insert(candidates, folder.auth)
      end
    end
  end
  if type(collection) == "table" and collection.auth ~= nil then
    table.insert(candidates, collection.auth)
  end

  for _, candidate in ipairs(candidates) do
    if type(candidate) == "table" and candidate.type ~= nil then
      local ctype = tostring(candidate.type):lower()
      if ctype ~= "" and ctype ~= "inherit" then
        if ctype == "noauth" then
          return { type = "noauth" }
        end
        local resolved = vim.deepcopy(candidate)
        resolved.type = ctype
        return resolved
      end
    end
  end

  return { type = "noauth" }
end

---@param headers table<string, string>
---@param key string
---@param value string
local function set_header_ci(headers, key, value)
  local target_lower = key:lower()
  for existing_key, _ in pairs(headers) do
    if type(existing_key) == "string" and existing_key:lower() == target_lower then
      headers[existing_key] = nil
    end
  end
  headers[key] = value
end

---@param url string
---@param key string
---@param value string
---@return string
local function append_query_param(url, key, value)
  local base, frag = url:match("^([^#]*)(#.*)$")
  if not base then
    base = url
    frag = ""
  end
  local encoded = validate.encode_form_component(key) .. "=" .. validate.encode_form_component(value)
  local sep
  if base:find("?", 1, true) then
    local last = base:sub(-1)
    sep = (last == "?" or last == "&") and "" or "&"
  else
    sep = "?"
  end
  return base .. sep .. encoded .. frag
end

--- Apply resolved authentication credentials to URL and headers with optional variable interpolation.
---@param resolved_auth table|nil
---@param url string
---@param headers table<string, string>|nil
---@param interpolate_fn? fun(s: string): string
---@return { url: string, headers: table<string, string>, auth_type: string }
function M.apply(resolved_auth, url, headers, interpolate_fn)
  local _ = config.get()
  local out_headers = vim.deepcopy(headers or {})
  local out_url = tostring(url or "")
  local interp = interpolate_fn or function(s)
    return s == nil and "" or tostring(s)
  end

  if type(resolved_auth) ~= "table" or not resolved_auth.type then
    return { url = out_url, headers = out_headers, auth_type = "noauth" }
  end

  local auth_type = tostring(resolved_auth.type):lower()
  if auth_type == "noauth" or auth_type == "inherit" then
    return { url = out_url, headers = out_headers, auth_type = auth_type }
  end

  if auth_type == "bearer" then
    local raw_token = extract_bearer_token(resolved_auth)
    local token = interp(raw_token)
    set_header_ci(out_headers, "Authorization", "Bearer " .. token)
  elseif auth_type == "basic" then
    local raw_user, raw_pass = extract_basic_creds(resolved_auth)
    local user = interp(raw_user)
    local pass = interp(raw_pass)
    local encoded = vim.base64.encode(user .. ":" .. pass)
    set_header_ci(out_headers, "Authorization", "Basic " .. encoded)
  elseif auth_type == "apikey" then
    local raw_key, raw_value, target = extract_apikey_creds(resolved_auth)
    local key = interp(raw_key)
    local value = interp(raw_value)
    if key ~= "" then
      if target == "query" then
        out_url = append_query_param(out_url, key, value)
      else
        set_header_ci(out_headers, key, value)
      end
    end
  end

  return {
    url = out_url,
    headers = out_headers,
    auth_type = auth_type,
  }
end

return M
