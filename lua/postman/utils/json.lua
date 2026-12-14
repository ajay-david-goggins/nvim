-- =============================================================================
-- lua/postman/utils/json.lua
-- Safe JSON Codec, Pure-Lua Iterative Pretty Formatter & JSONPath Extractor
-- (Level 1 -> utils/validate)
-- =============================================================================

local validate = require("postman.utils.validate")

local M = {}

M.DEFAULT_MAX_BYTES = 524288 -- 512 KB

--- Safely decode JSON string
---@param str any
---@return any|nil, string|nil
function M.decode(str)
  if type(str) ~= "string" or str == "" or str:match("^%s*$") then
    return nil, "Empty JSON content"
  end
  local ok, data = pcall(vim.json.decode, str)
  if not ok then
    return nil, "Invalid JSON: " .. tostring(data)
  end
  return data, nil
end

--- Safely encode Lua value to JSON string
---@param tbl any
---@return string|nil, string|nil
function M.encode(tbl)
  local ok, encoded = pcall(vim.json.encode, tbl)
  if not ok then
    return nil, "JSON encode error: " .. tostring(encoded)
  end
  return encoded, nil
end

--- Pure-Lua iterative JSON pretty-printer (no external python3/jq subprocess).
--- Preserves original object key order and exact numeric representations.
---@param str string|nil
---@param opts? { indent?: integer, max_bytes?: integer, validate?: boolean }
---@return string, boolean, string|nil
function M.pretty_format(str, opts)
  opts = opts or {}
  if type(str) ~= "string" or str == "" or str:match("^%s*$") then
    return str or "", false, "Empty JSON content"
  end

  local max_bytes = opts.max_bytes or M.DEFAULT_MAX_BYTES
  if #str > max_bytes then
    return str, false, string.format("Payload (%d bytes) exceeds max_bytes (%d)", #str, max_bytes)
  end

  if opts.validate ~= false then
    local ok, err = M.decode(str)
    if ok == nil and err then
      return str, false, err
    end
  end

  local indent_size = opts.indent or 2
  local indent_unit = string.rep(" ", indent_size)
  local indent_cache = { [0] = "" }
  local function get_indent(depth)
    local cached = indent_cache[depth]
    if not cached then
      cached = string.rep(indent_unit, depth)
      indent_cache[depth] = cached
    end
    return cached
  end

  local len = #str
  local out = {}
  local n = 0
  local depth = 0
  local i = 1

  while i <= len do
    local b = str:byte(i)

    -- Skip whitespace: space(32), tab(9), LF(10), CR(13)
    if b == 32 or b == 9 or b == 10 or b == 13 then
      i = i + 1
    elseif b == 34 then
      -- JSON string literal: scan to closing unescaped quote
      local j = i + 1
      while j <= len do
        local q_or_bs = str:find('[\\"]', j)
        if not q_or_bs then
          j = len
          break
        end
        if str:byte(q_or_bs) == 92 then
          -- Skip backslash and escaped character
          j = q_or_bs + 2
        else
          j = q_or_bs
          break
        end
      end
      n = n + 1
      out[n] = str:sub(i, j)
      i = j + 1
    elseif b == 123 or b == 91 then
      -- '{' (123) or '[' (91)
      local close_b = (b == 123) and 125 or 93
      local k = i + 1
      while k <= len do
        local kb = str:byte(k)
        if kb ~= 32 and kb ~= 9 and kb ~= 10 and kb ~= 13 then
          break
        end
        k = k + 1
      end
      if k <= len and str:byte(k) == close_b then
        n = n + 1
        out[n] = (b == 123) and "{}" or "[]"
        i = k + 1
      else
        depth = depth + 1
        n = n + 1
        out[n] = (b == 123) and ("{\n" .. get_indent(depth)) or ("[\n" .. get_indent(depth))
        i = i + 1
      end
    elseif b == 125 or b == 93 then
      -- '}' (125) or ']' (93)
      depth = math.max(0, depth - 1)
      n = n + 1
      out[n] = "\n" .. get_indent(depth) .. string.char(b)
      i = i + 1
    elseif b == 44 then
      -- ','
      n = n + 1
      out[n] = ",\n" .. get_indent(depth)
      i = i + 1
    elseif b == 58 then
      -- ':'
      n = n + 1
      out[n] = ": "
      i = i + 1
    else
      -- Number, true, false, null
      local j = i + 1
      while j <= len do
        local jb = str:byte(j)
        if jb == 32 or jb == 9 or jb == 10 or jb == 13 or jb == 44 or jb == 125 or jb == 93 then
          break
        end
        j = j + 1
      end
      n = n + 1
      out[n] = str:sub(i, j - 1)
      i = j
    end
  end

  return table.concat(out), true, nil
end

--- Parse a JSONPath / dot-bracket path into ordered tokens
--- Supports: "data.items[0].token", "$.data.token", "items[0]['x.y']"
---@param path string
---@return table[]|nil, string|nil
local function parse_path(path)
  local trimmed = vim.trim(path)
  if trimmed == "" then
    return nil, "Empty JSON path"
  end

  local i = 1
  local len = #trimmed
  if trimmed:sub(1, 1) == "$" then
    i = 2
    if trimmed:sub(2, 2) == "." then
      i = 3
    end
  end

  local tokens = {}
  while i <= len do
    local ch = trimmed:sub(i, i)
    if ch == "." then
      i = i + 1
    elseif ch == "[" then
      local close = trimmed:find("]", i + 1, true)
      if not close then
        return nil, "Unclosed '[' in JSON path: " .. path
      end
      local inner = vim.trim(trimmed:sub(i + 1, close - 1))
      local quoted = inner:match('^"(.*)"$') or inner:match("^'(.*)'$")
      if quoted then
        table.insert(tokens, { kind = "key", value = quoted })
      else
        local idx = tonumber(inner)
        if idx == nil or math.floor(idx) ~= idx then
          return nil, "Invalid bracket index '" .. inner .. "' in JSON path: " .. path
        end
        table.insert(tokens, { kind = "index", value = idx })
      end
      i = close + 1
    else
      local next_delim = trimmed:find("[%.%[]", i)
      local seg = next_delim and trimmed:sub(i, next_delim - 1) or trimmed:sub(i)
      if seg ~= "" then
        table.insert(tokens, { kind = "key", value = seg })
      end
      i = next_delim or (len + 1)
    end
  end

  return tokens, nil
end

--- Extract value at a dot/bracket JSONPath from a decoded Lua value or JSON string.
--- Uses standard JSONPath 0-based array indexing by default (`items[0]` -> first element).
--- Pass `opts = { one_based = true }` for 1-based Lua indexing.
---@param tbl_or_json any
---@param path string
---@param opts? { one_based?: boolean }
---@return any, string|nil
function M.extract_path(tbl_or_json, path, opts)
  opts = opts or {}
  if type(path) ~= "string" or path == "" then
    return nil, "Empty JSON path"
  end

  local root = tbl_or_json
  if type(tbl_or_json) == "string" then
    local decoded, err = M.decode(tbl_or_json)
    if err then
      return nil, err
    end
    root = decoded
  end

  local tokens, perr = parse_path(path)
  if not tokens then
    return nil, perr
  end

  local current = root
  for _, tok in ipairs(tokens) do
    if type(current) ~= "table" then
      return nil, "Path not found: " .. path
    end

    if tok.kind == "index" then
      local idx = tok.value
      if vim.islist(current) then
        local lua_idx
        if opts.one_based then
          lua_idx = idx
        else
          lua_idx = idx >= 0 and (idx + 1) or (#current + idx + 1)
        end
        current = current[lua_idx]
      else
        -- Object with numeric string key fallback
        current = current[tostring(idx)]
      end
    else
      local key = tok.value
      if current[key] ~= nil then
        current = current[key]
      else
        local num = tonumber(key)
        if num and vim.islist(current) then
          local lua_idx = opts.one_based and num or (num >= 0 and (num + 1) or (#current + num + 1))
          current = current[lua_idx]
        else
          current = nil
        end
      end
    end

    if current == nil then
      return nil, "Path not found: " .. path
    end
  end

  -- Keep validate reference meaningful for explicit DAG usage if called on identifiers
  if type(validate) ~= "table" then
    return nil, "Validation module unavailable"
  end

  return current, nil
end

return M
