-- =============================================================================
-- lua/posting/core/environments.lua
-- .env file discovery, dotenv parsing, and layered environment resolution
-- =============================================================================

local variables = require("posting.core.variables")

local M = {}

---@class PostingResolvedVar
---@field value string
---@field source string
---@field secret boolean

--- Discover `.env` and `*.env` / `.env.*` files inside `dir`.
---@param dir string
---@return string[]
function M.discover_env_files(dir)
  if type(dir) ~= "string" or dir == "" or vim.fn.isdirectory(dir) ~= 1 then
    return {}
  end

  local handle = vim.uv.fs_scandir(dir)
  if not handle then
    return {}
  end

  local files = {}
  while true do
    local name, ftype = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local full = vim.fs.joinpath(dir, name)
    if not ftype then
      local st = vim.uv.fs_stat(full)
      ftype = st and st.type or nil
    end
    if ftype == "file" then
      if name == ".env" or name:match("%.env$") or name:match("^%.env%.") or name:match("%.postman_environment%.json$") then
        table.insert(files, full)
      end
    end
  end

  table.sort(files, function(a, b)
    local ba = vim.fs.basename(a)
    local bb = vim.fs.basename(b)
    if ba == ".env" then
      return true
    end
    if bb == ".env" then
      return false
    end
    return ba:lower() < bb:lower()
  end)

  return files
end

--- Parse a dotenv file into a key-value map.
---@param path string
---@return table<string, string>
function M.load_env_file(path)
  local vars = {}
  if type(path) ~= "string" or path == "" then
    return vars
  end

  local f = io.open(path, "r")
  if not f then
    return vars
  end
  local content = f:read("*a") or ""
  f:close()

  if path:match("%.postman_environment%.json$") then
    local ok_dec, data = pcall(vim.json.decode, content)
    if ok_dec and type(data) == "table" and type(data.values) == "table" then
      for _, entry in ipairs(data.values) do
        if type(entry) == "table" and entry.enabled ~= false and entry.key and entry.key ~= "" then
          vars[tostring(entry.key)] = tostring(entry.value or "")
        end
      end
    end
    return vars
  end

  content = content:gsub("\r\n", "\n"):gsub("\r", "\n")
  for raw_line in (content .. "\n"):gmatch("([^\n]*)\n") do
    local line = vim.trim(raw_line)
    if line ~= "" and not line:match("^#") then
      -- Strip optional `export ` prefix
      line = line:gsub("^export%s+", "")
      local eq = line:find("=", 1, true)
      if eq then
        local key = vim.trim(line:sub(1, eq - 1))
        local raw_val = vim.trim(line:sub(eq + 1))
        if key ~= "" then
          local val = raw_val
          local first = raw_val:sub(1, 1)
          if first == '"' then
            -- Find unescaped closing double quote
            local i = 2
            local buf = {}
            while i <= #raw_val do
              local ch = raw_val:sub(i, i)
              if ch == "\\" and i < #raw_val then
                local nxt = raw_val:sub(i + 1, i + 1)
                if nxt == "n" then
                  table.insert(buf, "\n")
                elseif nxt == "r" then
                  table.insert(buf, "\r")
                elseif nxt == "t" then
                  table.insert(buf, "\t")
                else
                  table.insert(buf, nxt)
                end
                i = i + 2
              elseif ch == '"' then
                break
              else
                table.insert(buf, ch)
                i = i + 1
              end
            end
            val = table.concat(buf)
          elseif first == "'" then
            local close_sq = raw_val:find("'", 2, true)
            if close_sq then
              val = raw_val:sub(2, close_sq - 1)
            else
              val = raw_val:sub(2)
            end
          else
            -- Unquoted: strip inline comment preceded by whitespace
            local hash_pos = raw_val:find("%s+#")
            if hash_pos then
              val = vim.trim(raw_val:sub(1, hash_pos - 1))
            end
          end
          vars[key] = val
        end
      end
    end
  end

  return vars
end

--- Find the env file path matching `active_env_name` in `dir`
---@param dir string
---@param active_env_name string
---@return string|nil
local function find_active_env_file(dir, active_env_name)
  if type(active_env_name) ~= "string" or active_env_name == "" or active_env_name == "default" then
    return nil
  end
  local candidates = {
    vim.fs.joinpath(dir, active_env_name),
    vim.fs.joinpath(dir, active_env_name .. ".env"),
    vim.fs.joinpath(dir, ".env." .. active_env_name),
  }
  for _, c in ipairs(candidates) do
    local st = vim.uv.fs_stat(c)
    if st and st.type == "file" then
      return c
    end
  end
  return nil
end

--- Resolve variables from host env, `.env`, active env file, and session overrides.
--- Precedence (lowest to highest): host -> .env -> active_env -> session_vars.
---@param dir string|nil
---@param active_env_name string|nil
---@param session_vars? table<string, string>
---@param use_host_env? boolean
---@return table<string, PostingResolvedVar>
function M.resolve_all(dir, active_env_name, session_vars, use_host_env)
  local resolved = {}

  local function merge(tbl, source_name)
    if type(tbl) ~= "table" then
      return
    end
    for k, v in pairs(tbl) do
      if type(k) == "string" and k ~= "" and v ~= nil then
        resolved[k] = {
          value = tostring(v),
          source = source_name,
          secret = variables.is_secret_name(k),
        }
      end
    end
  end

  -- 1. Host environment (lowest priority)
  if use_host_env then
    local host_env = (vim.uv and vim.uv.os_environ and vim.uv.os_environ()) or vim.fn.environ()
    merge(host_env, "host")
  end

  -- 2. Base .env file
  if type(dir) == "string" and dir ~= "" then
    local base_env_path = vim.fs.joinpath(dir, ".env")
    local st = vim.uv.fs_stat(base_env_path)
    if st and st.type == "file" then
      merge(M.load_env_file(base_env_path), ".env")
    end

    -- 3. Active named environment file
    local active_path = find_active_env_file(dir, active_env_name or "")
    if active_path then
      merge(M.load_env_file(active_path), vim.fs.basename(active_path))
    end
  end

  -- 4. Session variables (highest priority)
  merge(session_vars, "session")

  return resolved
end

--- Flatten a resolved variable map into `{ [name] = value }`.
---@param resolved table<string, PostingResolvedVar>|nil
---@return table<string, string>
function M.flat_map(resolved)
  local out = {}
  if type(resolved) ~= "table" then
    return out
  end
  for k, entry in pairs(resolved) do
    if type(entry) == "table" and entry.value ~= nil then
      out[k] = tostring(entry.value)
    end
  end
  return out
end

return M
