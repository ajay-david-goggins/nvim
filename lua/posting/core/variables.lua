-- =============================================================================
-- lua/posting/core/variables.lua
-- Variable substitution, path parameter extraction, and secret name detection
-- =============================================================================

local M = {}

local SECRET_EXACT = {
  ["password"] = true,
  ["passwd"] = true,
  ["secret"] = true,
  ["token"] = true,
  ["access_token"] = true,
  ["access-token"] = true,
  ["refresh_token"] = true,
  ["refresh-token"] = true,
  ["id_token"] = true,
  ["id-token"] = true,
  ["auth_token"] = true,
  ["auth-token"] = true,
  ["session_token"] = true,
  ["session-token"] = true,
  ["api_key"] = true,
  ["api-key"] = true,
  ["apikey"] = true,
  ["client_secret"] = true,
  ["client-secret"] = true,
  ["private_key"] = true,
  ["private-key"] = true,
  ["signing_key"] = true,
  ["signing-key"] = true,
  ["bearer"] = true,
  ["authorization"] = true,
  ["cookie"] = true,
  ["jwt"] = true,
  ["credentials"] = true,
  ["credential"] = true,
}

local SECRET_SUBSTRINGS = {
  "password",
  "passwd",
  "secret",
  "token",
  "apikey",
  "api_key",
  "api-key",
  "private_key",
  "private-key",
  "signing_key",
  "signing-key",
  "authorization",
  "credential",
  "cookie",
}

local uuid_seeded = false

--- Generate a random UUID v4 string
---@return string
local function generate_uuid()
  if vim.uv and type(vim.uv.random) == "function" then
    local ok, bytes = pcall(vim.uv.random, 16)
    if ok and type(bytes) == "string" and #bytes == 16 then
      local b = { bytes:byte(1, 16) }
      b[7] = bit.bor(bit.band(b[7], 0x0f), 0x40)
      b[9] = bit.bor(bit.band(b[9], 0x3f), 0x80)
      return string.format(
        "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
        b[1], b[2], b[3], b[4],
        b[5], b[6],
        b[7], b[8],
        b[9], b[10],
        b[11], b[12], b[13], b[14], b[15], b[16]
      )
    end
  end

  if not uuid_seeded then
    math.randomseed(os.time() + (vim.uv and vim.uv.hrtime and (vim.uv.hrtime() % 1000000) or 0))
    uuid_seeded = true
  end

  local template = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
  return (template:gsub("[xy]", function(c)
    local v = (c == "x") and math.random(0, 0xf) or math.random(8, 0xb)
    return string.format("%x", v)
  end))
end

--- Extract path parameter names (`:param` and `{param}`) from a URL without duplicating `${VAR}`.
---@param url string|nil
---@return string[]
function M.extract_path_params(url)
  if type(url) ~= "string" or url == "" then
    return {}
  end

  -- Strip query string and fragment before scanning path
  local path_only = url:match("^([^%?#]*)") or url
  -- Remove ${...} environment/variable placeholders so {VAR} inside ${VAR} is not matched
  local cleaned = path_only:gsub("%${[^}]*}", "")

  -- Strip scheme://authority if present so :port is not scanned as a path param
  local scheme_end = cleaned:find("://", 1, true)
  local scan_str = cleaned
  if scheme_end then
    local slash_after_auth = cleaned:find("/", scheme_end + 3, true)
    if slash_after_auth then
      scan_str = cleaned:sub(slash_after_auth)
    else
      -- Still scan authority only for {param} in case base host is templated, but not :port
      scan_str = cleaned:sub(scheme_end + 3)
    end
  end

  local seen = {}
  local result = {}

  local function add_param(name)
    if type(name) == "string" and name ~= "" and not seen[name] then
      seen[name] = true
      table.insert(result, name)
    end
  end

  -- Scan left-to-right so order of appearance is preserved
  local pos = 1
  local len = #scan_str
  while pos <= len do
    local brace_s, brace_e, brace_name = scan_str:find("{([%a_][%w_%-]*)}", pos)
    local colon_s, colon_e, colon_name = scan_str:find(":([%a_][%w_]*)", pos)

    -- Ensure :param is preceded by '/' or start of string (not e.g. user:pass or host:port)
    while colon_s do
      local prev = colon_s > 1 and scan_str:sub(colon_s - 1, colon_s - 1) or "/"
      if prev == "/" then
        break
      end
      colon_s, colon_e, colon_name = scan_str:find(":([%a_][%w_]*)", colon_e + 1)
    end

    if brace_s and (not colon_s or brace_s < colon_s) then
      add_param(brace_name)
      pos = brace_e + 1
    elseif colon_s then
      add_param(colon_name)
      pos = colon_e + 1
    else
      break
    end
  end

  return result
end

--- Substitute `${VAR}`, `$VAR`, `${$uuid}`, and `${$timestamp}` in text using vars_map.
--- Performs a single-pass scan so substituted values are not recursively re-expanded.
---@param text string|nil
---@param vars_map? table<string, string>
---@return string
function M.substitute(text, vars_map)
  if type(text) ~= "string" or text == "" then
    return text or ""
  end
  vars_map = type(vars_map) == "table" and vars_map or {}

  local out = {}
  local pos = 1
  local len = #text

  while pos <= len do
    local dollar = text:find("$", pos, true)
    if not dollar then
      table.insert(out, text:sub(pos))
      break
    end

    -- Handle escaped \$
    if dollar > 1 and text:sub(dollar - 1, dollar - 1) == "\\" then
      table.insert(out, text:sub(pos, dollar - 2))
      table.insert(out, "$")
      pos = dollar + 1
    elseif text:sub(dollar + 1, dollar + 1) == "{" then
      local close_brace = text:find("}", dollar + 2, true)
      if close_brace then
        table.insert(out, text:sub(pos, dollar - 1))
        local inner = text:sub(dollar + 2, close_brace - 1)
        if inner == "$uuid" then
          table.insert(out, generate_uuid())
        elseif inner == "$timestamp" then
          table.insert(out, tostring(os.time()))
        elseif vars_map[inner] ~= nil then
          table.insert(out, tostring(vars_map[inner]))
        else
          table.insert(out, text:sub(dollar, close_brace))
        end
        pos = close_brace + 1
      else
        table.insert(out, text:sub(pos, dollar))
        pos = dollar + 1
      end
    else
      local var_name = text:match("^([%a_][%w_]*)", dollar + 1)
      if var_name then
        table.insert(out, text:sub(pos, dollar - 1))
        if vars_map[var_name] ~= nil then
          table.insert(out, tostring(vars_map[var_name]))
        else
          table.insert(out, "$" .. var_name)
        end
        pos = dollar + 1 + #var_name
      else
        table.insert(out, text:sub(pos, dollar))
        pos = dollar + 1
      end
    end
  end

  return table.concat(out)
end

--- Return true if a variable/key name likely holds a secret value.
---@param name any
---@return boolean
function M.is_secret_name(name)
  if type(name) ~= "string" or name == "" then
    return false
  end
  local lower = name:lower()
  if SECRET_EXACT[lower] then
    return true
  end
  for _, sub in ipairs(SECRET_SUBSTRINGS) do
    if lower:find(sub, 1, true) then
      return true
    end
  end
  return false
end

return M
