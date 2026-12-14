-- =============================================================================
-- lua/postman/collection.lua
-- Active Collection State, Pruned Discovery, Tree<->Requests Sync & Persistence
-- (Level 3 -> config, parser, env, utils/validate)
-- =============================================================================

local config = require("postman.config")
local parser = require("postman.parser")
local env = require("postman.env")
local validate = require("postman.utils.validate")

local M = {
  active_collection = nil,
  active_collection_file = nil,
}

local id_seq = 0

---@param seed string
---@return string
local function generate_id(seed)
  id_seq = id_seq + 1
  return vim.fn.sha256(tostring(seed) .. "\0" .. tostring(vim.uv.hrtime()) .. "\0" .. tostring(id_seq))
end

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

--- Return active collection and its filepath
---@return table|nil, string|nil
function M.get_active()
  return M.active_collection, M.active_collection_file
end

--- Sync `collection.requests` and each request's `folder`/`path` from `collection.tree`,
--- and synchronize collection variables into `env`.
---@param col? table
---@return table|nil
function M.sync(col)
  local target = col or M.active_collection
  if type(target) ~= "table" then
    return nil
  end

  target.tree = type(target.tree) == "table" and target.tree or {}
  target.requests = parser.flatten_tree(target.tree, {}, {})

  if type(target.variable_items) == "table" then
    local vars = {}
    for _, item in ipairs(target.variable_items) do
      if type(item) == "table" and item.key ~= nil and not item.disabled then
        vars[tostring(item.key)] = tostring(item.value or "")
      end
    end
    target.variables = vars
  end

  if target == M.active_collection then
    env.set_collection_vars(target.variable_items or target.variables)
  end

  return target
end

---@param nodes table[]
---@param request_id string
---@param ancestors table[]
---@return table|nil, table[]|nil
local function find_request_in_tree(nodes, request_id, ancestors)
  if type(nodes) ~= "table" then
    return nil, nil
  end
  for _, node in ipairs(nodes) do
    if type(node) == "table" then
      if type(node.items) == "table" then
        local next_anc = vim.list_extend(vim.deepcopy(ancestors), { node })
        local found, found_anc = find_request_in_tree(node.items, request_id, next_anc)
        if found then
          return found, found_anc
        end
      elseif node.id == request_id then
        return node, ancestors
      end
    end
  end
  return nil, nil
end

--- Find a request by ID inside the active collection tree along with its ordered ancestor folders
---@param request_id string
---@return table|nil, table[]
function M.get_request(request_id)
  if not M.active_collection or type(request_id) ~= "string" or request_id == "" then
    return nil, {}
  end
  local req, ancestors = find_request_in_tree(M.active_collection.tree, request_id, {})
  return req, ancestors or {}
end

--- Return ordered ancestor folders (outermost first, immediate parent last) for a request ID
---@param request_id string
---@return table[]
function M.get_ancestors(request_id)
  local _, ancestors = M.get_request(request_id)
  return ancestors
end

--- Return active collection variable items list
---@return table[]
function M.get_var_items()
  if not M.active_collection then
    return {}
  end
  if type(M.active_collection.variable_items) == "table" then
    return M.active_collection.variable_items
  end
  local items = {}
  local vars = M.active_collection.variables or {}
  local keys = vim.tbl_keys(vars)
  table.sort(keys)
  for _, k in ipairs(keys) do
    table.insert(items, { key = k, value = tostring(vars[k] or ""), disabled = false })
  end
  return items
end

--- Set or update a collection-scoped variable on the active collection and re-sync env
---@param key string
---@param value any
---@param opts? { type?: string, disabled?: boolean }
---@return boolean, string|nil
function M.set_var(key, value, opts)
  opts = opts or {}
  if not M.active_collection then
    return false, "No active collection"
  end
  if type(key) ~= "string" or vim.trim(key) == "" then
    return false, "Variable key cannot be empty"
  end

  local norm_key = vim.trim(key)
  local str_val = value == nil and "" or tostring(value)
  M.active_collection.variable_items = type(M.active_collection.variable_items) == "table"
      and M.active_collection.variable_items
    or {}

  local updated = false
  for _, item in ipairs(M.active_collection.variable_items) do
    if type(item) == "table" and item.key == norm_key then
      item.value = str_val
      if opts.type ~= nil then
        item.type = opts.type
      end
      if opts.disabled ~= nil then
        item.disabled = opts.disabled == true
      else
        item.disabled = false
      end
      updated = true
      break
    end
  end

  if not updated then
    table.insert(M.active_collection.variable_items, {
      key = norm_key,
      value = str_val,
      type = opts.type,
      disabled = opts.disabled == true,
    })
  end

  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return true, nil
end

--- Delete a collection-scoped variable by key from the active collection and re-sync env
---@param key string
---@return boolean, string|nil
function M.delete_var(key)
  if not M.active_collection then
    return false, "No active collection"
  end
  if type(key) ~= "string" or key == "" then
    return false, "Variable key cannot be empty"
  end

  local items = M.active_collection.variable_items
  local removed = false
  if type(items) == "table" then
    for i = #items, 1, -1 do
      if type(items[i]) == "table" and items[i].key == key then
        table.remove(items, i)
        removed = true
      end
    end
  end
  if type(M.active_collection.variables) == "table" and M.active_collection.variables[key] ~= nil then
    M.active_collection.variables[key] = nil
    removed = true
  end

  if not removed then
    return false, "Variable not found: " .. key
  end

  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return true, nil
end

--- Set active collection in memory and synchronize env collection variables
---@param col table|nil
---@param filepath? string|nil
function M.set_active(col, filepath)
  M.active_collection = col
  M.active_collection_file = filepath or (col and col.filepath) or nil
  if col then
    if M.active_collection_file then
      col.filepath = M.active_collection_file
    end
    M.sync(col)
  else
    env.set_collection_vars({})
  end
end

---@param filename string
---@return boolean
local function is_collection_filename(filename)
  local lower = filename:lower()
  if lower:sub(-5) ~= ".json" then
    return false
  end
  return lower:find("collection", 1, true) ~= nil
end

--- Fast pruned vim.fs.dir discovery for Postman collection JSON files
---@param opts? { root?: string, max_depth?: integer, include_home?: boolean }
---@return string[]
function M.find_collections(opts)
  opts = opts or {}
  local cfg = config.get()
  local max_depth = opts.max_depth or (cfg.discovery and cfg.discovery.max_depth) or 4
  local ignore_set = {}
  for _, d in ipairs((cfg.discovery and cfg.discovery.ignore_dirs) or {}) do
    ignore_set[d] = true
  end

  local files = {}
  local seen = {}

  local function add_file(path)
    local norm = vim.fs.abspath(vim.fs.normalize(path))
    if not seen[norm] then
      seen[norm] = true
      table.insert(files, norm)
    end
  end

  local function walk(dir, depth)
    local iter = vim.fs.dir(dir)
    if not iter then
      return
    end
    for name, ftype in iter do
      if not ignore_set[name] then
        local full = vim.fs.joinpath(dir, name)
        if ftype == "file" and is_collection_filename(name) then
          add_file(full)
        elseif ftype == "directory" and depth < max_depth then
          walk(full, depth + 1)
        end
      end
    end
  end

  local root = opts.root or vim.fn.getcwd()
  if vim.uv.fs_stat(root) then
    walk(vim.fs.abspath(vim.fs.normalize(root)), 0)
  end

  if opts.include_home ~= false and not opts.root then
    local home = vim.fs.abspath(vim.fs.normalize(vim.fn.expand("~")))
    local cwd_norm = vim.fs.abspath(vim.fs.normalize(root))
    if home ~= cwd_norm and vim.uv.fs_stat(home) then
      local iter = vim.fs.dir(home)
      if iter then
        for name, ftype in iter do
          if ftype == "file" and is_collection_filename(name) then
            add_file(vim.fs.joinpath(home, name))
          end
        end
      end
    end
  end

  table.sort(files)
  return files
end

--- Load a Postman Collection v2.1 JSON file and activate it
---@param filepath string
---@return boolean, string|nil
function M.load_collection(filepath)
  local norm, perr = validate.safe_path(filepath, {
    must_exist = true,
    check_readable = true,
  })
  if not norm then
    return false, perr
  end

  local data, err = parser.read_json_file(norm)
  if not data then
    return false, err
  end

  local parsed, parse_err = parser.parse_collection(data)
  if not parsed then
    return false, parse_err
  end

  parsed.filepath = norm
  M.set_active(parsed, norm)

  vim.notify(
    string.format("Loaded Postman Collection: '%s' (%d requests)", parsed.name, #parsed.requests),
    vim.log.levels.INFO,
    { title = "Postman" }
  )
  return true, nil
end

--- Import a Postman Collection v2.1 JSON file and activate it (alias for load_collection)
---@param filepath string
---@return boolean, string|nil
function M.import_collection(filepath)
  return M.load_collection(filepath)
end

--- Create a new in-memory PostmanCollection and set it active
---@param name? string
---@param opts? string|{ filepath?: string, description?: string, auth?: table, variables?: table, variable_items?: table[] }
---@return table
function M.new_collection(name, opts)
  local col_name = (type(name) == "string" and name ~= "") and name or "New Postman Collection"
  local filepath = nil
  local opts_tbl = {}
  if type(opts) == "string" then
    filepath = opts ~= "" and opts or nil
  elseif type(opts) == "table" then
    opts_tbl = opts
    if type(opts.filepath) == "string" and opts.filepath ~= "" then
      filepath = opts.filepath
    end
  end

  local col_id = generate_id(col_name)
  local variable_items = {}
  local variables = {}
  if type(opts_tbl.variable_items) == "table" then
    for _, v in ipairs(opts_tbl.variable_items) do
      if type(v) == "table" and v.key ~= nil then
        local key = tostring(v.key)
        local val = tostring(v.value or "")
        local disabled = v.disabled == true
        table.insert(variable_items, {
          key = key,
          value = val,
          type = v.type,
          disabled = disabled,
        })
        if not disabled then
          variables[key] = val
        end
      end
    end
  elseif type(opts_tbl.variables) == "table" then
    local keys = vim.tbl_keys(opts_tbl.variables)
    table.sort(keys)
    for _, k in ipairs(keys) do
      local key = tostring(k)
      local val = tostring(opts_tbl.variables[k] or "")
      variables[key] = val
      table.insert(variable_items, { key = key, value = val, disabled = false })
    end
  end

  local col_desc = type(opts_tbl.description) == "string" and opts_tbl.description or ""
  local col_auth = type(opts_tbl.auth) == "table" and vim.deepcopy(opts_tbl.auth) or nil

  local col = {
    id = col_id,
    name = col_name,
    description = col_desc,
    filepath = filepath,
    variables = variables,
    variable_items = variable_items,
    auth = col_auth,
    tree = {},
    requests = {},
    dirty = true,
    raw = {
      info = {
        _postman_id = col_id,
        name = col_name,
        description = col_desc ~= "" and col_desc or nil,
        schema = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json",
      },
      item = {},
    },
  }
  M.set_active(col, filepath)
  return col
end

---@param nodes table[]
---@param folder_id string
---@param ancestors table[]
---@return table|nil, table[]|nil
local function find_folder_with_ancestors(nodes, folder_id, ancestors)
  for _, node in ipairs(nodes or {}) do
    if type(node) == "table" and type(node.items) == "table" then
      if node.id == folder_id then
        return node, ancestors
      end
      local next_anc = vim.list_extend(vim.deepcopy(ancestors), { node })
      local nested, nested_anc = find_folder_with_ancestors(node.items, folder_id, next_anc)
      if nested then
        return nested, nested_anc
      end
    end
  end
  return nil, nil
end

---@param nodes table[]
---@param segments string[]
---@return table|nil, table[]|nil
local function find_folder_by_segments(nodes, segments)
  if #segments == 0 then
    return nil, nil
  end
  local cur_items = nodes
  local ancestors = {}
  local matched = nil
  for i, seg in ipairs(segments) do
    local found = nil
    for _, node in ipairs(cur_items or {}) do
      if type(node) == "table" and type(node.items) == "table" and node.name == seg then
        found = node
        break
      end
    end
    if not found then
      return nil, nil
    end
    if i == #segments then
      matched = found
    else
      table.insert(ancestors, found)
      cur_items = found.items
    end
  end
  return matched, ancestors
end

---@param tree table[]
---@param folder_id_or_path any
---@return table|nil, table[]|nil, string|nil
local function resolve_folder_in_tree(tree, folder_id_or_path)
  if folder_id_or_path == nil or folder_id_or_path == "" then
    return nil, {}, nil
  end

  if type(folder_id_or_path) == "string" then
    local by_id, anc = find_folder_with_ancestors(tree, folder_id_or_path, {})
    if by_id then
      return by_id, anc, nil
    end

    local segments = {}
    for _, part in ipairs(vim.split(folder_id_or_path, "/", { plain = true })) do
      local trimmed = vim.trim(part)
      if trimmed ~= "" then
        table.insert(segments, trimmed)
      end
    end
    local by_path, path_anc = find_folder_by_segments(tree, segments)
    if by_path then
      return by_path, path_anc, nil
    end
    return nil, nil, "Target folder not found: " .. folder_id_or_path
  end

  if type(folder_id_or_path) == "table" then
    if #folder_id_or_path == 0 then
      return nil, {}, nil
    end
    local segments = {}
    for _, part in ipairs(folder_id_or_path) do
      local trimmed = vim.trim(tostring(part or ""))
      if trimmed ~= "" then
        table.insert(segments, trimmed)
      end
    end
    local by_path, path_anc = find_folder_by_segments(tree, segments)
    if by_path then
      return by_path, path_anc, nil
    end
    return nil, nil, "Target folder not found: " .. table.concat(segments, " / ")
  end

  return nil, nil, "Invalid folder identifier"
end

---@param tree table[]
---@param id string
---@return boolean
local function id_exists_in_tree(tree, id)
  for _, node in ipairs(tree or {}) do
    if type(node) == "table" then
      if node.id == id then
        return true
      end
      if type(node.items) == "table" and id_exists_in_tree(node.items, id) then
        return true
      end
    end
  end
  return false
end

---@param headers_tbl table|nil
---@param header_list_tbl table|nil
---@return table<string, string>, table[]
local function build_headers_pair(headers_tbl, header_list_tbl)
  local headers = {}
  local header_list = {}

  if type(header_list_tbl) == "table" then
    for _, h in ipairs(header_list_tbl) do
      if type(h) == "table" and h.key ~= nil then
        local key = tostring(h.key)
        local val = tostring(h.value or "")
        local enabled = (h.enabled == nil or h.enabled == true) and not h.disabled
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

  if type(headers_tbl) == "table" then
    local keys = vim.tbl_keys(headers_tbl)
    table.sort(keys)
    for _, k in ipairs(keys) do
      local key = tostring(k)
      local val = tostring(headers_tbl[k] or "")
      headers[key] = val
      table.insert(header_list, {
        key = key,
        value = val,
        enabled = true,
      })
    end
  end

  return headers, header_list
end

--- Find a folder by ID or path inside the active collection
---@param folder_id_or_path string|string[]
---@return table|nil, table[]
function M.get_folder(folder_id_or_path)
  if not M.active_collection then
    return nil, {}
  end
  local folder, anc = resolve_folder_in_tree(M.active_collection.tree, folder_id_or_path)
  return folder, anc or {}
end

--- Create a new folder in the active collection (at root or inside `parent_folder_id_or_path`)
---@param name string|{ name: string, description?: string, auth?: table }
---@param parent_folder_id_or_path? string|string[]
---@return table|nil, string|nil
function M.create_folder(name, parent_folder_id_or_path)
  if not M.active_collection then
    return nil, "No active collection"
  end

  local raw_name = type(name) == "table" and name.name or name
  if type(raw_name) ~= "string" or vim.trim(raw_name) == "" then
    return nil, "Folder name cannot be empty"
  end
  local folder_name = vim.trim(raw_name)

  local parent_folder, _, ferr = resolve_folder_in_tree(M.active_collection.tree, parent_folder_id_or_path)
  if ferr then
    return nil, ferr
  end

  local target_items = parent_folder and parent_folder.items or M.active_collection.tree
  local folder = {
    id = generate_id("FOLDER\0" .. folder_name),
    name = folder_name,
    description = (type(name) == "table" and type(name.description) == "string") and name.description or nil,
    auth = (type(name) == "table" and type(name.auth) == "table") and vim.deepcopy(name.auth) or nil,
    items = {},
    raw_item = nil,
  }

  table.insert(target_items, folder)
  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return folder, nil
end

--- Rename an existing folder by ID and re-sync `tree <-> requests` (updates all descendant `folder`/`path`)
---@param folder_id string
---@param new_name string
---@return boolean, string|nil
function M.rename_folder(folder_id, new_name)
  if not M.active_collection then
    return false, "No active collection"
  end
  if type(folder_id) ~= "string" or folder_id == "" then
    return false, "Invalid folder ID"
  end
  if type(new_name) ~= "string" or vim.trim(new_name) == "" then
    return false, "New folder name cannot be empty"
  end

  local folder = find_folder_with_ancestors(M.active_collection.tree, folder_id, {})
  if not folder then
    return false, "Folder not found: " .. folder_id
  end

  local trimmed = vim.trim(new_name)
  folder.name = trimmed
  if type(folder.raw_item) == "table" then
    folder.raw_item.name = trimmed
  end

  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return true, nil
end

---@param nodes table[]
---@param folder_id string
---@return boolean
local function remove_folder_from_tree(nodes, folder_id)
  for i, node in ipairs(nodes or {}) do
    if type(node) == "table" and type(node.items) == "table" then
      if node.id == folder_id then
        table.remove(nodes, i)
        return true
      end
      if remove_folder_from_tree(node.items, folder_id) then
        return true
      end
    end
  end
  return false
end

--- Delete a folder (and its nested items) by ID and re-sync `tree <-> requests`
---@param folder_id string
---@return boolean, string|nil
function M.delete_folder(folder_id)
  if not M.active_collection then
    return false, "No active collection"
  end
  if type(folder_id) ~= "string" or folder_id == "" then
    return false, "Invalid folder ID"
  end

  local removed = remove_folder_from_tree(M.active_collection.tree, folder_id)
  if not removed then
    return false, "Folder not found: " .. folder_id
  end

  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return true, nil
end

--- Create a new canonical PostmanRequest inside the active collection and re-sync `tree <-> requests`
---@param req_opts table|nil
---@param parent_folder_id_or_path? string|string[]
---@return table|nil, string|nil
function M.create_request(req_opts, parent_folder_id_or_path)
  if not M.active_collection then
    return nil, "No active collection"
  end
  if req_opts ~= nil and type(req_opts) ~= "table" then
    return nil, "Invalid request options"
  end
  req_opts = req_opts or {}

  local method, merr = validate.method(req_opts.method or "GET")
  if not method then
    return nil, merr
  end

  local parent_folder, _, ferr = resolve_folder_in_tree(M.active_collection.tree, parent_folder_id_or_path)
  if ferr then
    return nil, ferr
  end

  local req_name = (type(req_opts.name) == "string" and vim.trim(req_opts.name) ~= "") and vim.trim(req_opts.name)
    or "New Request"
  local req_url = tostring(req_opts.url or "")
  local req_id = (
    type(req_opts.id) == "string"
    and req_opts.id ~= ""
    and not id_exists_in_tree(M.active_collection.tree, req_opts.id)
  )
      and req_opts.id
    or generate_id(method .. "\0" .. req_name .. "\0" .. req_url)

  local headers, header_list = build_headers_pair(req_opts.headers, req_opts.header_list)
  local body_mode =
    tostring(req_opts.body_mode or ((req_opts.body and req_opts.body ~= "") and "raw" or "none")):lower()
  local urlencoded = type(req_opts.urlencoded) == "table" and vim.deepcopy(req_opts.urlencoded) or {}
  local formdata = type(req_opts.formdata) == "table" and vim.deepcopy(req_opts.formdata) or {}
  local body = req_opts.body
  if body == nil and body_mode == "urlencoded" and #urlencoded > 0 then
    body = validate.encode_urlencoded_pairs(urlencoded)
  end

  local req = {
    id = req_id,
    name = req_name,
    method = method,
    url = req_url,
    query_params = type(req_opts.query_params) == "table" and vim.deepcopy(req_opts.query_params) or {},
    headers = headers,
    header_list = header_list,
    auth = type(req_opts.auth) == "table" and vim.deepcopy(req_opts.auth) or nil,
    body_mode = body_mode,
    body = body,
    urlencoded = urlencoded,
    formdata = formdata,
    extract = type(req_opts.extract) == "table" and vim.deepcopy(req_opts.extract) or {},
    next_request_id = (type(req_opts.next_request_id) == "string" and req_opts.next_request_id ~= "")
        and req_opts.next_request_id
      or nil,
    folder = "",
    path = {},
    description = type(req_opts.description) == "string" and req_opts.description or nil,
    dirty = true,
    raw_item = nil,
  }

  local target_items = parent_folder and parent_folder.items or M.active_collection.tree
  table.insert(target_items, req)
  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return req, nil
end

--- Update fields on an existing request by ID and re-sync `tree <-> requests`
---@param request_id string
---@param patch table
---@return table|nil, string|nil
function M.update_request(request_id, patch)
  if not M.active_collection then
    return nil, "No active collection"
  end
  if type(request_id) ~= "string" or request_id == "" then
    return nil, "Invalid request ID"
  end
  if type(patch) ~= "table" then
    return nil, "Invalid patch table"
  end

  local req = M.get_request(request_id)
  if not req then
    return nil, "Request not found: " .. request_id
  end

  if patch.method ~= nil then
    local method, merr = validate.method(patch.method)
    if not method then
      return nil, merr
    end
    req.method = method
  end

  if patch.name ~= nil then
    local name_str = vim.trim(tostring(patch.name))
    if name_str == "" then
      return nil, "Request name cannot be empty"
    end
    req.name = name_str
  end

  if patch.url ~= nil then
    req.url = tostring(patch.url)
  end
  if patch.description ~= nil then
    if patch.description == false or patch.description == vim.NIL then
      req.description = nil
    else
      req.description = tostring(patch.description)
    end
  end
  if patch.query_params ~= nil and type(patch.query_params) == "table" then
    req.query_params = vim.deepcopy(patch.query_params)
  end
  if patch.header_list ~= nil and type(patch.header_list) == "table" then
    req.headers, req.header_list = build_headers_pair(nil, patch.header_list)
  elseif patch.headers ~= nil and type(patch.headers) == "table" then
    req.headers, req.header_list = build_headers_pair(patch.headers, nil)
  end
  if patch.auth ~= nil then
    if patch.auth == false or patch.auth == vim.NIL then
      req.auth = nil
    elseif type(patch.auth) == "table" then
      req.auth = vim.deepcopy(patch.auth)
    end
  end
  if patch.body_mode ~= nil then
    req.body_mode = tostring(patch.body_mode):lower()
  end
  if patch.clear_body == true or patch.body == false or patch.body == vim.NIL then
    req.body = nil
  elseif patch.body ~= nil then
    req.body = tostring(patch.body)
  end
  if patch.urlencoded ~= nil and type(patch.urlencoded) == "table" then
    req.urlencoded = vim.deepcopy(patch.urlencoded)
  end
  if patch.formdata ~= nil and type(patch.formdata) == "table" then
    req.formdata = vim.deepcopy(patch.formdata)
  end
  if patch.clear_extract == true or patch.extract == false or patch.extract == vim.NIL then
    req.extract = {}
  elseif patch.extract ~= nil and type(patch.extract) == "table" then
    req.extract = vim.deepcopy(patch.extract)
  end
  if
    patch.clear_next_request_id == true
    or patch.next_request_id == false
    or patch.next_request_id == ""
    or patch.next_request_id == vim.NIL
  then
    req.next_request_id = nil
  elseif patch.next_request_id ~= nil then
    req.next_request_id = (type(patch.next_request_id) == "string" and patch.next_request_id ~= "")
        and patch.next_request_id
      or nil
  end
  if patch.insecure ~= nil then
    req.insecure = patch.insecure == true or nil
  end

  req.dirty = true
  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return req, nil
end

--- Duplicate an existing request by ID (with a fresh ID and optional new name / target folder)
---@param request_id string
---@param opts? string|{ name?: string, folder_id?: string|string[], parent_folder_id?: string|string[] }
---@return table|nil, string|nil
function M.duplicate_request(request_id, opts)
  if not M.active_collection then
    return nil, "No active collection"
  end
  if type(request_id) ~= "string" or request_id == "" then
    return nil, "Invalid request ID"
  end

  local orig, ancestors = M.get_request(request_id)
  if not orig then
    return nil, "Request not found: " .. request_id
  end

  local opts_tbl = type(opts) == "string" and { name = opts } or (type(opts) == "table" and opts or {})
  local dup = vim.deepcopy(orig)
  local new_name = (type(opts_tbl.name) == "string" and vim.trim(opts_tbl.name) ~= "") and vim.trim(opts_tbl.name)
    or (tostring(orig.name or "Request") .. " (Copy)")
  dup.name = new_name
  dup.id = generate_id(tostring(dup.method or "GET") .. "\0" .. new_name .. "\0" .. tostring(dup.url or ""))
  dup.dirty = true
  if type(dup.raw_item) == "table" then
    dup.raw_item.id = dup.id
    dup.raw_item.name = dup.name
  end

  local explicit_target = opts_tbl.folder_id
  if explicit_target == nil then
    explicit_target = opts_tbl.parent_folder_id
  end
  local target_items
  if explicit_target ~= nil then
    local folder, _, ferr = resolve_folder_in_tree(M.active_collection.tree, explicit_target)
    if ferr then
      return nil, ferr
    end
    target_items = folder and folder.items or M.active_collection.tree
    table.insert(target_items, dup)
  else
    target_items = (#ancestors > 0 and ancestors[#ancestors].items) or M.active_collection.tree
    local insert_idx = #target_items + 1
    for i, node in ipairs(target_items) do
      if node.id == orig.id then
        insert_idx = i + 1
        break
      end
    end
    table.insert(target_items, insert_idx, dup)
  end

  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return dup, nil
end

--- Add a request to the active collection (optionally inside `folder_id_or_path`) and re-sync `tree <-> requests`
---@param req table
---@param folder_id_or_path? string|string[]
---@return boolean, string|nil
function M.add_request(req, folder_id_or_path)
  if not M.active_collection then
    return false, "No active collection"
  end
  if type(req) ~= "table" then
    return false, "Invalid request table"
  end

  if not req.id or req.id == "" or id_exists_in_tree(M.active_collection.tree, req.id) then
    req.id = generate_id(tostring(req.name or "") .. "\0" .. tostring(req.url or ""))
  end

  local folder, _, ferr = resolve_folder_in_tree(M.active_collection.tree, folder_id_or_path)
  if ferr then
    return false, ferr
  end
  local target_items = folder and folder.items or M.active_collection.tree

  table.insert(target_items, req)
  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return true, nil
end

---@param nodes table[]
---@param request_id string
---@return boolean
local function remove_request_from_tree(nodes, request_id)
  for i, node in ipairs(nodes or {}) do
    if type(node) == "table" then
      if type(node.items) == "table" then
        if remove_request_from_tree(node.items, request_id) then
          return true
        end
      elseif node.id == request_id then
        table.remove(nodes, i)
        return true
      end
    end
  end
  return false
end

--- Delete a request by ID from the active collection and re-sync `tree <-> requests`
---@param request_id string
---@return boolean, string|nil
function M.delete_request(request_id)
  if not M.active_collection then
    return false, "No active collection"
  end
  local removed = remove_request_from_tree(M.active_collection.tree, request_id)
  if not removed then
    return false, "Request not found: " .. tostring(request_id)
  end
  M.active_collection.dirty = true
  M.sync(M.active_collection)
  return true, nil
end

--- Save active collection to disk as Postman v2.1.0 JSON atomically with 0600 permissions
---@param filepath? string
---@param opts? { force?: boolean, no_overwrite?: boolean, base_dir?: string }
---@return boolean, string|nil
function M.save_collection(filepath, opts)
  opts = opts or {}
  if not M.active_collection then
    return false, "No active collection loaded"
  end

  local target = filepath or M.active_collection_file or M.active_collection.filepath
  if type(target) ~= "string" or target == "" then
    return false, "No collection file path specified"
  end

  local norm, perr = validate.safe_path(target, {
    base_dir = opts.base_dir,
    allow_overwrite = opts.no_overwrite ~= true,
    no_overwrite = opts.no_overwrite == true,
    force = opts.force ~= false,
  })
  if not norm then
    return false, perr
  end

  local ok_dir, dir_err = ensure_parent_dir(norm)
  if not ok_dir then
    return false, dir_err
  end

  M.sync(M.active_collection)
  local encoded, enc_err = parser.serialize_collection_v21(M.active_collection)
  if not encoded then
    return false, enc_err or "Failed to encode collection JSON"
  end

  local wok, werr = validate.write_secure_file(norm, encoded, {
    base_dir = opts.base_dir,
    force = opts.force ~= false and opts.no_overwrite ~= true,
    no_overwrite = opts.no_overwrite == true,
  })
  if not wok then
    return false, werr
  end

  M.active_collection.dirty = false
  M.active_collection.filepath = norm
  M.active_collection_file = norm
  return true, norm
end

--- Alias for `save_collection`
---@param filepath? string
---@param opts? table
---@return boolean, string|nil
function M.save(filepath, opts)
  return M.save_collection(filepath, opts)
end

--- Export active collection to a Postman v2.1.0 JSON file (refuses overwrite unless force/overwrite = true)
---@param filepath string
---@param opts? { force?: boolean, overwrite?: boolean, no_overwrite?: boolean, base_dir?: string }
---@return boolean, string|nil
function M.export_collection(filepath, opts)
  opts = opts or {}
  if not M.active_collection then
    return false, "No active collection loaded"
  end
  if type(filepath) ~= "string" or vim.trim(filepath) == "" then
    return false, "No export file path specified"
  end

  local force = (opts.force == true) or (opts.overwrite == true)
  local no_overwrite = (opts.no_overwrite == true) or not force
  local norm, perr = validate.safe_path(vim.trim(filepath), {
    base_dir = opts.base_dir,
    allow_overwrite = not no_overwrite,
    no_overwrite = no_overwrite,
    force = force,
  })
  if not norm then
    return false, perr
  end

  local ok_dir, dir_err = ensure_parent_dir(norm)
  if not ok_dir then
    return false, dir_err
  end

  M.sync(M.active_collection)
  local encoded, enc_err = parser.serialize_collection_v21(M.active_collection)
  if not encoded then
    return false, enc_err or "Failed to encode collection JSON"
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

--- Export active collection to `.http` file using safe_path & overwrite check
---@param output_file? string
---@param opts? { force?: boolean, overwrite?: boolean, base_dir?: string }
---@return boolean, string|nil
function M.export_to_http(output_file, opts)
  opts = opts or {}
  if not M.active_collection then
    vim.notify("No active collection loaded to export. Load one first.", vim.log.levels.WARN, { title = "Postman" })
    return false, "No active collection loaded"
  end

  local target = output_file
  if type(target) ~= "string" or vim.trim(target) == "" then
    local base_name = M.active_collection_file and vim.fn.fnamemodify(M.active_collection_file, ":t:r") or "collection"
    target = base_name .. ".http"
  end

  local force = (opts.force == true) or (opts.overwrite == true)
  local norm, perr = validate.safe_path(target, {
    base_dir = opts.base_dir,
    check_writable_parent = true,
    allow_overwrite = force,
    no_overwrite = not force,
    force = force,
  })
  if not norm then
    return false, perr
  end

  M.sync(M.active_collection)

  local lines = {
    "### " .. (M.active_collection.name or "Postman Collection"),
    "### Auto-generated from Postman Collection",
    "",
  }

  for _, req in ipairs(M.active_collection.requests or {}) do
    local prefix = (type(req.folder) == "string" and req.folder ~= "") and (req.folder .. " > ") or ""
    table.insert(lines, "### " .. prefix .. (req.name or "Request"))
    table.insert(lines, (req.method or "GET") .. " " .. (req.url or ""))

    if type(req.header_list) == "table" and #req.header_list > 0 then
      for _, h in ipairs(req.header_list) do
        if h.enabled ~= false then
          table.insert(lines, tostring(h.key) .. ": " .. tostring(h.value or ""))
        end
      end
    else
      local hkeys = vim.tbl_keys(req.headers or {})
      table.sort(hkeys)
      for _, hk in ipairs(hkeys) do
        table.insert(lines, hk .. ": " .. tostring(req.headers[hk] or ""))
      end
    end

    local body_text = req.body
    if (not body_text or body_text == "") and req.body_mode == "urlencoded" and type(req.urlencoded) == "table" then
      body_text = validate.encode_urlencoded_pairs(req.urlencoded)
    end

    if body_text and body_text ~= "" then
      table.insert(lines, "")
      local b_lines = vim.split(body_text, "\r?\n", { plain = false })
      for _, bl in ipairs(b_lines) do
        table.insert(lines, bl)
      end
    end

    table.insert(lines, "")
    table.insert(lines, "")
  end

  local wok, werr = validate.write_secure_file(norm, table.concat(lines, "\n"), {
    base_dir = opts.base_dir,
    force = force,
    no_overwrite = not force,
  })
  if not wok then
    return false, werr
  end

  vim.notify("Exported collection to " .. norm, vim.log.levels.INFO, { title = "Postman Export" })
  return true, norm
end

return M
