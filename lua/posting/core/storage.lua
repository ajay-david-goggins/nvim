-- =============================================================================
-- lua/posting/core/storage.lua
-- .posting.yaml parser, serializer, and file persistence
-- =============================================================================

local state = require("posting.state")

local M = {}

--- Strip trailing inline comment outside single/double quotes
---@param s string
---@return string
local function strip_inline_comment(s)
  local in_single = false
  local in_double = false
  local i = 1
  local len = #s
  while i <= len do
    local ch = s:sub(i, i)
    if ch == "\\" and in_double then
      i = i + 2
    elseif ch == "'" and not in_double then
      if in_single and s:sub(i + 1, i + 1) == "'" then
        i = i + 2
      else
        in_single = not in_single
        i = i + 1
      end
    elseif ch == '"' and not in_single then
      in_double = not in_double
      i = i + 1
    elseif ch == "#" and not in_single and not in_double then
      if i == 1 or s:sub(i - 1, i - 1):match("%s") then
        return vim.trim(s:sub(1, i - 1))
      end
      i = i + 1
    else
      i = i + 1
    end
  end
  return vim.trim(s)
end

--- Parse a YAML scalar string into a Lua value
---@param raw string
---@return any
local function parse_scalar(raw)
  local s = strip_inline_comment(raw)
  if s == "" or s == "null" or s == "~" then
    return nil
  end
  if s == "true" or s == "True" or s == "TRUE" then
    return true
  end
  if s == "false" or s == "False" or s == "FALSE" then
    return false
  end
  if s == "[]" then
    return {}
  end
  if s == "{}" then
    return {}
  end

  -- Double-quoted string
  if s:sub(1, 1) == '"' and s:sub(-1) == '"' and #s >= 2 then
    local inner = s:sub(2, -2)
    inner = inner:gsub('\\(.)', function(esc)
      if esc == "n" then
        return "\n"
      elseif esc == "r" then
        return "\r"
      elseif esc == "t" then
        return "\t"
      elseif esc == '"' then
        return '"'
      elseif esc == "\\" then
        return "\\"
      elseif esc == "/" then
        return "/"
      end
      return "\\" .. esc
    end)
    return inner
  end

  -- Single-quoted string
  if s:sub(1, 1) == "'" and s:sub(-1) == "'" and #s >= 2 then
    local inner = s:sub(2, -2)
    return (inner:gsub("''", "'"))
  end

  -- Number
  if s:match("^%-?%d+$") or s:match("^%-?%d+%.%d+$") then
    local num = tonumber(s)
    if num ~= nil then
      return num
    end
  end

  return s
end

--- Split `key: value` on a YAML line, respecting quoted keys
---@param content string
---@return string|nil, string|nil
local function split_key_value(content)
  local in_single = false
  local in_double = false
  local i = 1
  local len = #content
  while i <= len do
    local ch = content:sub(i, i)
    if ch == "\\" and in_double then
      i = i + 2
    elseif ch == "'" and not in_double then
      in_single = not in_single
      i = i + 1
    elseif ch == '"' and not in_single then
      in_double = not in_double
      i = i + 1
    elseif ch == ":" and not in_single and not in_double then
      local next_ch = content:sub(i + 1, i + 1)
      if next_ch == "" or next_ch:match("%s") then
        local k = vim.trim(content:sub(1, i - 1))
        if (k:sub(1, 1) == '"' and k:sub(-1) == '"') or (k:sub(1, 1) == "'" and k:sub(-1) == "'") then
          k = k:sub(2, -2)
        end
        local v = vim.trim(content:sub(i + 1))
        return k, v
      end
      i = i + 1
    else
      i = i + 1
    end
  end
  return nil, nil
end

--- Tokenize lines into { indent, text, raw } ignoring comments/blank lines unless inside block scalar
---@param text string
---@return table[]
local function preprocess_lines(text)
  local lines = {}
  local normalized = text:gsub("\r\n", "\n"):gsub("\r", "\n")
  for line in (normalized .. "\n"):gmatch("([^\n]*)\n") do
    local indent_str, rest = line:match("^( *)(.*)$")
    table.insert(lines, {
      indent = #indent_str,
      rest = rest,
      raw = line,
    })
  end
  return lines
end

--- Find next non-empty, non-comment line index starting at idx
---@param lines table[]
---@param idx integer
---@return integer|nil
local function next_meaningful_line(lines, idx)
  local i = idx
  while i <= #lines do
    local t = vim.trim(lines[i].rest)
    if t ~= "" and not t:match("^#") then
      return i
    end
    i = i + 1
  end
  return nil
end

--- Parse a YAML block scalar (| or > with optional chomping indicator)
---@param lines table[]
---@param start_idx integer
---@param parent_indent integer
---@param style string
---@return string, integer
local function parse_block_scalar(lines, start_idx, parent_indent, style)
  local indicator = style:sub(1, 1) -- "|" or ">"
  local chomp = style:sub(2, 2) -- "-", "+", or ""
  local block_lines = {}
  local block_indent = nil
  local i = start_idx

  while i <= #lines do
    local entry = lines[i]
    local is_blank = vim.trim(entry.raw) == ""
    if not is_blank then
      if entry.indent <= parent_indent then
        break
      end
      if not block_indent then
        block_indent = entry.indent
      end
      table.insert(block_lines, entry.raw:sub(block_indent + 1))
    else
      table.insert(block_lines, "")
    end
    i = i + 1
  end

  -- Trim trailing blank lines unless '+' chomping
  if chomp ~= "+" then
    while #block_lines > 0 and block_lines[#block_lines] == "" do
      table.remove(block_lines)
    end
  end

  local result
  if indicator == ">" then
    result = table.concat(block_lines, " ")
  else
    result = table.concat(block_lines, "\n")
  end

  if chomp == "" and result ~= "" then
    result = result .. "\n"
  end

  return result, i
end

local parse_node

--- Parse a YAML sequence starting at idx with expected indentation
---@param lines table[]
---@param start_idx integer
---@param seq_indent integer
---@return table, integer
local function parse_sequence(lines, start_idx, seq_indent)
  local arr = {}
  local i = start_idx

  while i <= #lines do
    local ni = next_meaningful_line(lines, i)
    if not ni then
      i = #lines + 1
      break
    end
    local entry = lines[ni]
    if entry.indent < seq_indent then
      i = ni
      break
    end
    if entry.indent > seq_indent then
      break
    end

    local rest = entry.rest
    if not rest:match("^%-") then
      i = ni
      break
    end

    local after_dash = rest:match("^%-%s*(.*)$") or ""
    if after_dash == "" then
      local child_idx = next_meaningful_line(lines, ni + 1)
      if child_idx and lines[child_idx].indent > seq_indent then
        local val, next_i = parse_node(lines, child_idx, lines[child_idx].indent)
        table.insert(arr, val)
        i = next_i
      else
        table.insert(arr, nil)
        i = ni + 1
      end
    else
      local k, v = split_key_value(after_dash)
      if k then
        -- Inline map item inside sequence: `- name: foo`
        local item_map = {}
        local item_indent = seq_indent + 2
        local val_trimmed = strip_inline_comment(v or "")
        if val_trimmed:match("^[|>][%-+]?$") then
          local block_val, next_i = parse_block_scalar(lines, ni + 1, seq_indent, val_trimmed)
          item_map[k] = block_val
          i = next_i
        elseif val_trimmed == "" then
          local child_idx = next_meaningful_line(lines, ni + 1)
          if child_idx and lines[child_idx].indent > item_indent then
            local child_val, next_i = parse_node(lines, child_idx, lines[child_idx].indent)
            item_map[k] = child_val
            i = next_i
          else
            item_map[k] = nil
            i = ni + 1
          end
        else
          item_map[k] = parse_scalar(v)
          i = ni + 1
        end

        -- Read remaining keys belonging to this sequence map item
        while i <= #lines do
          local mi = next_meaningful_line(lines, i)
          if not mi then
            i = #lines + 1
            break
          end
          local mentry = lines[mi]
          if mentry.indent < item_indent or (mentry.indent == seq_indent and mentry.rest:match("^%-")) then
            i = mi
            break
          end
          local mk, mv = split_key_value(mentry.rest)
          if mk then
            local mv_trimmed = strip_inline_comment(mv or "")
            if mv_trimmed:match("^[|>][%-+]?$") then
              local bval, next_i = parse_block_scalar(lines, mi + 1, mentry.indent, mv_trimmed)
              item_map[mk] = bval
              i = next_i
            elseif mv_trimmed == "" then
              local cidx = next_meaningful_line(lines, mi + 1)
              if cidx and lines[cidx].indent > mentry.indent then
                local cval, next_i = parse_node(lines, cidx, lines[cidx].indent)
                item_map[mk] = cval
                i = next_i
              else
                item_map[mk] = nil
                i = mi + 1
              end
            else
              item_map[mk] = parse_scalar(mv)
              i = mi + 1
            end
          else
            i = mi + 1
          end
        end

        table.insert(arr, item_map)
      else
        table.insert(arr, parse_scalar(after_dash))
        i = ni + 1
      end
    end
  end

  return arr, i
end

--- Parse a YAML mapping starting at idx with expected indentation
---@param lines table[]
---@param start_idx integer
---@param map_indent integer
---@return table, integer
local function parse_mapping(lines, start_idx, map_indent)
  local tbl = {}
  local i = start_idx

  while i <= #lines do
    local ni = next_meaningful_line(lines, i)
    if not ni then
      i = #lines + 1
      break
    end
    local entry = lines[ni]
    if entry.indent < map_indent then
      i = ni
      break
    end
    if entry.indent > map_indent then
      break
    end
    if entry.rest:match("^%-") then
      i = ni
      break
    end

    local k, v = split_key_value(entry.rest)
    if not k then
      i = ni + 1
    else
      local v_trimmed = strip_inline_comment(v or "")
      if v_trimmed:match("^[|>][%-+]?$") then
        local bval, next_i = parse_block_scalar(lines, ni + 1, map_indent, v_trimmed)
        tbl[k] = bval
        i = next_i
      elseif v_trimmed == "" then
        local child_idx = next_meaningful_line(lines, ni + 1)
        if child_idx and (lines[child_idx].indent > map_indent or (lines[child_idx].indent == map_indent and lines[child_idx].rest:match("^%-"))) then
          local cval, next_i = parse_node(lines, child_idx, lines[child_idx].indent)
          tbl[k] = cval
          i = next_i
        else
          tbl[k] = nil
          i = ni + 1
        end
      else
        tbl[k] = parse_scalar(v)
        i = ni + 1
      end
    end
  end

  return tbl, i
end

parse_node = function(lines, start_idx, indent)
  local entry = lines[start_idx]
  if entry.rest:match("^%-") then
    return parse_sequence(lines, start_idx, indent)
  end
  return parse_mapping(lines, start_idx, indent)
end

--- Parse `.posting.yaml` text into a Lua table.
---@param text string
---@return table|nil, string|nil
function M.parse_posting_yaml(text)
  if type(text) ~= "string" then
    return nil, "Invalid YAML input: expected string"
  end

  local lines = preprocess_lines(text)
  local first_idx = next_meaningful_line(lines, 1)
  if not first_idx then
    return {}, nil
  end

  -- Skip leading YAML document marker `---`
  if vim.trim(lines[first_idx].rest) == "---" then
    first_idx = next_meaningful_line(lines, first_idx + 1)
    if not first_idx then
      return {}, nil
    end
  end

  local ok, result = pcall(function()
    local node = parse_node(lines, first_idx, lines[first_idx].indent)
    return node
  end)

  if not ok then
    return nil, "Failed to parse YAML: " .. tostring(result)
  end
  if type(result) ~= "table" then
    return nil, "Root YAML value must be a mapping"
  end
  return result, nil
end

--- Quote a string for YAML output if needed
---@param s string
---@return string
local function yaml_scalar(v)
  if v == nil then
    return "null"
  end
  if type(v) == "boolean" then
    return v and "true" or "false"
  end
  if type(v) == "number" then
    return tostring(v)
  end
  local s = tostring(v)
  if s == "" then
    return '""'
  end
  if
    s == "true"
    or s == "false"
    or s == "null"
    or s == "~"
    or s:match("^%-?%d+%.?%d*$")
    or s:match("^[:#%-%?%*&!|>%@`%{%}%[%],]")
    or s:match("[%s]:")
    or s:match(":%s")
    or s:match(":$")
    or s:match("['\"\\#\n\r\t]")
    or s:match("^%s")
    or s:match("%s$")
  then
    local escaped = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
    return '"' .. escaped .. '"'
  end
  return s
end

--- Append a potentially multiline string as a YAML block scalar (`|`) or inline scalar
---@param out string[]
---@param indent string
---@param key string
---@param value string|nil
local function emit_multiline_or_scalar(out, indent, key, value)
  local s = tostring(value or "")
  if s:find("\n", 1, true) then
    local chomp = s:sub(-1) == "\n" and "|" or "|-"
    table.insert(out, string.format("%s%s: %s", indent, key, chomp))
    local stripped = chomp == "|" and s:sub(1, -2) or s
    for line in (stripped .. "\n"):gmatch("([^\n]*)\n") do
      table.insert(out, indent .. "  " .. line)
    end
  else
    table.insert(out, string.format("%s%s: %s", indent, key, yaml_scalar(s)))
  end
end

--- Emit a list of `{ name, value, enabled? }` rows
---@param out string[]
---@param key string
---@param rows table[]|nil
---@param include_enabled boolean
local function emit_kv_list(out, key, rows, include_enabled)
  if type(rows) ~= "table" or #rows == 0 then
    table.insert(out, key .. ": []")
    return
  end
  table.insert(out, key .. ":")
  for _, row in ipairs(rows) do
    if type(row) == "table" then
      table.insert(out, "  - name: " .. yaml_scalar(row.name or ""))
      table.insert(out, "    value: " .. yaml_scalar(row.value or ""))
      if include_enabled then
        table.insert(out, "    enabled: " .. yaml_scalar(row.enabled ~= false))
      end
    end
  end
end

--- Serialize a Posting request table into `.posting.yaml` format.
---@param req table
---@return string
function M.serialize_posting_yaml(req)
  req = type(req) == "table" and req or {}
  local out = {}

  table.insert(out, "name: " .. yaml_scalar(req.name or "Untitled"))
  if req.description and req.description ~= "" then
    emit_multiline_or_scalar(out, "", "description", req.description)
  else
    table.insert(out, 'description: ""')
  end
  table.insert(out, "method: " .. yaml_scalar(tostring(req.method or "GET"):upper()))
  table.insert(out, "url: " .. yaml_scalar(req.url or ""))

  emit_kv_list(out, "headers", req.headers, true)
  emit_kv_list(out, "params", req.params, true)
  emit_kv_list(out, "path_params", req.path_params, false)

  local body = type(req.body) == "table" and req.body or {}
  table.insert(out, "body:")
  table.insert(out, "  mode: " .. yaml_scalar(body.mode or "none"))
  table.insert(out, "  content_type: " .. yaml_scalar(body.content_type or "application/json"))
  if body.raw and body.raw ~= "" then
    emit_multiline_or_scalar(out, "  ", "raw", body.raw)
  else
    table.insert(out, '  raw: ""')
  end
  if type(body.form) == "table" and #body.form > 0 then
    table.insert(out, "  form:")
    for _, row in ipairs(body.form) do
      if type(row) == "table" then
        table.insert(out, "    - name: " .. yaml_scalar(row.name or ""))
        table.insert(out, "      value: " .. yaml_scalar(row.value or ""))
        table.insert(out, "      enabled: " .. yaml_scalar(row.enabled ~= false))
      end
    end
  else
    table.insert(out, "  form: []")
  end

  local auth = type(req.auth) == "table" and req.auth or {}
  local bearer = type(auth.bearer) == "table" and auth.bearer or {}
  local basic = type(auth.basic) == "table" and auth.basic or {}
  local custom = type(auth.custom) == "table" and auth.custom or {}
  table.insert(out, "auth:")
  table.insert(out, "  type: " .. yaml_scalar(auth.type or "none"))
  table.insert(out, "  bearer:")
  table.insert(out, "    token: " .. yaml_scalar(bearer.token or ""))
  table.insert(out, "  basic:")
  table.insert(out, "    username: " .. yaml_scalar(basic.username or ""))
  table.insert(out, "    password: " .. yaml_scalar(basic.password or ""))
  table.insert(out, "  custom:")
  table.insert(out, "    header: " .. yaml_scalar(custom.header or "X-API-Key"))
  table.insert(out, "    value: " .. yaml_scalar(custom.value or ""))

  local options = type(req.options) == "table" and req.options or {}
  table.insert(out, "options:")
  table.insert(out, "  follow_redirects: " .. yaml_scalar(options.follow_redirects ~= false))
  table.insert(out, "  verify_ssl: " .. yaml_scalar(options.verify_ssl ~= false))
  table.insert(out, "  substitute_variables: " .. yaml_scalar(options.substitute_variables ~= false))
  table.insert(out, "  timeout: " .. yaml_scalar(tonumber(options.timeout) or 30))
  table.insert(out, "  proxy: " .. yaml_scalar(options.proxy or ""))

  return table.concat(out, "\n") .. "\n"
end

--- Normalize a parsed YAML table into a full Posting request object
---@param parsed table
---@param path? string
---@return table
local function normalize_request(parsed, path)
  local fallback_name = "Untitled"
  if type(path) == "string" and path ~= "" then
    local base = vim.fs.basename(path)
    fallback_name = base:gsub("%.posting%.yaml$", "")
  end

  local overrides = {
    name = type(parsed.name) == "string" and parsed.name ~= "" and parsed.name or fallback_name,
    file_path = path,
    dirty = false,
    method = type(parsed.method) == "string" and parsed.method:upper() or "GET",
    url = type(parsed.url) == "string" and parsed.url or "",
    description = type(parsed.description) == "string" and parsed.description or "",
    headers = type(parsed.headers) == "table" and parsed.headers or {},
    params = type(parsed.params) == "table" and parsed.params or {},
    path_params = type(parsed.path_params) == "table" and parsed.path_params or {},
    body = type(parsed.body) == "table" and parsed.body or nil,
    auth = type(parsed.auth) == "table" and parsed.auth or nil,
    options = type(parsed.options) == "table" and parsed.options or nil,
  }

  return state.new_request(overrides)
end

--- Load a `.posting.yaml` file into a normalized Posting request table.
---@param path string
---@return table|nil, string|nil
function M.load_request_file(path)
  if type(path) ~= "string" or path == "" then
    return nil, "Invalid file path"
  end

  local f, err = io.open(path, "r")
  if not f then
    return nil, "Failed to open file: " .. tostring(err)
  end
  local content = f:read("*a")
  f:close()

  local parsed, perr = M.parse_posting_yaml(content or "")
  if not parsed then
    return nil, perr
  end

  return normalize_request(parsed, path), nil
end

--- Save a Posting request table to disk as `.posting.yaml`.
---@param req table
---@param path? string
---@return boolean, string
function M.save_request_file(req, path)
  if type(req) ~= "table" then
    return false, "Invalid request table"
  end

  local target = (type(path) == "string" and path ~= "") and path or req.file_path
  if type(target) ~= "string" or target == "" then
    return false, "No file path specified"
  end

  local parent = vim.fs.dirname(target)
  if parent and parent ~= "" then
    vim.fn.mkdir(parent, "p")
  end

  local yaml_str = M.serialize_posting_yaml(req)
  local f, err = io.open(target, "w")
  if not f then
    return false, "Failed to write file: " .. tostring(err)
  end
  local ok_w, werr = f:write(yaml_str)
  f:close()
  if not ok_w then
    return false, "Failed to write file: " .. tostring(werr)
  end

  req.file_path = target
  req.dirty = false
  return true, target
end

return M
