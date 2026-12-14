-- =============================================================================
-- lua/postman/parser.lua
-- Postman Collection (v2.1.0) & Environment JSON Parser / Serializer
-- (Level 3 -> config, utils/validate, auth)
-- =============================================================================

local config = require("postman.config")
local validate = require("postman.utils.validate")
local auth = require("postman.auth")

local M = {}

local MAX_INTERP_DEPTH = 5

--- Safely decode JSON string or return nil and error
---@param content string|nil
---@return any|nil, string|nil
function M.decode_json(content)
  if type(content) ~= "string" or content == "" or content:match("^%s*$") then
    return nil, "Empty JSON content"
  end
  local ok, data = pcall(vim.json.decode, content)
  if not ok then
    return nil, "Invalid JSON: " .. tostring(data)
  end
  return data, nil
end

--- Safely read a file from disk using normalized path validation
---@param filepath string
---@return string|nil, string|nil
function M.read_file(filepath)
  local norm, err = validate.safe_path(filepath, {
    must_exist = true,
    check_readable = true,
  })
  if not norm then
    return nil, err
  end

  local st = vim.uv.fs_stat(norm)
  if not st then
    return nil, "Could not stat file: " .. norm
  end

  local fd, oerr = vim.uv.fs_open(norm, "r", 0)
  if not fd then
    return nil, "Could not open file: " .. tostring(oerr)
  end

  local content, rerr = vim.uv.fs_read(fd, st.size, 0)
  vim.uv.fs_close(fd)
  if content == nil then
    return nil, "Could not read file: " .. tostring(rerr)
  end

  return content, nil
end

--- Read file and decode as JSON
---@param filepath string
---@return any|nil, string|nil
function M.read_json_file(filepath)
  local content, err = M.read_file(filepath)
  if not content then
    return nil, err
  end
  return M.decode_json(content)
end

---@param key any
---@return boolean
local function is_secret_var_name(key)
  if type(key) ~= "string" then
    return false
  end
  local lower = key:lower()
  return lower:find("secret", 1, true) ~= nil
    or lower:find("password", 1, true) ~= nil
    or lower:find("passwd", 1, true) ~= nil
    or lower:find("token", 1, true) ~= nil
    or lower:find("api_key", 1, true) ~= nil
    or lower:find("apikey", 1, true) ~= nil
    or lower:find("private_key", 1, true) ~= nil
end

--- Parse Postman Environment file into rich VariableEntry[] list
---@param env_data table|nil
---@return table[]
function M.parse_environment_entries(env_data)
  local entries = {}
  if type(env_data) ~= "table" then
    return entries
  end

  if type(env_data.values) == "table" and vim.islist(env_data.values) then
    for _, item in ipairs(env_data.values) do
      if type(item) == "table" and item.key ~= nil then
        local key = tostring(item.key)
        local enabled = item.enabled == nil and true or (item.enabled == true)
        local is_secret = item.type == "secret" or is_secret_var_name(key)
        table.insert(entries, {
          key = key,
          value = tostring(item.value or ""),
          secret = is_secret,
          enabled = enabled,
          source = "environment",
          type = item.type,
        })
      end
    end
    return entries
  end

  -- Flat key-value dictionary format
  local keys = {}
  for k, v in pairs(env_data) do
    if type(k) == "string" and type(v) ~= "table" and type(v) ~= "function" then
      table.insert(keys, k)
    end
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    table.insert(entries, {
      key = k,
      value = tostring(env_data[k]),
      secret = is_secret_var_name(k),
      enabled = true,
      source = "environment",
    })
  end

  return entries
end

--- Parse Postman Environment file into a flat enabled key-value dictionary (backward compatible)
---@param env_data table|nil
---@return table<string, string>
function M.parse_environment(env_data)
  local vars = {}
  for _, entry in ipairs(M.parse_environment_entries(env_data)) do
    if entry.enabled then
      vars[entry.key] = entry.value
    end
  end
  return vars
end

--- Parse collection variable items preserving disabled and type metadata
---@param collection_data table|nil
---@return table[]
function M.parse_collection_variable_items(collection_data)
  local items = {}
  if type(collection_data) ~= "table" or type(collection_data.variable) ~= "table" then
    return items
  end
  for _, item in ipairs(collection_data.variable) do
    if type(item) == "table" and item.key ~= nil then
      table.insert(items, {
        key = tostring(item.key),
        value = tostring(item.value or ""),
        type = item.type,
        disabled = item.disabled == true,
      })
    end
  end
  return items
end

--- Parse collection variables into flat enabled key->value map (backward compatible)
---@param collection_data table|nil
---@return table<string, string>
function M.parse_collection_variables(collection_data)
  local vars = {}
  for _, item in ipairs(M.parse_collection_variable_items(collection_data)) do
    if not item.disabled then
      vars[item.key] = item.value
    end
  end
  return vars
end

---@param raw_str string
---@return string
local function decode_component(raw_str)
  return (raw_str:gsub("+", " "):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

---@param url_str string
---@return table[]
local function parse_query_from_url(url_str)
  local params = {}
  local no_frag = url_str:match("^([^#]*)") or url_str
  local query = no_frag:match("^[^%?]*%?(.*)$")
  if not query or query == "" then
    return params
  end

  local start = 1
  while start <= #query + 1 do
    local amp = query:find("&", start, true)
    local seg = amp and query:sub(start, amp - 1) or query:sub(start)
    if seg ~= "" then
      local eq = seg:find("=", 1, true)
      if eq then
        table.insert(params, {
          key = decode_component(seg:sub(1, eq - 1)),
          value = decode_component(seg:sub(eq + 1)),
          enabled = true,
        })
      else
        table.insert(params, {
          key = decode_component(seg),
          value = "",
          enabled = true,
        })
      end
    end
    if not amp then
      break
    end
    start = amp + 1
  end
  return params
end

--- Extract URL string and ordered PostmanQueryParam[] from Postman request.url
---@param url_raw any
---@return string, table[]
local function extract_url_and_query(url_raw)
  if type(url_raw) == "string" then
    return url_raw, parse_query_from_url(url_raw)
  end

  if type(url_raw) ~= "table" then
    return "", {}
  end

  local query_params = {}
  if type(url_raw.query) == "table" then
    for _, q in ipairs(url_raw.query) do
      if type(q) == "table" and q.key ~= nil then
        table.insert(query_params, {
          key = tostring(q.key),
          value = tostring(q.value or ""),
          enabled = not (q.disabled == true),
          description = type(q.description) == "string" and q.description or nil,
        })
      end
    end
  end

  if type(url_raw.raw) == "string" and url_raw.raw ~= "" then
    if #query_params == 0 then
      query_params = parse_query_from_url(url_raw.raw)
    end
    return url_raw.raw, query_params
  end

  local proto = (type(url_raw.protocol) == "string" and url_raw.protocol ~= "") and url_raw.protocol or "http"
  local host = ""
  if type(url_raw.host) == "table" then
    host = table.concat(url_raw.host, ".")
  elseif type(url_raw.host) == "string" then
    host = url_raw.host
  end

  if type(url_raw.port) == "string" and url_raw.port ~= "" then
    host = host .. ":" .. url_raw.port
  elseif type(url_raw.port) == "number" then
    host = host .. ":" .. tostring(url_raw.port)
  end

  local path = ""
  if type(url_raw.path) == "table" then
    path = table.concat(url_raw.path, "/")
  elseif type(url_raw.path) == "string" then
    path = url_raw.path
  end

  local full = proto .. "://" .. host
  if path ~= "" then
    if path:sub(1, 1) ~= "/" then
      full = full .. "/"
    end
    full = full .. path
  end

  if #query_params > 0 then
    local q_parts = {}
    for _, q in ipairs(query_params) do
      if q.enabled then
        table.insert(q_parts, q.key .. "=" .. q.value)
      end
    end
    if #q_parts > 0 then
      full = full .. "?" .. table.concat(q_parts, "&")
    end
  end

  return full, query_params
end

--- Extract active header map and ordered PostmanHeaderItem[]
---@param headers_raw table|nil
---@return table<string, string>, table[]
local function extract_headers(headers_raw)
  local headers = {}
  local header_list = {}
  if type(headers_raw) ~= "table" then
    return headers, header_list
  end

  for _, h in ipairs(headers_raw) do
    if type(h) == "table" and h.key ~= nil then
      local key = tostring(h.key)
      local val = tostring(h.value or "")
      local enabled = not (h.disabled == true)
      table.insert(header_list, {
        key = key,
        value = val,
        enabled = enabled,
        description = type(h.description) == "string" and h.description or nil,
      })
      if enabled then
        headers[key] = val
      end
    end
  end

  return headers, header_list
end

---@param headers table<string, string>
---@return string|nil
local function find_content_type(headers)
  for k, v in pairs(headers) do
    if type(k) == "string" and k:lower() == "content-type" then
      return tostring(v)
    end
  end
  return nil
end

--- Extract body, body_mode, urlencoded[], and formdata[] from Postman request.body
---@param body_raw table|nil
---@param headers table<string, string>
---@return string|nil, string, table[], table[]
local function extract_body(body_raw, headers)
  if type(body_raw) ~= "table" then
    return nil, "none", {}, {}
  end

  local mode = tostring(body_raw.mode or "none"):lower()
  if mode == "raw" then
    local raw_text = type(body_raw.raw) == "string" and body_raw.raw or ""
    local raw_lang = body_raw.options and body_raw.options.raw and body_raw.options.raw.language
    local ct = find_content_type(headers)
    local is_json = (type(raw_lang) == "string" and raw_lang:lower() == "json")
    if not is_json and ct and ct:lower():find("json", 1, true) then
      if raw_text:match("^%s*[%{%[]") or pcall(vim.json.decode, raw_text) then
        is_json = true
      end
    end
    return raw_text, (is_json and "json" or "raw"), {}, {}
  elseif mode == "urlencoded" and type(body_raw.urlencoded) == "table" then
    local pairs_list = {}
    for _, item in ipairs(body_raw.urlencoded) do
      if type(item) == "table" and item.key ~= nil then
        table.insert(pairs_list, {
          key = tostring(item.key),
          value = tostring(item.value or ""),
          enabled = not (item.disabled == true),
          description = type(item.description) == "string" and item.description or nil,
        })
      end
    end
    local encoded = validate.encode_urlencoded_pairs(pairs_list)
    return encoded, "urlencoded", pairs_list, {}
  elseif mode == "formdata" and type(body_raw.formdata) == "table" then
    local parts = {}
    for _, item in ipairs(body_raw.formdata) do
      if type(item) == "table" and item.key ~= nil then
        local part_type = (item.type == "file") and "file" or "text"
        local src = nil
        if part_type == "file" then
          if type(item.src) == "table" then
            src = item.src[1]
          elseif type(item.src) == "string" then
            src = item.src
          end
        end
        local desc = type(item.description) == "string" and item.description
          or (
            type(item.description) == "table"
              and type(item.description.content) == "string"
              and item.description.content
            or nil
          )
        table.insert(parts, {
          key = tostring(item.key),
          value = tostring(item.value or ""),
          type = part_type,
          src = src,
          enabled = not (item.disabled == true),
          description = desc,
          content_type = type(item.contentType) == "string" and item.contentType or nil,
        })
      end
    end
    return nil, "formdata", {}, parts
  end

  return nil, (mode == "" and "none" or mode), {}, {}
end

---@param desc any
---@return string|nil
local function extract_description(desc)
  if type(desc) == "string" then
    return desc
  end
  if type(desc) == "table" and type(desc.content) == "string" then
    return desc.content
  end
  return nil
end

---@param state { counter: integer, seen_ids: table<string, boolean> }
---@param candidate_id any
---@param seed string
---@return string
local function allocate_id(state, candidate_id, seed)
  state.counter = state.counter + 1
  if type(candidate_id) == "string" and candidate_id ~= "" and not state.seen_ids[candidate_id] then
    state.seen_ids[candidate_id] = true
    return candidate_id
  end
  local generated = vim.fn.sha256(seed .. "\0" .. tostring(state.counter))
  state.seen_ids[generated] = true
  return generated
end

--- Parse Postman items recursively into hierarchical tree and flattened request list.
--- Preserves `event` and `raw_item` metadata passively without ever executing scripts.
---@param items table[]
---@param parent_path string[]
---@param state { counter: integer, seen_ids: table<string, boolean> }
---@param flat_requests table[]
---@return table[]
local function parse_items(items, parent_path, state, flat_requests)
  local nodes = {}
  if type(items) ~= "table" then
    return nodes
  end

  for _, item in ipairs(items) do
    if type(item) == "table" then
      if item.request ~= nil then
        local req = type(item.request) == "table" and item.request or {}
        local raw_method = type(req.method) == "string" and req.method or "GET"
        local method = validate.method(raw_method) or raw_method:upper()
        local name = (type(item.name) == "string" and item.name ~= "") and item.name or "Untitled Request"
        local url, query_params = extract_url_and_query(req.url)
        local headers, header_list = extract_headers(req.header)
        local req_auth = auth.from_postman(req.auth)
        local body, body_mode, urlencoded, formdata = extract_body(req.body, headers)
        local folder_display = #parent_path > 0 and table.concat(parent_path, " / ") or ""

        local id = allocate_id(state, item.id, method .. "\0" .. folder_display .. "\0" .. name .. "\0" .. url)

        local ext_meta = type(item._postman_nvim) == "table" and item._postman_nvim or nil
        local extract_rules = {}
        if ext_meta and type(ext_meta.extract) == "table" then
          for _, rule in ipairs(ext_meta.extract) do
            if type(rule) == "table" and type(rule.path) == "string" and type(rule.var) == "string" then
              table.insert(extract_rules, {
                path = rule.path,
                var = rule.var,
                scope = rule.scope == "env" and "env" or "runtime",
                confirm_persist = rule.confirm_persist == true or nil,
              })
            end
          end
        end
        local next_req_id = (ext_meta and type(ext_meta.next_request_id) == "string" and ext_meta.next_request_id ~= "")
            and ext_meta.next_request_id
          or nil

        local req_obj = {
          id = id,
          name = name,
          method = method,
          url = url,
          query_params = query_params,
          headers = headers,
          header_list = header_list,
          auth = req_auth,
          body_mode = body_mode,
          body = body,
          urlencoded = urlencoded,
          formdata = formdata,
          extract = extract_rules,
          next_request_id = next_req_id,
          folder = folder_display,
          path = vim.deepcopy(parent_path),
          description = extract_description(req.description) or extract_description(item.description),
          dirty = false,
          raw_item = item,
        }

        table.insert(nodes, req_obj)
        table.insert(flat_requests, req_obj)
      elseif type(item.item) == "table" then
        local folder_name = (type(item.name) == "string" and item.name ~= "") and item.name or "Folder"
        local next_path = vim.deepcopy(parent_path)
        table.insert(next_path, folder_name)
        local folder_id = allocate_id(state, item.id, "FOLDER\0" .. table.concat(next_path, " / "))
        local children = parse_items(item.item, next_path, state, flat_requests)

        table.insert(nodes, {
          id = folder_id,
          name = folder_name,
          description = extract_description(item.description),
          auth = auth.from_postman(item.auth),
          items = children,
          raw_item = item,
        })
      end
    end
  end

  return nodes
end

--- Flatten a hierarchical collection tree and sync `folder` and `path` on every request
---@param tree table[]|nil
---@param parent_path? string[]
---@param out? table[]
---@return table[]
function M.flatten_tree(tree, parent_path, out)
  out = out or {}
  parent_path = parent_path or {}
  if type(tree) ~= "table" then
    return out
  end

  for _, node in ipairs(tree) do
    if type(node) == "table" then
      if type(node.items) == "table" then
        local next_path = vim.deepcopy(parent_path)
        table.insert(next_path, node.name or "Folder")
        M.flatten_tree(node.items, next_path, out)
      else
        node.path = vim.deepcopy(parent_path)
        node.folder = #parent_path > 0 and table.concat(parent_path, " / ") or ""
        table.insert(out, node)
      end
    end
  end

  return out
end

--- Parse an entire Postman Collection JSON structure into canonical PostmanCollection
---@param collection_data table|nil
---@return table|nil, string|nil
function M.parse_collection(collection_data)
  if type(collection_data) ~= "table" then
    return nil, "No collection data provided"
  end
  local _ = config.get()

  local info = type(collection_data.info) == "table" and collection_data.info or {}
  local name = (type(info.name) == "string" and info.name ~= "") and info.name or "Postman Collection"
  local desc = extract_description(info.description) or ""
  local col_id = (type(info._postman_id) == "string" and info._postman_id ~= "") and info._postman_id
    or vim.fn.sha256(name .. "\0" .. tostring(info.schema or ""))

  local variable_items = M.parse_collection_variable_items(collection_data)
  local variables = {}
  for _, item in ipairs(variable_items) do
    if not item.disabled then
      variables[item.key] = item.value
    end
  end

  local state = { counter = 0, seen_ids = {} }
  local requests = {}
  local tree = {}
  if type(collection_data.item) == "table" then
    tree = parse_items(collection_data.item, {}, state, requests)
  end

  return {
    id = col_id,
    name = name,
    description = desc,
    filepath = nil,
    variables = variables,
    variable_items = variable_items,
    auth = auth.from_postman(collection_data.auth),
    tree = tree,
    requests = requests,
    dirty = false,
    raw = collection_data,
  },
    nil
end

---@param existing any
---@param new_desc string|nil
---@return any
local function merge_description(existing, new_desc)
  if new_desc == nil then
    return existing
  end
  if type(existing) == "table" and extract_description(existing) == new_desc then
    return existing
  end
  if new_desc == "" and existing == nil then
    return nil
  end
  return new_desc
end

---@param url_tbl table
---@param url_str string
local function update_url_table_parts(url_tbl, url_str)
  local no_frag = url_str:match("^([^#]*)") or url_str
  local no_query = no_frag:match("^([^%?]*)") or no_frag
  local proto, rest = no_query:match("^([%a][%w%+%-%.]*)://(.*)$")
  if proto then
    url_tbl.protocol = proto:lower()
  else
    rest = no_query
  end

  local authority, path_part = rest:match("^([^/]+)(/.*)$")
  if not authority then
    authority = rest
    path_part = ""
  end

  if authority ~= "" then
    local host_only, port_str = authority:match("^([^:]+):(%d+)$")
    if host_only then
      url_tbl.host = vim.split(host_only, ".", { plain = true })
      url_tbl.port = port_str
    else
      url_tbl.host = vim.split(authority, ".", { plain = true })
      url_tbl.port = nil
    end
  end

  if path_part ~= "" then
    local trimmed = path_part:gsub("^/", "")
    if trimmed == "" then
      url_tbl.path = {}
    else
      url_tbl.path = vim.split(trimmed, "/", { plain = true })
    end
  else
    url_tbl.path = nil
  end
end

---@param req table
---@return table
local function serialize_request_to_v21(req)
  local item = type(req.raw_item) == "table" and vim.deepcopy(req.raw_item) or {}
  item.id = req.id
  item.name = req.name
  item.description = merge_description(item.description, req.description)

  local raw_req = type(item.request) == "table" and item.request or {}
  raw_req.method = req.method or "GET"
  raw_req.description = merge_description(raw_req.description, req.description)

  -- Serialize URL & ordered query params (preserving disabled params & descriptions)
  local qlist = nil
  if type(req.query_params) == "table" then
    qlist = {}
    for _, q in ipairs(req.query_params) do
      if type(q) == "table" and q.key ~= nil then
        table.insert(qlist, {
          key = q.key,
          value = q.value or "",
          disabled = q.enabled == false or nil,
          description = q.description,
        })
      end
    end
  end

  local url_str = req.url or ""
  if type(raw_req.url) == "table" then
    local changed = raw_req.url.raw ~= nil and raw_req.url.raw ~= url_str
    raw_req.url.raw = url_str
    if changed then
      update_url_table_parts(raw_req.url, url_str)
    end
    if qlist ~= nil then
      raw_req.url.query = qlist
    end
  elseif qlist ~= nil and #qlist > 0 then
    raw_req.url = {
      raw = url_str,
      query = qlist,
    }
  else
    raw_req.url = url_str
  end

  -- Serialize headers (prefer ordered header_list when present, fall back to headers map)
  local hlist = {}
  if type(req.header_list) == "table" and #req.header_list > 0 then
    for _, h in ipairs(req.header_list) do
      if type(h) == "table" and h.key ~= nil then
        table.insert(hlist, {
          key = h.key,
          value = h.value or "",
          disabled = h.enabled == false or nil,
          description = h.description,
        })
      end
    end
  elseif type(req.headers) == "table" then
    local keys = vim.tbl_keys(req.headers)
    table.sort(keys)
    for _, k in ipairs(keys) do
      table.insert(hlist, {
        key = k,
        value = tostring(req.headers[k] or ""),
      })
    end
  end
  raw_req.header = hlist

  -- Serialize auth
  if req.auth ~= nil then
    raw_req.auth = auth.to_postman(req.auth)
  else
    raw_req.auth = nil
  end

  -- Serialize body
  local body_mode = req.body_mode or "none"
  local existing_body = type(raw_req.body) == "table" and raw_req.body or {}
  if body_mode == "none" then
    raw_req.body = nil
  elseif body_mode == "json" then
    local opts = type(existing_body.options) == "table" and vim.deepcopy(existing_body.options) or {}
    opts.raw = type(opts.raw) == "table" and opts.raw or {}
    opts.raw.language = "json"
    raw_req.body = {
      mode = "raw",
      raw = req.body or "",
      options = opts,
    }
  elseif body_mode == "raw" then
    local opts = type(existing_body.options) == "table" and vim.deepcopy(existing_body.options) or nil
    if opts and type(opts.raw) == "table" and opts.raw.language == "json" then
      opts.raw.language = nil
      if next(opts.raw) == nil then
        opts.raw = nil
      end
      if next(opts) == nil then
        opts = nil
      end
    end
    raw_req.body = {
      mode = "raw",
      raw = req.body or "",
      options = opts,
    }
  elseif body_mode == "urlencoded" then
    local ulist = {}
    for _, p in ipairs(req.urlencoded or {}) do
      if type(p) == "table" and p.key ~= nil then
        table.insert(ulist, {
          key = p.key,
          value = p.value or "",
          disabled = p.enabled == false or nil,
          description = p.description,
          type = "text",
        })
      end
    end
    raw_req.body = {
      mode = "urlencoded",
      urlencoded = ulist,
    }
  elseif body_mode == "formdata" then
    local flist = {}
    for _, p in ipairs(req.formdata or {}) do
      if type(p) == "table" and p.key ~= nil then
        table.insert(flist, {
          key = p.key,
          value = p.type == "file" and nil or (p.value or ""),
          src = p.type == "file" and p.src or nil,
          type = p.type or "text",
          disabled = p.enabled == false or nil,
          description = p.description,
          contentType = p.content_type,
        })
      end
    end
    raw_req.body = {
      mode = "formdata",
      formdata = flist,
    }
  end

  item.request = raw_req

  -- Serialize Postman-compatible extension metadata for extraction rules & single-link chaining
  local has_extract = type(req.extract) == "table" and #req.extract > 0
  local has_next = type(req.next_request_id) == "string" and req.next_request_id ~= ""
  if has_extract or has_next then
    local meta = type(item._postman_nvim) == "table" and vim.deepcopy(item._postman_nvim) or {}
    if has_extract then
      local rules = {}
      for _, rule in ipairs(req.extract) do
        if type(rule) == "table" and type(rule.path) == "string" and type(rule.var) == "string" then
          table.insert(rules, {
            path = rule.path,
            var = rule.var,
            scope = rule.scope == "env" and "env" or "runtime",
            confirm_persist = rule.confirm_persist == true or nil,
          })
        end
      end
      meta.extract = #rules > 0 and rules or nil
    else
      meta.extract = nil
    end
    meta.next_request_id = has_next and req.next_request_id or nil
    item._postman_nvim = next(meta) ~= nil and meta or nil
  elseif type(item._postman_nvim) == "table" then
    item._postman_nvim.extract = nil
    item._postman_nvim.next_request_id = nil
    if next(item._postman_nvim) == nil then
      item._postman_nvim = nil
    end
  end

  return item
end

---@param nodes table[]
---@return table[]
local function serialize_tree_to_v21(nodes)
  local out = {}
  for _, node in ipairs(nodes or {}) do
    if type(node) == "table" then
      if type(node.items) == "table" then
        local folder_item = type(node.raw_item) == "table" and vim.deepcopy(node.raw_item) or {}
        folder_item.id = node.id
        folder_item.name = node.name
        folder_item.description = merge_description(folder_item.description, node.description)
        folder_item.auth = auth.to_postman(node.auth)
        folder_item.item = serialize_tree_to_v21(node.items)
        table.insert(out, folder_item)
      else
        table.insert(out, serialize_request_to_v21(node))
      end
    end
  end
  return out
end

--- Convert a canonical PostmanCollection back to Postman Collection v2.1.0 JSON table
---@param collection table
---@return table
function M.to_postman_v21(collection)
  local root = type(collection.raw) == "table" and vim.deepcopy(collection.raw) or {}
  root.info = type(root.info) == "table" and root.info or {}
  root.info._postman_id = collection.id or root.info._postman_id
  root.info.name = collection.name or root.info.name or "Postman Collection"
  root.info.description = merge_description(root.info.description, collection.description)
  root.info.schema = root.info.schema or "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"

  if type(collection.variable_items) == "table" then
    local vlist = {}
    for _, v in ipairs(collection.variable_items) do
      if type(v) == "table" and v.key ~= nil then
        table.insert(vlist, {
          key = v.key,
          value = v.value or "",
          type = v.type,
          disabled = v.disabled == true or nil,
        })
      end
    end
    root.variable = vlist
  elseif type(collection.variables) == "table" then
    local vlist = {}
    local keys = vim.tbl_keys(collection.variables)
    table.sort(keys)
    for _, k in ipairs(keys) do
      table.insert(vlist, { key = k, value = tostring(collection.variables[k] or "") })
    end
    root.variable = vlist
  end

  root.auth = auth.to_postman(collection.auth)
  root.item = serialize_tree_to_v21(collection.tree or {})
  return root
end

--- Serialize a canonical PostmanCollection to a Postman Collection v2.1.0 JSON string
---@param collection table|nil
---@return string|nil, string|nil
function M.serialize_collection_v21(collection)
  if type(collection) ~= "table" then
    return nil, "No collection provided"
  end
  local v21 = M.to_postman_v21(collection)
  local ok, encoded = pcall(vim.json.encode, v21)
  if not ok or type(encoded) ~= "string" then
    return nil, "Failed to encode Postman v2.1 collection JSON: " .. tostring(encoded)
  end
  return encoded, nil
end

--- Export a canonical PostmanCollection to Postman v2.1.0 JSON string or atomic 0600 file
---@param collection table|nil
---@param filepath? string
---@param opts? { force?: boolean, overwrite?: boolean, no_overwrite?: boolean, base_dir?: string }
---@return boolean|string|nil, string|nil
function M.export_collection_v21(collection, filepath, opts)
  opts = opts or {}
  local encoded, err = M.serialize_collection_v21(collection)
  if not encoded then
    if type(filepath) == "string" and filepath ~= "" then
      return false, err
    end
    return nil, err
  end

  if type(filepath) ~= "string" or vim.trim(filepath) == "" then
    return encoded, nil
  end

  local force = (opts.force == true) or (opts.overwrite == true)
  local no_overwrite = (opts.no_overwrite == true) or not force
  local norm, perr = validate.safe_path(filepath, {
    base_dir = opts.base_dir,
    check_writable_parent = true,
    allow_overwrite = not no_overwrite,
    no_overwrite = no_overwrite,
    force = force,
  })
  if not norm then
    return false, perr
  end

  local wok, werr = validate.write_secure_file(norm, encoded, {
    base_dir = opts.base_dir,
    force = force,
    no_overwrite = no_overwrite,
  })
  if not wok then
    return false, werr
  end
  return true, norm
end

--- Interpolate variables in string using `{{variable_name}}` syntax with cycle/depth guard.
--- Priority: runtime_vars > env_vars > collection_vars
---@param str string|nil
---@param env_vars table<string, string>|nil
---@param collection_vars table<string, string>|nil
---@param runtime_vars table<string, string>|nil
---@return string
function M.interpolate(str, env_vars, collection_vars, runtime_vars)
  if type(str) ~= "string" or str == "" then
    return ""
  end

  local function lookup(key)
    local trimmed = vim.trim(key)
    if runtime_vars and runtime_vars[trimmed] ~= nil then
      return tostring(runtime_vars[trimmed])
    end
    if env_vars and env_vars[trimmed] ~= nil then
      return tostring(env_vars[trimmed])
    end
    if collection_vars and collection_vars[trimmed] ~= nil then
      return tostring(collection_vars[trimmed])
    end
    return "{{" .. trimmed .. "}}"
  end

  local current = str
  local seen = { [current] = true }
  for _ = 1, MAX_INTERP_DEPTH do
    local next_val, count = current:gsub("{{%s*([%w_%-%.]+)%s*}}", lookup)
    if count == 0 or next_val == current or seen[next_val] then
      return next_val
    end
    seen[next_val] = true
    current = next_val
  end

  return current
end

return M
