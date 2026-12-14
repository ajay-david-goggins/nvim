-- =============================================================================
-- lua/posting/core/import_export.lua
-- cURL parser/exporter, Postman v2.1 & OpenAPI 3.x / Swagger 2.0 importers
-- =============================================================================

local state = require("posting.state")
local storage = require("posting.core.storage")
local collections = require("posting.core.collections")
local variables = require("posting.core.variables")

local M = {}

--- POSIX single-quote shell escaping
---@param s string
---@return string
local function shell_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

--- Tokenize a shell command string into arguments (handling quotes, escapes, and `\` line continuations)
---@param cmd_str string
---@return string[]|nil, string|nil
local function tokenize_shell(cmd_str)
  -- Join backslash-newline line continuations
  local s = cmd_str:gsub("\\\r?\n", " ")
  local tokens = {}
  local cur = {}
  local in_token = false
  local i = 1
  local len = #s

  while i <= len do
    local ch = s:sub(i, i)
    if ch:match("%s") then
      if in_token then
        table.insert(tokens, table.concat(cur))
        cur = {}
        in_token = false
      end
      i = i + 1
    elseif ch == "'" then
      in_token = true
      local close_sq = s:find("'", i + 1, true)
      if not close_sq then
        return nil, "Unterminated single quote in cURL command"
      end
      table.insert(cur, s:sub(i + 1, close_sq - 1))
      i = close_sq + 1
    elseif ch == "$" and s:sub(i + 1, i + 1) == "'" then
      in_token = true
      i = i + 2
      while i <= len do
        local c = s:sub(i, i)
        if c == "\\" and i < len then
          local nxt = s:sub(i + 1, i + 1)
          if nxt == "n" then
            table.insert(cur, "\n")
          elseif nxt == "r" then
            table.insert(cur, "\r")
          elseif nxt == "t" then
            table.insert(cur, "\t")
          else
            table.insert(cur, nxt)
          end
          i = i + 2
        elseif c == "'" then
          i = i + 1
          break
        else
          table.insert(cur, c)
          i = i + 1
        end
      end
    elseif ch == '"' then
      in_token = true
      i = i + 1
      local closed = false
      while i <= len do
        local c = s:sub(i, i)
        if c == "\\" and i < len then
          local nxt = s:sub(i + 1, i + 1)
          if nxt == '"' or nxt == "\\" or nxt == "$" or nxt == "`" then
            table.insert(cur, nxt)
          else
            table.insert(cur, "\\" .. nxt)
          end
          i = i + 2
        elseif c == '"' then
          closed = true
          i = i + 1
          break
        else
          table.insert(cur, c)
          i = i + 1
        end
      end
      if not closed then
        return nil, "Unterminated double quote in cURL command"
      end
    elseif ch == "\\" and i < len then
      in_token = true
      table.insert(cur, s:sub(i + 1, i + 1))
      i = i + 2
    else
      in_token = true
      table.insert(cur, ch)
      i = i + 1
    end
  end

  if in_token then
    table.insert(tokens, table.concat(cur))
  end
  return tokens, nil
end

--- Percent-decode a URL component
---@param str string
---@return string
local function url_decode(str)
  return (tostring(str):gsub("+", " "):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

--- Parse a `curl ...` command string into a partial Posting request table.
---@param cmd_str string
---@return table|nil, string|nil
function M.parse_curl(cmd_str)
  if type(cmd_str) ~= "string" or vim.trim(cmd_str) == "" then
    return nil, "Empty cURL command"
  end

  local tokens, terr = tokenize_shell(cmd_str)
  if not tokens then
    return nil, terr
  end
  if #tokens == 0 then
    return nil, "Empty cURL command"
  end

  local idx = 1
  if tokens[1] == "curl" or tokens[1]:match("/curl$") then
    idx = 2
  end

  local method = nil
  local url = nil
  local headers = {}
  local data_parts = {}
  local form_parts = {}
  local auth = {
    type = "none",
    bearer = { token = "" },
    basic = { username = "", password = "" },
    custom = { header = "X-API-Key", value = "" },
  }
  local options = {
    follow_redirects = false,
    verify_ssl = true,
    substitute_variables = true,
    timeout = 30,
    proxy = "",
  }
  local is_urlencoded = false

  local function next_arg()
    idx = idx + 1
    return tokens[idx]
  end

  while idx <= #tokens do
    local tok = tokens[idx]
    if tok == "--" then
      local u = next_arg()
      if u and not url then
        url = u
      end
    elseif tok == "-X" or tok == "--request" then
      local m = next_arg()
      if m then
        method = m:upper()
      end
    elseif tok:match("^%-X(.+)$") then
      method = tok:match("^%-X(.+)$"):upper()
    elseif tok == "-H" or tok == "--header" then
      local h = next_arg()
      if h then
        local hk, hv = h:match("^([^:]+):%s*(.*)$")
        if hk then
          hk = vim.trim(hk)
          local lower = hk:lower()
          if lower == "authorization" then
            local btok = hv:match("^[Bb][Ee][Aa][Rr][Ee][Rr]%s+(.+)$")
            if btok then
              auth.type = "bearer"
              auth.bearer.token = vim.trim(btok)
            else
              table.insert(headers, { name = hk, value = hv, enabled = true })
            end
          else
            table.insert(headers, { name = hk, value = hv, enabled = true })
          end
        end
      end
    elseif
      tok == "-d"
      or tok == "--data"
      or tok == "--data-raw"
      or tok == "--data-binary"
      or tok == "--data-ascii"
      or tok == "--data-urlencode"
    then
      if tok == "--data-urlencode" then
        is_urlencoded = true
      end
      local d = next_arg()
      if d then
        table.insert(data_parts, d)
      end
    elseif tok == "-F" or tok == "--form" or tok == "--form-string" then
      local f = next_arg()
      if f then
        local fk, fv = f:match("^([^=]+)=(.*)$")
        if fk then
          table.insert(form_parts, { name = fk, value = fv, enabled = true })
        end
      end
    elseif tok == "-u" or tok == "--user" then
      local u = next_arg()
      if u then
        local user, pass = u:match("^([^:]*):(.*)$")
        auth.type = "basic"
        auth.basic.username = user or u
        auth.basic.password = pass or ""
      end
    elseif tok == "-A" or tok == "--user-agent" then
      local ua = next_arg()
      if ua then
        table.insert(headers, { name = "User-Agent", value = ua, enabled = true })
      end
    elseif tok == "-b" or tok == "--cookie" then
      local ck = next_arg()
      if ck then
        table.insert(headers, { name = "Cookie", value = ck, enabled = true })
      end
    elseif tok == "-k" or tok == "--insecure" then
      options.verify_ssl = false
    elseif tok == "-L" or tok == "--location" then
      options.follow_redirects = true
    elseif tok == "-x" or tok == "--proxy" then
      local p = next_arg()
      if p then
        options.proxy = p
      end
    elseif tok == "-m" or tok == "--max-time" then
      local t = next_arg()
      if t and tonumber(t) then
        options.timeout = tonumber(t)
      end
    elseif tok == "--url" then
      local u = next_arg()
      if u then
        url = u
      end
    elseif tok:sub(1, 1) ~= "-" and not url then
      url = tok
    end
    idx = idx + 1
  end

  if not url or url == "" then
    return nil, "No URL found in cURL command"
  end

  -- Extract query parameters from URL if present
  local params = {}
  local base_url, query_str = url:match("^([^%?]+)%?(.*)$")
  if base_url and query_str then
    url = base_url
    for seg in (query_str .. "&"):gmatch("([^&]*)&") do
      if seg ~= "" then
        local eq = seg:find("=", 1, true)
        if eq then
          table.insert(params, {
            name = url_decode(seg:sub(1, eq - 1)),
            value = url_decode(seg:sub(eq + 1)),
            enabled = true,
          })
        else
          table.insert(params, { name = url_decode(seg), value = "", enabled = true })
        end
      end
    end
  end

  -- Determine body
  local body = {
    mode = "none",
    content_type = "application/json",
    raw = "",
    form = {},
  }
  if #form_parts > 0 then
    body.mode = "form"
    body.form = form_parts
    method = method or "POST"
  elseif #data_parts > 0 then
    local joined = table.concat(data_parts, "&")
    local ct_header = nil
    for _, h in ipairs(headers) do
      if h.name:lower() == "content-type" then
        ct_header = h.value:lower()
        break
      end
    end
    if is_urlencoded or (ct_header and ct_header:find("x%-www%-form%-urlencoded")) then
      body.mode = "urlencoded"
      body.content_type = "application/x-www-form-urlencoded"
      for seg in (joined .. "&"):gmatch("([^&]*)&") do
        if seg ~= "" then
          local eq = seg:find("=", 1, true)
          if eq then
            table.insert(body.form, {
              name = url_decode(seg:sub(1, eq - 1)),
              value = url_decode(seg:sub(eq + 1)),
              enabled = true,
            })
          else
            table.insert(body.form, { name = url_decode(seg), value = "", enabled = true })
          end
        end
      end
    else
      body.mode = "raw"
      body.raw = joined
      if ct_header then
        body.content_type = ct_header
      elseif joined:match("^%s*[%{%[]") then
        body.content_type = "application/json"
      else
        body.content_type = "text/plain"
      end
    end
    method = method or "POST"
  end

  method = method or "GET"

  return {
    method = method,
    url = url,
    headers = headers,
    params = params,
    body = body,
    auth = auth,
    options = options,
  }, nil
end

--- Export a Posting request table as a formatted `curl` command string.
---@param req table
---@param vars_map? table<string, string>
---@return string
function M.to_curl(req, vars_map)
  req = type(req) == "table" and req or {}
  local opts = type(req.options) == "table" and req.options or {}
  local should_sub = vars_map ~= nil and opts.substitute_variables ~= false

  local function sub(s)
    if not should_sub then
      return tostring(s or "")
    end
    return variables.substitute(tostring(s or ""), vars_map)
  end

  local method = tostring(req.method or "GET"):upper()
  local url = sub(req.url or "")

  -- Apply path params
  if type(req.path_params) == "table" and #req.path_params > 0 then
    local map = {}
    for _, p in ipairs(req.path_params) do
      if type(p) == "table" and p.name and p.name ~= "" then
        map[sub(p.name)] = sub(p.value or "")
      end
    end
    url = url:gsub("{([%a_][%w_%-]*)}", function(n)
      return map[n] or ("{" .. n .. "}")
    end)
    url = url:gsub("(/):([%a_][%w_]*)", function(sl, n)
      return map[n] and (sl .. map[n]) or (sl .. ":" .. n)
    end)
  end

  -- Apply query params
  local active_params = {}
  for _, p in ipairs(req.params or {}) do
    if type(p) == "table" and p.enabled ~= false and p.name and p.name ~= "" then
      table.insert(active_params, sub(p.name) .. "=" .. sub(p.value or ""))
    end
  end
  if #active_params > 0 then
    local sep = url:find("?", 1, true) and "&" or "?"
    url = url .. sep .. table.concat(active_params, "&")
  end

  local parts = { "curl -X " .. shell_quote(method) }

  if opts.follow_redirects ~= false then
    table.insert(parts, "  -L")
  end
  if opts.verify_ssl == false then
    table.insert(parts, "  -k")
  end
  if opts.timeout and tonumber(opts.timeout) and tonumber(opts.timeout) ~= 30 then
    table.insert(parts, "  --max-time " .. tostring(tonumber(opts.timeout)))
  end
  if opts.proxy and sub(opts.proxy) ~= "" then
    table.insert(parts, "  --proxy " .. shell_quote(sub(opts.proxy)))
  end

  local has_auth_hdr = false
  local has_ct_hdr = false
  for _, h in ipairs(req.headers or {}) do
    if type(h) == "table" and h.enabled ~= false and h.name and h.name ~= "" then
      local hn = sub(h.name)
      local hv = sub(h.value or "")
      if hn:lower() == "authorization" then
        has_auth_hdr = true
      elseif hn:lower() == "content-type" then
        has_ct_hdr = true
      end
      table.insert(parts, "  -H " .. shell_quote(hn .. ": " .. hv))
    end
  end

  local auth = type(req.auth) == "table" and req.auth or {}
  local atype = tostring(auth.type or "none"):lower()
  if atype == "bearer" and type(auth.bearer) == "table" and not has_auth_hdr then
    local tok = sub(auth.bearer.token or "")
    if tok ~= "" then
      table.insert(parts, "  -H " .. shell_quote("Authorization: Bearer " .. tok))
    end
  elseif atype == "basic" and type(auth.basic) == "table" and not has_auth_hdr then
    local u = sub(auth.basic.username or "")
    local p = sub(auth.basic.password or "")
    if u ~= "" or p ~= "" then
      table.insert(parts, "  -u " .. shell_quote(u .. ":" .. p))
    end
  elseif atype == "custom" and type(auth.custom) == "table" then
    local ch = sub(auth.custom.header or "")
    local cv = sub(auth.custom.value or "")
    if ch ~= "" then
      table.insert(parts, "  -H " .. shell_quote(ch .. ": " .. cv))
    end
  end

  local body = type(req.body) == "table" and req.body or {}
  local bmode = tostring(body.mode or "none"):lower()
  if method ~= "GET" and method ~= "HEAD" then
    if bmode == "raw" and body.raw and body.raw ~= "" then
      if not has_ct_hdr and body.content_type and body.content_type ~= "" then
        table.insert(parts, "  -H " .. shell_quote("Content-Type: " .. sub(body.content_type)))
      end
      table.insert(parts, "  --data-binary " .. shell_quote(sub(body.raw)))
    elseif bmode == "urlencoded" then
      if not has_ct_hdr then
        table.insert(parts, "  -H " .. shell_quote("Content-Type: application/x-www-form-urlencoded"))
      end
      for _, row in ipairs(body.form or {}) do
        if type(row) == "table" and row.enabled ~= false and row.name and row.name ~= "" then
          table.insert(parts, "  --data-urlencode " .. shell_quote(sub(row.name) .. "=" .. sub(row.value or "")))
        end
      end
    elseif bmode == "form" then
      for _, row in ipairs(body.form or {}) do
        if type(row) == "table" and row.enabled ~= false and row.name and row.name ~= "" then
          table.insert(parts, "  --form-string " .. shell_quote(sub(row.name) .. "=" .. sub(row.value or "")))
        end
      end
    end
  end

  table.insert(parts, "  " .. shell_quote(url))
  return table.concat(parts, " \\\n")
end

--- Convert Postman `{{var}}` syntax to Posting `${var}` syntax
---@param s any
---@return string
local function convert_postman_vars(s)
  if type(s) ~= "string" then
    return tostring(s or "")
  end
  return (s:gsub("{{(.-)}}", "${%1}"))
end

--- Sanitize name for filename
---@param name string
---@return string
local function safe_slug(name)
  local s = vim.trim(tostring(name or "")):gsub("[^%w%-%_]+", "_"):gsub("^_+", ""):gsub("_+$", ""):lower()
  return s ~= "" and s or "request"
end

--- Generate a unique `.posting.yaml` path in `dir`
---@param dir string
---@param name string
---@return string
local function unique_request_path(dir, name)
  local slug = safe_slug(name)
  local candidate = vim.fs.joinpath(dir, slug .. ".posting.yaml")
  local i = 1
  while vim.uv.fs_stat(candidate) do
    candidate = vim.fs.joinpath(dir, string.format("%s_%d.posting.yaml", slug, i))
    i = i + 1
  end
  return candidate
end

--- Convert a Postman auth object to Posting auth table
---@param pm_auth table|nil
---@return table
local function map_postman_auth(pm_auth)
  local auth = {
    type = "none",
    bearer = { token = "" },
    basic = { username = "", password = "" },
    custom = { header = "X-API-Key", value = "" },
  }
  if type(pm_auth) ~= "table" then
    return auth
  end
  local atype = tostring(pm_auth.type or ""):lower()
  local function kv_lookup(list, target)
    if type(list) ~= "table" then
      return ""
    end
    for _, item in ipairs(list) do
      if type(item) == "table" and item.key == target then
        return convert_postman_vars(item.value or "")
      end
    end
    return ""
  end

  if atype == "bearer" then
    auth.type = "bearer"
    auth.bearer.token = kv_lookup(pm_auth.bearer, "token")
  elseif atype == "basic" then
    auth.type = "basic"
    auth.basic.username = kv_lookup(pm_auth.basic, "username")
    auth.basic.password = kv_lookup(pm_auth.basic, "password")
  elseif atype == "apikey" then
    auth.type = "custom"
    auth.custom.header = kv_lookup(pm_auth.apikey, "key")
    if auth.custom.header == "" then
      auth.custom.header = "X-API-Key"
    end
    auth.custom.value = kv_lookup(pm_auth.apikey, "value")
  end
  return auth
end

--- Import a Postman Collection v2.1 JSON file into `dest_dir`.
---@param json_path string
---@param dest_dir string
---@return integer, string|nil
function M.import_postman_v21(json_path, dest_dir)
  if type(json_path) ~= "string" or json_path == "" then
    return 0, "Invalid JSON path"
  end
  local f, err = io.open(json_path, "r")
  if not f then
    return 0, "Failed to open Postman file: " .. tostring(err)
  end
  local raw = f:read("*a") or ""
  f:close()

  local ok, data = pcall(vim.json.decode, raw)
  if not ok or type(data) ~= "table" then
    return 0, "Invalid Postman JSON"
  end

  vim.fn.mkdir(dest_dir, "p")
  local count = 0

  local function walk_items(items, cur_dir)
    if type(items) ~= "table" then
      return
    end
    for _, item in ipairs(items) do
      if type(item) == "table" then
        if type(item.item) == "table" then
          -- Folder
          local folder_name = vim.trim(tostring(item.name or "folder")):gsub("[/\\]", "_")
          local sub_dir = vim.fs.joinpath(cur_dir, folder_name)
          vim.fn.mkdir(sub_dir, "p")
          walk_items(item.item, sub_dir)
        elseif type(item.request) == "table" then
          local pr = item.request
          local url_str = ""
          local params = {}
          local path_params = {}

          if type(pr.url) == "string" then
            url_str = convert_postman_vars(pr.url)
          elseif type(pr.url) == "table" then
            url_str = convert_postman_vars(pr.url.raw or "")
            -- Strip query string from raw URL if structured query array is present
            if type(pr.url.query) == "table" and #pr.url.query > 0 then
              url_str = url_str:match("^([^%?]*)") or url_str
              for _, q in ipairs(pr.url.query) do
                if type(q) == "table" and q.key then
                  table.insert(params, {
                    name = convert_postman_vars(q.key),
                    value = convert_postman_vars(q.value or ""),
                    enabled = not q.disabled,
                  })
                end
              end
            end
            for _, v in ipairs(pr.url.variable or {}) do
              if type(v) == "table" and v.key then
                table.insert(path_params, {
                  name = convert_postman_vars(v.key),
                  value = convert_postman_vars(v.value or ""),
                })
              end
            end
          end

          local headers = {}
          for _, h in ipairs(pr.header or {}) do
            if type(h) == "table" and h.key then
              table.insert(headers, {
                name = convert_postman_vars(h.key),
                value = convert_postman_vars(h.value or ""),
                enabled = not h.disabled,
              })
            end
          end

          local body = {
            mode = "none",
            content_type = "application/json",
            raw = "",
            form = {},
          }
          if type(pr.body) == "table" then
            local bmode = tostring(pr.body.mode or ""):lower()
            if bmode == "raw" then
              body.mode = "raw"
              body.raw = convert_postman_vars(pr.body.raw or "")
              local lang = pr.body.options and pr.body.options.raw and pr.body.options.raw.language
              if lang == "json" then
                body.content_type = "application/json"
              elseif lang == "xml" then
                body.content_type = "application/xml"
              elseif lang == "text" then
                body.content_type = "text/plain"
              end
            elseif bmode == "urlencoded" then
              body.mode = "urlencoded"
              body.content_type = "application/x-www-form-urlencoded"
              for _, kv in ipairs(pr.body.urlencoded or {}) do
                if type(kv) == "table" and kv.key then
                  table.insert(body.form, {
                    name = convert_postman_vars(kv.key),
                    value = convert_postman_vars(kv.value or ""),
                    enabled = not kv.disabled,
                  })
                end
              end
            elseif bmode == "formdata" then
              body.mode = "form"
              body.content_type = "multipart/form-data"
              for _, kv in ipairs(pr.body.formdata or {}) do
                if type(kv) == "table" and kv.key then
                  table.insert(body.form, {
                    name = convert_postman_vars(kv.key),
                    value = convert_postman_vars(kv.value or kv.src or ""),
                    enabled = not kv.disabled,
                  })
                end
              end
            end
          end

          local req_name = tostring(item.name or "Untitled")
          local req = state.new_request({
            name = req_name,
            description = type(pr.description) == "string" and pr.description or "",
            method = tostring(pr.method or "GET"):upper(),
            url = url_str,
            headers = headers,
            params = params,
            path_params = path_params,
            body = body,
            auth = map_postman_auth(pr.auth),
          })

          local target_path = unique_request_path(cur_dir, req_name)
          local saved = storage.save_request_file(req, target_path)
          if saved then
            count = count + 1
          end
        end
      end
    end
  end

  walk_items(data.item, dest_dir)
  return count, nil
end

--- Build a minimal sample value from an OpenAPI/Swagger JSON schema
---@param schema table|nil
---@param depth? integer
---@return any
local function sample_from_schema(schema, depth)
  depth = depth or 0
  if type(schema) ~= "table" or depth > 4 then
    return nil
  end
  if schema.example ~= nil then
    return schema.example
  end
  if schema.default ~= nil then
    return schema.default
  end
  local t = schema.type
  if t == "string" then
    return "string"
  elseif t == "integer" or t == "number" then
    return 0
  elseif t == "boolean" then
    return true
  elseif t == "array" then
    local item = sample_from_schema(schema.items, depth + 1)
    return item ~= nil and { item } or {}
  elseif t == "object" or type(schema.properties) == "table" then
    local obj = {}
    for k, prop in pairs(schema.properties or {}) do
      obj[k] = sample_from_schema(prop, depth + 1)
    end
    return obj
  end
  return vim.empty_dict()
end

--- Import a JSON OpenAPI 3.x or Swagger 2.0 specification into `dest_dir`.
---@param spec_path string
---@param dest_dir string
---@return integer, string|nil
function M.import_openapi(spec_path, dest_dir)
  if type(spec_path) ~= "string" or spec_path == "" then
    return 0, "Invalid OpenAPI spec path"
  end
  local f, err = io.open(spec_path, "r")
  if not f then
    return 0, "Failed to open OpenAPI file: " .. tostring(err)
  end
  local raw = f:read("*a") or ""
  f:close()

  local ok, spec = pcall(vim.json.decode, raw)
  if not ok or type(spec) ~= "table" then
    return 0, "Invalid OpenAPI JSON (YAML OpenAPI specs must be converted to JSON)"
  end

  -- Determine base URL
  local base_url = "${base_url}"
  if type(spec.servers) == "table" and type(spec.servers[1]) == "table" and type(spec.servers[1].url) == "string" then
    base_url = spec.servers[1].url:gsub("/$", "")
  elseif type(spec.host) == "string" and spec.host ~= "" then
    local scheme = (type(spec.schemes) == "table" and spec.schemes[1]) or "https"
    local bp = (type(spec.basePath) == "string" and spec.basePath ~= "/" and spec.basePath) or ""
    base_url = scheme .. "://" .. spec.host .. bp:gsub("/$", "")
  end

  vim.fn.mkdir(dest_dir, "p")
  local count = 0
  local http_methods = { get = true, post = true, put = true, patch = true, delete = true, head = true, options = true }

  for path_str, path_item in pairs(spec.paths or {}) do
    if type(path_item) == "table" then
      local shared_params = type(path_item.parameters) == "table" and path_item.parameters or {}
      for method_key, op in pairs(path_item) do
        if http_methods[method_key:lower()] and type(op) == "table" then
          local req_name = op.summary or op.operationId or (method_key:upper() .. " " .. path_str)
          local headers = {}
          local params = {}
          local path_params = {}
          local body = {
            mode = "none",
            content_type = "application/json",
            raw = "",
            form = {},
          }

          local all_params = {}
          for _, p in ipairs(shared_params) do
            table.insert(all_params, p)
          end
          for _, p in ipairs(op.parameters or {}) do
            table.insert(all_params, p)
          end

          for _, p in ipairs(all_params) do
            if type(p) == "table" and p.name then
              local pin = tostring(p["in"] or ""):lower()
              if pin == "query" then
                table.insert(params, { name = p.name, value = "", enabled = p.required == true })
              elseif pin == "header" then
                table.insert(headers, { name = p.name, value = "", enabled = p.required == true })
              elseif pin == "path" then
                table.insert(path_params, { name = p.name, value = "" })
              elseif pin == "body" and type(p.schema) == "table" then
                body.mode = "raw"
                body.content_type = "application/json"
                local ok_enc, enc = pcall(vim.json.encode, sample_from_schema(p.schema, 0))
                body.raw = ok_enc and enc or "{}"
              end
            end
          end

          -- OpenAPI 3.x requestBody
          if type(op.requestBody) == "table" and type(op.requestBody.content) == "table" then
            local json_ct = op.requestBody.content["application/json"]
            if type(json_ct) == "table" then
              body.mode = "raw"
              body.content_type = "application/json"
              if json_ct.example ~= nil then
                local ok_enc, enc = pcall(vim.json.encode, json_ct.example)
                body.raw = ok_enc and enc or ""
              elseif type(json_ct.schema) == "table" then
                local ok_enc, enc = pcall(vim.json.encode, sample_from_schema(json_ct.schema, 0))
                body.raw = ok_enc and enc or "{}"
              end
            elseif type(op.requestBody.content["application/x-www-form-urlencoded"]) == "table" then
              body.mode = "urlencoded"
              body.content_type = "application/x-www-form-urlencoded"
            elseif type(op.requestBody.content["multipart/form-data"]) == "table" then
              body.mode = "form"
              body.content_type = "multipart/form-data"
            end
          end

          local target_dir = dest_dir
          if type(op.tags) == "table" and type(op.tags[1]) == "string" and op.tags[1] ~= "" then
            local tag_dir = vim.trim(op.tags[1]):gsub("[/\\]", "_")
            target_dir = vim.fs.joinpath(dest_dir, tag_dir)
            vim.fn.mkdir(target_dir, "p")
          end

          local req = state.new_request({
            name = req_name,
            description = type(op.description) == "string" and op.description or "",
            method = method_key:upper(),
            url = base_url .. path_str,
            headers = headers,
            params = params,
            path_params = path_params,
            body = body,
          })

          local target_path = unique_request_path(target_dir, req_name)
          if storage.save_request_file(req, target_path) then
            count = count + 1
          end
        end
      end
    end
  end

  return count, nil
end

--- Export a Posting collection directory to a standard .http file
---@param collection_dir string
---@param out_path string
---@return integer, string|nil
function M.export_to_http(collection_dir, out_path)
  local files = vim.fs.find(function(name)
    return name:match("%.posting%.yaml$") ~= nil
  end, { path = collection_dir, type = "file", limit = math.huge })
  table.sort(files)

  local lines = {}
  local count = 0
  for _, f in ipairs(files) do
    local req = storage.load_request_file(f)
    if req then
      count = count + 1
      table.insert(lines, "### " .. tostring(req.name or "Request"))
      table.insert(lines, tostring(req.method or "GET"):upper() .. " " .. tostring(req.url or ""))
      for _, h in ipairs(req.headers or {}) do
        if h.enabled ~= false and h.name and h.name ~= "" then
          table.insert(lines, h.name .. ": " .. tostring(h.value or ""))
        end
      end
      if req.body and req.body.mode == "raw" and req.body.raw and req.body.raw ~= "" then
        table.insert(lines, "")
        table.insert(lines, req.body.raw)
      end
      table.insert(lines, "")
    end
  end

  local ok, err = pcall(vim.fn.writefile, lines, vim.fn.expand(out_path))
  if not ok then
    return 0, tostring(err)
  end
  return count, nil
end

--- Export a Posting collection directory to Postman v2.1.0 JSON
---@param collection_dir string
---@param out_path string
---@return integer, string|nil
function M.export_postman_v21(collection_dir, out_path)
  local files = vim.fs.find(function(name)
    return name:match("%.posting%.yaml$") ~= nil
  end, { path = collection_dir, type = "file", limit = math.huge })
  table.sort(files)

  local items = {}
  for _, f in ipairs(files) do
    local req = storage.load_request_file(f)
    if req then
      local headers = {}
      for _, h in ipairs(req.headers or {}) do
        table.insert(headers, {
          key = tostring(h.name or ""),
          value = tostring(h.value or ""),
          disabled = (h.enabled == false),
        })
      end
      local pm_item = {
        name = req.name or "Request",
        request = {
          method = tostring(req.method or "GET"):upper(),
          header = headers,
          url = { raw = tostring(req.url or "") },
        },
      }
      if req.body and req.body.mode == "raw" and req.body.raw and req.body.raw ~= "" then
        pm_item.request.body = { mode = "raw", raw = req.body.raw }
      end
      table.insert(items, pm_item)
    end
  end

  local col = {
    info = {
      name = vim.fn.fnamemodify(collection_dir, ":t"),
      schema = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json",
    },
    item = items,
  }
  local ok_enc, encoded = pcall(vim.json.encode, col)
  if not ok_enc then
    return 0, "Failed to encode Postman JSON"
  end
  local ok_w, werr = pcall(vim.fn.writefile, { encoded }, vim.fn.expand(out_path))
  if not ok_w then
    return 0, tostring(werr)
  end
  return #items, nil
end

return M
