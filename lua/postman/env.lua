-- =============================================================================
-- lua/postman/env.lua
-- Environment & Variable Scope Manager (Level 2 -> config, utils/validate,
-- utils/redact, utils/json)
-- =============================================================================

local config = require("postman.config")
local validate = require("postman.utils.validate")
local redact = require("postman.utils.redact")
local json = require("postman.utils.json")

local M = {
  active_env_file = nil,
  active_env_name = "None (No Environment)",
  active_env_data = nil,
  env_vars = {},
  env_entries = {},
  collection_vars = {},
  collection_entries = {},
  runtime_vars = {},
  runtime_entries = {},
}

local MAX_INTERP_DEPTH = 5

---@param key any
---@param var_type? any
---@param explicit_secret? boolean
---@return boolean
local function is_secret_var(key, var_type, explicit_secret)
  if explicit_secret == true or var_type == "secret" then
    return true
  end
  if explicit_secret == false then
    return false
  end
  return redact.is_sensitive_key(key)
end

---@param key string
---@return boolean|nil
local function lookup_existing_secret_flag(key)
  if type(key) ~= "string" or key == "" then
    return nil
  end
  local re = M.runtime_entries[key]
  if re and re.secret ~= nil then
    return re.secret == true
  end
  for _, entry in ipairs(M.env_entries) do
    if entry.key == key and entry.enabled ~= false and entry.secret ~= nil then
      return entry.secret == true
    end
  end
  for _, entry in ipairs(M.collection_entries) do
    if entry.key == key and entry.enabled ~= false and entry.secret ~= nil then
      return entry.secret == true
    end
  end
  return nil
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

---@param filepath string
---@return string|nil, string|nil
local function read_text_file(filepath)
  local norm, err = validate.safe_path(filepath, {
    must_exist = true,
    check_readable = true,
  })
  if not norm then
    return nil, err
  end

  local st = vim.uv.fs_stat(norm)
  if not st then
    return nil, "File not found: " .. norm
  end

  local fd, oerr = vim.uv.fs_open(norm, "r", 0)
  if not fd then
    return nil, "Failed to open file: " .. tostring(oerr)
  end

  local content, rerr = vim.uv.fs_read(fd, st.size, 0)
  vim.uv.fs_close(fd)
  if content == nil then
    return nil, "Failed to read file: " .. tostring(rerr)
  end

  return content, nil
end

--- Reset all runtime variables
function M.clear_runtime_vars()
  M.runtime_vars = {}
  M.runtime_entries = {}
end

--- Clear active environment variables
function M.clear_env()
  M.active_env_file = nil
  M.active_env_name = "None (No Environment)"
  M.active_env_data = nil
  M.env_vars = {}
  M.env_entries = {}
end

--- Set collection variables from either a flat key->value map or a Postman variable_items list
---@param vars_or_items table|nil
function M.set_collection_vars(vars_or_items)
  M.collection_vars = {}
  M.collection_entries = {}

  if type(vars_or_items) ~= "table" then
    return
  end

  if vim.islist(vars_or_items) then
    for _, item in ipairs(vars_or_items) do
      if type(item) == "table" and item.key ~= nil then
        local key = tostring(item.key)
        local val = tostring(item.value or "")
        local enabled = (item.disabled ~= true) and (item.enabled ~= false)
        local secret = is_secret_var(key, item.type, item.secret == true)
        table.insert(M.collection_entries, {
          key = key,
          value = val,
          secret = secret,
          enabled = enabled,
          source = "collection",
          type = item.type,
        })
        if enabled then
          M.collection_vars[key] = val
        end
      end
    end
    return
  end

  local keys = vim.tbl_keys(vars_or_items)
  table.sort(keys)
  for _, k in ipairs(keys) do
    local key = tostring(k)
    local val = tostring(vars_or_items[k] or "")
    M.collection_vars[key] = val
    table.insert(M.collection_entries, {
      key = key,
      value = val,
      secret = is_secret_var(key),
      enabled = true,
      source = "collection",
    })
  end
end

---@param entries table[]
---@param key string
---@param value string
---@param secret boolean
---@param var_type? string
---@param source? string
---@param enabled? boolean
---@param secret_explicit? boolean
local function upsert_entry(entries, key, value, secret, var_type, source, enabled, secret_explicit)
  local is_enabled = enabled ~= false
  for _, entry in ipairs(entries) do
    if entry.key == key then
      entry.value = value
      entry.enabled = is_enabled
      entry.secret = secret
      if secret_explicit ~= nil then
        entry.secret_explicit = secret_explicit
      end
      if source then
        entry.source = source
      end
      if var_type then
        entry.type = var_type
      end
      return
    end
  end
  table.insert(entries, {
    key = key,
    value = value,
    secret = secret,
    secret_explicit = secret_explicit,
    enabled = is_enabled,
    source = source or "environment",
    type = var_type or (secret and "secret" or "default"),
  })
end

---@param entries table[]
---@param key string
---@return table|nil
local function find_entry(entries, key)
  for _, entry in ipairs(entries) do
    if entry.key == key then
      return entry
    end
  end
  return nil
end

--- Set a variable in runtime (default), environment, or collection scope.
--- Supports both `set_var(key, val, opts)` and `set_var(key, val, scope, opts)`.
--- Secret values are always masked in notifications.
---@param key string
---@param value any
---@param scope_or_opts? string|{ scope?: "runtime"|"environment"|"env"|"collection", secret?: boolean, silent?: boolean, enabled?: boolean }
---@param extra_opts? { scope?: "runtime"|"environment"|"env"|"collection", secret?: boolean, silent?: boolean, enabled?: boolean }
function M.set_var(key, value, scope_or_opts, extra_opts)
  local opts
  local scope
  if type(scope_or_opts) == "string" then
    scope = scope_or_opts
    opts = type(extra_opts) == "table" and extra_opts or {}
  else
    opts = type(scope_or_opts) == "table" and scope_or_opts or {}
    scope = opts.scope or "runtime"
  end

  if type(key) ~= "string" or key == "" then
    return
  end

  local str_val = value == nil and "" or tostring(value)
  local enabled = opts.enabled ~= false
  local existing_entry
  if scope == "env" or scope == "environment" then
    existing_entry = find_entry(M.env_entries, key)
  elseif scope == "collection" then
    existing_entry = find_entry(M.collection_entries, key)
  else
    existing_entry = M.runtime_entries[key]
  end

  local explicit_secret = opts.secret
  if explicit_secret == nil and existing_entry and existing_entry.secret ~= nil then
    explicit_secret = existing_entry.secret
  end
  local secret = is_secret_var(key, explicit_secret == true and "secret" or nil, explicit_secret)

  if scope == "env" or scope == "environment" then
    if enabled then
      M.env_vars[key] = str_val
    else
      M.env_vars[key] = nil
    end
    upsert_entry(
      M.env_entries,
      key,
      str_val,
      secret,
      secret and "secret" or "default",
      "environment",
      enabled,
      opts.secret ~= nil and true or (existing_entry and existing_entry.secret_explicit)
    )
  elseif scope == "collection" then
    if enabled then
      M.collection_vars[key] = str_val
    else
      M.collection_vars[key] = nil
    end
    upsert_entry(
      M.collection_entries,
      key,
      str_val,
      secret,
      secret and "secret" or "default",
      "collection",
      enabled,
      opts.secret ~= nil and true or (existing_entry and existing_entry.secret_explicit)
    )
  else
    if enabled then
      M.runtime_vars[key] = str_val
    else
      M.runtime_vars[key] = nil
    end
    M.runtime_entries[key] = {
      key = key,
      value = str_val,
      secret = secret,
      secret_explicit = opts.secret ~= nil and true or (existing_entry and existing_entry.secret_explicit),
      enabled = enabled,
      source = "runtime",
    }
  end

  if not opts.silent then
    local display_val = secret and redact.mask_value(str_val)
      or redact.redact_secret_values(str_val, M.get_secret_values())
    vim.notify(
      string.format("Postman Variable Set [%s]: %s = %s", scope, key, display_val),
      vim.log.levels.INFO,
      { title = "Postman Env" }
    )
  end
end

---@param entries table[]
---@param key string
---@return boolean
local function remove_entries_by_key(entries, key)
  local removed = false
  for i = #entries, 1, -1 do
    if entries[i].key == key then
      table.remove(entries, i)
      removed = true
    end
  end
  return removed
end

--- Delete a variable from the specified scope ("runtime" default, "env"/"environment", "collection", or "all")
---@param key string
---@param scope? "runtime"|"environment"|"env"|"collection"|"all"
---@return boolean
function M.delete_var(key, scope)
  if type(key) ~= "string" or key == "" then
    return false
  end
  local target = scope or "runtime"
  local deleted = false

  if target == "all" or target == "runtime" then
    if M.runtime_vars[key] ~= nil or M.runtime_entries[key] ~= nil then
      M.runtime_vars[key] = nil
      M.runtime_entries[key] = nil
      deleted = true
    end
  end
  if target == "all" or target == "env" or target == "environment" then
    if M.env_vars[key] ~= nil then
      M.env_vars[key] = nil
      deleted = true
    end
    if remove_entries_by_key(M.env_entries, key) then
      deleted = true
    end
  end
  if target == "all" or target == "collection" then
    if M.collection_vars[key] ~= nil then
      M.collection_vars[key] = nil
      deleted = true
    end
    if remove_entries_by_key(M.collection_entries, key) then
      deleted = true
    end
  end

  return deleted
end

--- Mark or unmark a variable as secret in the specified scope (or all scopes containing the key when omitted)
---@param key string
---@param is_secret? boolean
---@param scope? "runtime"|"environment"|"env"|"collection"
---@return boolean
function M.set_secret(key, is_secret, scope)
  if type(key) ~= "string" or key == "" then
    return false
  end
  local flag = (is_secret == nil) and true or (is_secret == true)
  local var_type = flag and "secret" or "default"
  local updated = false

  local function update_list(entries)
    local hit = false
    for _, entry in ipairs(entries) do
      if entry.key == key then
        entry.secret = flag
        entry.secret_explicit = true
        entry.type = var_type
        hit = true
      end
    end
    return hit
  end

  if scope == nil or scope == "runtime" then
    if M.runtime_entries[key] then
      M.runtime_entries[key].secret = flag
      M.runtime_entries[key].secret_explicit = true
      updated = true
    elseif M.runtime_vars[key] ~= nil then
      M.runtime_entries[key] = {
        key = key,
        value = M.runtime_vars[key],
        secret = flag,
        secret_explicit = true,
        enabled = true,
        source = "runtime",
      }
      updated = true
    end
  end

  if scope == nil or scope == "env" or scope == "environment" then
    if update_list(M.env_entries) then
      updated = true
    elseif M.env_vars[key] ~= nil then
      upsert_entry(M.env_entries, key, M.env_vars[key], flag, var_type, "environment", true, true)
      updated = true
    end
  end

  if scope == nil or scope == "collection" then
    if update_list(M.collection_entries) then
      updated = true
    elseif M.collection_vars[key] ~= nil then
      upsert_entry(M.collection_entries, key, M.collection_vars[key], flag, var_type, "collection", true, true)
      updated = true
    end
  end

  return updated
end

--- Mask a secret value for UI/log display
---@param val any
---@param opts? { reveal_edges?: boolean }
---@return string
function M.mask_value(val, opts)
  return redact.mask_value(val, opts)
end

--- Get variable value following precedence: runtime > environment > collection
---@param key string
---@return string|nil
function M.get_var(key)
  if type(key) ~= "string" or key == "" then
    return nil
  end
  if M.runtime_vars[key] ~= nil then
    return M.runtime_vars[key]
  end
  if M.env_vars[key] ~= nil then
    return M.env_vars[key]
  end
  if M.collection_vars[key] ~= nil then
    return M.collection_vars[key]
  end
  return nil
end

--- Return merged VariableEntry map following precedence: runtime > environment > collection
---@return table<string, { key: string, value: string, secret: boolean, enabled: boolean, source: "collection"|"environment"|"runtime" }>
function M.get_all_vars()
  local merged = {}

  for _, entry in ipairs(M.collection_entries) do
    if entry.enabled ~= false then
      merged[entry.key] = {
        key = entry.key,
        value = entry.value,
        secret = entry.secret == true,
        enabled = true,
        source = "collection",
      }
    end
  end
  for k, v in pairs(M.collection_vars) do
    if merged[k] == nil then
      merged[k] = {
        key = k,
        value = v,
        secret = is_secret_var(k),
        enabled = true,
        source = "collection",
      }
    end
  end

  for _, entry in ipairs(M.env_entries) do
    if entry.enabled ~= false then
      merged[entry.key] = {
        key = entry.key,
        value = entry.value,
        secret = entry.secret == true,
        enabled = true,
        source = "environment",
      }
    end
  end
  for k, v in pairs(M.env_vars) do
    if merged[k] == nil or merged[k].source == "collection" then
      merged[k] = {
        key = k,
        value = v,
        secret = (merged[k] and merged[k].secret) or is_secret_var(k),
        enabled = true,
        source = "environment",
      }
    end
  end

  for k, v in pairs(M.runtime_vars) do
    local re = M.runtime_entries[k]
    local prev_secret = merged[k] and merged[k].secret or false
    local resolved_secret
    if re and re.secret_explicit then
      resolved_secret = re.secret == true
    else
      resolved_secret = (re and re.secret == true) or prev_secret or is_secret_var(k)
    end
    merged[k] = {
      key = k,
      value = v,
      secret = resolved_secret,
      enabled = true,
      source = "runtime",
    }
  end

  return merged
end

--- Canonical alias returning merged VariableEntry map following precedence: runtime > environment > collection
---@return table<string, { key: string, value: string, secret: boolean, enabled: boolean, source: "collection"|"environment"|"runtime" }>
function M.get_effective_vars()
  return M.get_all_vars()
end

--- Backward-compatible alias for UI consumers
---@return table<string, { key: string, value: string, secret: boolean, enabled: boolean, source: string }>
function M.get_all_resolved()
  return M.get_all_vars()
end

--- Return sorted array of active VariableEntry items
---@return table[]
function M.list_vars()
  local all = M.get_all_vars()
  local keys = vim.tbl_keys(all)
  table.sort(keys)
  local list = {}
  for _, k in ipairs(keys) do
    table.insert(list, all[k])
  end
  return list
end

--- Return sorted array of VariableEntry items (effective merged scopes when scope is omitted, or a single scope)
---@param scope? "collection"|"environment"|"env"|"runtime"
---@return table[]
function M.list_variables(scope)
  if scope == nil then
    return M.list_vars()
  end
  local entries
  if scope == "collection" then
    entries = M.collection_entries
  elseif scope == "env" or scope == "environment" then
    entries = M.env_entries
  elseif scope == "runtime" then
    entries = vim.tbl_values(M.runtime_entries)
  else
    return {}
  end

  local copy = vim.deepcopy(entries)
  table.sort(copy, function(a, b)
    return tostring(a.key or "") < tostring(b.key or "")
  end)
  return copy
end

--- Return deduplicated secret values of length >= redact.MIN_SECRET_LENGTH (6) for redaction
---@return string[]
function M.get_secret_values()
  local seen = {}
  local secrets = {}

  local function add_if_secret(key, val, var_type, explicit_secret)
    if type(val) ~= "string" or #val < redact.MIN_SECRET_LENGTH then
      return
    end
    if is_secret_var(key, var_type, explicit_secret) and not seen[val] then
      seen[val] = true
      table.insert(secrets, val)
    end
  end

  local col_explicit_false = {}
  for _, entry in ipairs(M.collection_entries) do
    if entry.secret_explicit and entry.secret == false then
      col_explicit_false[entry.key] = true
    end
    if entry.enabled ~= false then
      add_if_secret(
        entry.key,
        entry.value,
        entry.type,
        entry.secret_explicit and entry.secret or (entry.secret == true or nil)
      )
    end
  end
  for k, v in pairs(M.collection_vars) do
    if not col_explicit_false[k] then
      add_if_secret(k, v)
    end
  end

  local env_explicit_false = {}
  for _, entry in ipairs(M.env_entries) do
    if entry.secret_explicit and entry.secret == false then
      env_explicit_false[entry.key] = true
    end
    if entry.enabled ~= false then
      add_if_secret(
        entry.key,
        entry.value,
        entry.type,
        entry.secret_explicit and entry.secret or (entry.secret == true or nil)
      )
    end
  end
  for k, v in pairs(M.env_vars) do
    if not env_explicit_false[k] then
      add_if_secret(k, v)
    end
  end

  for k, v in pairs(M.runtime_vars) do
    local re = M.runtime_entries[k]
    local exp = nil
    if re then
      exp = re.secret_explicit and re.secret or (re.secret == true or nil)
    end
    add_if_secret(k, v, nil, exp)
  end

  return secrets
end

--- Interpolate `{{var}}` placeholders with precedence runtime > environment > collection.
--- Caps nested expansion at MAX_INTERP_DEPTH (5) passes and detects cycles (`{{a}} -> {{b}} -> {{a}}`).
---@param str any
---@return string
function M.interpolate(str)
  if type(str) ~= "string" or str == "" then
    return ""
  end

  local function lookup(key)
    local trimmed = vim.trim(key)
    local val = M.get_var(trimmed)
    if val ~= nil then
      return tostring(val)
    end
    return "{{" .. trimmed .. "}}"
  end

  local current = str
  local seen = { [current] = true }

  for _ = 1, MAX_INTERP_DEPTH do
    local next_val, count = current:gsub("{{%s*([%w_%-%.]+)%s*}}", lookup)
    if count == 0 or next_val == current then
      return next_val
    end
    if seen[next_val] then
      return current
    end
    seen[next_val] = true
    current = next_val
  end

  return current
end

---@param env_data table
---@return table[], table<string, string>
local function parse_env_payload(env_data)
  local entries = {}
  local vars = {}

  if type(env_data) ~= "table" then
    return entries, vars
  end

  if type(env_data.values) == "table" and vim.islist(env_data.values) then
    for _, item in ipairs(env_data.values) do
      if type(item) == "table" and item.key ~= nil then
        local key = tostring(item.key)
        local val = tostring(item.value or "")
        local enabled = (item.enabled == nil) and true or (item.enabled == true)
        local secret = is_secret_var(key, item.type)
        table.insert(entries, {
          key = key,
          value = val,
          secret = secret,
          enabled = enabled,
          source = "environment",
          type = item.type,
        })
        if enabled then
          vars[key] = val
        end
      end
    end
    return entries, vars
  end

  local keys = {}
  for k, v in pairs(env_data) do
    if type(k) == "string" and type(v) ~= "table" and type(v) ~= "function" then
      table.insert(keys, k)
    end
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local val = tostring(env_data[k])
    local secret = is_secret_var(k)
    table.insert(entries, {
      key = k,
      value = val,
      secret = secret,
      enabled = true,
      source = "environment",
      type = secret and "secret" or "default",
    })
    vars[k] = val
  end

  return entries, vars
end

--- Load a Postman environment JSON file
---@param filepath string
---@return boolean, string|nil
function M.load_env(filepath)
  local content, rerr = read_text_file(filepath)
  if not content then
    return false, rerr
  end

  local data, derr = json.decode(content)
  if type(data) ~= "table" then
    return false, derr or "Invalid environment JSON"
  end

  local entries, vars = parse_env_payload(data)
  local norm = vim.fs.abspath(vim.fs.normalize(filepath))

  M.env_entries = entries
  M.env_vars = vars
  M.active_env_file = norm
  M.active_env_data = data
  M.active_env_name = (type(data.name) == "string" and data.name ~= "") and data.name
    or vim.fn.fnamemodify(norm, ":t:r")

  vim.notify(
    string.format("Active Environment: %s (%d variables)", M.active_env_name, vim.tbl_count(vars)),
    vim.log.levels.INFO,
    { title = "Postman Env" }
  )
  return true, nil
end

--- Backward-compatible alias for load_env
---@param filepath string
---@return boolean, string|nil
function M.load_env_file(filepath)
  return M.load_env(filepath)
end

--- Save active (or specified) environment to disk atomically with 0600 permissions
---@param filepath? string
---@param opts? { force?: boolean, no_overwrite?: boolean }
---@return boolean, string|nil
function M.save_env(filepath, opts)
  opts = opts or {}
  local target = filepath or M.active_env_file
  if type(target) ~= "string" or target == "" then
    return false, "No environment file path specified"
  end

  local norm, perr = validate.safe_path(target, {
    allow_overwrite = opts.no_overwrite ~= true,
    no_overwrite = opts.no_overwrite == true,
    force = opts.force ~= false,
  })
  if not norm then
    return false, perr
  end

  local dir_ok, dir_err = ensure_parent_dir(norm)
  if not dir_ok then
    return false, dir_err
  end

  local payload = type(M.active_env_data) == "table" and vim.deepcopy(M.active_env_data) or {}
  payload.name = payload.name
    or ((M.active_env_name ~= "None (No Environment)") and M.active_env_name or "Postman Environment")
  payload._postman_variable_scope = payload._postman_variable_scope or "environment"

  local values = {}
  local seen_keys = {}
  for _, entry in ipairs(M.env_entries) do
    seen_keys[entry.key] = true
    table.insert(values, {
      key = entry.key,
      value = entry.value or "",
      type = entry.secret and "secret" or (entry.type or "default"),
      enabled = entry.enabled ~= false,
    })
  end
  local extra_keys = vim.tbl_keys(M.env_vars)
  table.sort(extra_keys)
  for _, k in ipairs(extra_keys) do
    if not seen_keys[k] then
      local secret = is_secret_var(k)
      table.insert(values, {
        key = k,
        value = M.env_vars[k],
        type = secret and "secret" or "default",
        enabled = true,
      })
    end
  end
  payload.values = values

  local encoded, eerr = json.encode(payload)
  if not encoded then
    return false, eerr
  end

  local pretty, pok = json.pretty_format(encoded, { validate = false })
  local final_json = pok and pretty or encoded

  local wok, werr = validate.write_secure_file(norm, final_json .. "\n", {
    force = opts.force ~= false and opts.no_overwrite ~= true,
    no_overwrite = opts.no_overwrite == true,
  })
  if not wok then
    return false, werr
  end

  M.active_env_file = norm
  M.active_env_data = payload
  return true, nil
end

---@param filename string
---@return boolean
local function is_env_filename(filename)
  local lower = filename:lower()
  if lower:sub(-5) ~= ".json" then
    return false
  end
  return lower:find("environment", 1, true) ~= nil or lower:sub(-9) == ".env.json"
end

--- Fast pruned vim.fs.dir discovery for Postman environment files
---@param opts? { root?: string, max_depth?: integer, include_home?: boolean }
---@return string[]
function M.find_envs(opts)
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
        if ftype == "file" and is_env_filename(name) then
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
          if ftype == "file" and is_env_filename(name) then
            add_file(vim.fs.joinpath(home, name))
          end
        end
      end
    end
  end

  table.sort(files)
  return files
end

--- Backward-compatible alias for find_envs
---@param opts? table
---@return string[]
function M.find_env_files(opts)
  return M.find_envs(opts)
end

--- Check whether any key segment along a JSONPath / dot-bracket path is sensitive.
--- Walks dot segments, quoted bracket keys (`['...']`, `["..."]`), and unquoted
--- non-integer bracket keys, ignoring numeric array indices (`[0]`, `[-1]`).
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

--- Apply JSONPath extraction rules against a response body.
--- Respects `confirm_persist` before writing secret values to environment disk files.
---@param rules table[]|nil
---@param raw_body string|nil
---@param opts? { confirm_persist?: boolean, confirm_fn?: fun(var: string, scope: string): boolean }
---@return { applied: table[], errors: string[] }
function M.apply_extractions(rules, raw_body, opts)
  opts = opts or {}
  local out = { applied = {}, errors = {} }

  if type(rules) ~= "table" or #rules == 0 then
    return out
  end

  local decoded, derr = json.decode(raw_body)
  if decoded == nil and derr then
    table.insert(out.errors, "Failed to decode response JSON: " .. tostring(derr))
    return out
  end

  local should_save_env = false

  for _, rule in ipairs(rules) do
    if type(rule) == "table" then
      local path = type(rule.path) == "string" and vim.trim(rule.path) or ""
      local var = type(rule.var) == "string" and vim.trim(rule.var) or ""
      local scope = (rule.scope == "env" or rule.scope == "environment") and "env" or "runtime"

      if path == "" or var == "" then
        table.insert(out.errors, "Extraction rule missing 'path' or 'var'")
      else
        local val, xerr = json.extract_path(decoded, path)
        if val == nil then
          table.insert(
            out.errors,
            string.format("Extraction '%s' -> '%s': %s", path, var, tostring(xerr or "not found"))
          )
        else
          local str_val
          if type(val) == "table" then
            str_val = json.encode(val) or ""
          else
            str_val = tostring(val)
          end

          local existing_secret = lookup_existing_secret_flag(var)
          local secret = (rule.secret == true)
            or (existing_secret == true)
            or redact.is_sensitive_key(var)
            or is_sensitive_path(path)

          if scope == "env" then
            local confirmed = true
            if secret then
              confirmed = (rule.confirm_persist == true)
                or (opts.confirm_persist == true)
                or (
                  type(opts.confirm_fn) == "function"
                  and opts.confirm_fn(var, scope, { path = path, secret = secret }) == true
                )
            end

            if not confirmed then
              table.insert(
                out.errors,
                string.format(
                  "Refused to persist secret variable '%s' to environment file without confirm_persist",
                  var
                )
              )
              if opts.fallback_runtime == true or rule.fallback_runtime == true then
                M.set_var(var, str_val, "runtime", { secret = secret, silent = true })
                table.insert(out.applied, {
                  var = var,
                  path = path,
                  scope = "runtime",
                  secret = secret,
                  persisted = false,
                  refused_env_persist = true,
                })
              end
            else
              M.set_var(var, str_val, "env", { secret = secret, silent = true })
              should_save_env = M.active_env_file ~= nil
              table.insert(out.applied, {
                var = var,
                path = path,
                scope = "env",
                secret = secret,
                persisted = M.active_env_file ~= nil,
              })
            end
          else
            M.set_var(var, str_val, "runtime", { secret = secret, silent = true })
            table.insert(out.applied, {
              var = var,
              path = path,
              scope = "runtime",
              secret = secret,
              persisted = false,
            })
          end
        end
      end
    end
  end

  if should_save_env and M.active_env_file then
    local sok, serr = M.save_env(M.active_env_file, { force = true })
    if not sok then
      table.insert(out.errors, "Failed to persist environment file: " .. tostring(serr))
    end
  end

  return out
end

--- Backward-compatible single JSON field extraction into runtime scope (masks secret return value)
---@param json_str string
---@param json_path string
---@param var_name string
---@return boolean, string|nil
function M.extract_from_json(json_str, json_path, var_name)
  local data, err = json.decode(json_str)
  if data == nil and err then
    return false, "Failed to decode response JSON: " .. tostring(err)
  end

  local val, xerr = json.extract_path(data, json_path)
  if val == nil then
    return false, xerr or ("Field not found at path: " .. tostring(json_path))
  end

  local str_val = type(val) == "table" and (json.encode(val) or "") or tostring(val)
  local secret = is_secret_var(var_name) or is_sensitive_path(json_path)
  M.set_var(var_name, str_val, { scope = "runtime", secret = secret })
  return true, secret and redact.mask_value(str_val) or str_val
end

--- Interactive Environment Selector (kept decoupled from postman.init)
---@param callback? fun(env_name: string)
function M.select_env(callback)
  local files = M.find_envs()
  local items = {
    { display = "Clear active environment", action = "clear" },
  }

  for _, f in ipairs(files) do
    local rel = vim.fn.fnamemodify(f, ":~:.")
    local is_active = (M.active_env_file == f) and " [ACTIVE]" or ""
    table.insert(items, {
      display = rel .. is_active,
      path = f,
      action = "select",
    })
  end

  if #files == 0 then
    vim.ui.input({
      prompt = "No environment files detected. Enter path to .postman_environment.json: ",
      completion = "file",
    }, function(path)
      if not path or path == "" then
        return
      end
      local ok, err = M.load_env(path)
      if not ok then
        vim.notify("Error loading environment: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Env" })
      elseif callback then
        callback(M.active_env_name)
      end
    end)
    return
  end

  vim.ui.select(items, {
    prompt = "Postman Environment (" .. M.active_env_name .. "): ",
    format_item = function(item)
      return item.display
    end,
  }, function(choice)
    if not choice then
      return
    end
    if choice.action == "clear" then
      M.clear_env()
      vim.notify("Cleared active Postman environment", vim.log.levels.INFO, { title = "Postman Env" })
      if callback then
        callback("None")
      end
      return
    end

    local ok, err = M.load_env(choice.path)
    if not ok then
      vim.notify("Error loading environment: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Env" })
    elseif callback then
      callback(M.active_env_name)
    end
  end)
end

return M
