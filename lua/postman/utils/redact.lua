-- =============================================================================
-- lua/postman/utils/redact.lua
-- Secret Detection, Masking & Log/History Redaction (Level 1 -> config)
-- =============================================================================

local config = require("postman.config")

local M = {}

M.REDACTED = "[REDACTED]"
M.MASK = "••••••"
M.MIN_SECRET_LENGTH = 6

local SENSITIVE_EXACT = {
  ["authorization"] = true,
  ["proxy-authorization"] = true,
  ["cookie"] = true,
  ["set-cookie"] = true,
  ["x-api-key"] = true,
  ["x-auth-token"] = true,
  ["x-access-token"] = true,
  ["x-refresh-token"] = true,
  ["x-csrf-token"] = true,
  ["x-xsrf-token"] = true,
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
  ["bearer"] = true,
}

local SENSITIVE_SUBSTRINGS = {
  "password",
  "passwd",
  "secret",
  "token",
  "apikey",
  "api_key",
  "api-key",
  "private_key",
  "private-key",
  "authorization",
  "cookie",
}

---@param key any
---@return boolean
function M.is_sensitive_key(key)
  if type(key) ~= "string" or key == "" then
    return false
  end
  local lower = key:lower()
  if SENSITIVE_EXACT[lower] then
    return true
  end
  for _, sub in ipairs(SENSITIVE_SUBSTRINGS) do
    if lower:find(sub, 1, true) then
      return true
    end
  end
  return false
end

---@param key string
---@return boolean
local function is_sensitive_query_key(key)
  if M.is_sensitive_key(key) then
    return true
  end
  local lower = key:lower()
  return lower == "auth" or lower == "code"
end

---@param byte integer|nil
---@return boolean
local function is_ident_byte(byte)
  if not byte then
    return false
  end
  return (byte >= 48 and byte <= 57) -- 0-9
    or (byte >= 65 and byte <= 90) -- A-Z
    or (byte >= 97 and byte <= 122) -- a-z
    or byte == 95 -- _
end

---@param str string
---@return string
local function percent_decode(str)
  return (str:gsub("+", " "):gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

---@param str string
---@return string
local function redact_auth_schemes(str)
  if type(str) ~= "string" or str == "" then
    return str
  end
  local lower = str:lower()
  if not lower:find("bearer", 1, true) and not lower:find("basic", 1, true) then
    return str
  end

  local out = {}
  local pos = 1
  local len = #str

  while pos <= len do
    local s_idx, e_idx, scheme, ws, tok = str:find("([Bb][Ee][Aa][Rr][Ee][Rr])([ \t]+)([^%s\"'`<>%,;%)%}%]%[\\]+)", pos)
    local b_s, b_e, b_scheme, b_ws, b_tok = str:find("([Bb][Aa][Ss][Ii][Cc])([ \t]+)([A-Za-z0-9%+/=_%-%.:~]+)", pos)
    if b_s and (not s_idx or b_s < s_idx) then
      s_idx, e_idx, scheme, ws, tok = b_s, b_e, b_scheme, b_ws, b_tok
    end

    if not s_idx then
      table.insert(out, str:sub(pos))
      break
    end

    local valid_boundary = s_idx == 1 or not is_ident_byte(str:byte(s_idx - 1))
    local should_redact = false
    if valid_boundary and #tok >= M.MIN_SECRET_LENGTH and tok ~= M.REDACTED and not tok:find(M.REDACTED, 1, true) then
      if scheme:sub(1, 1) == "B" or scheme:lower() == "bearer" then
        should_redact = true
      elseif tok:find("[%d%+/=_%-%.A-Z]") then
        should_redact = true
      end
    end

    if should_redact then
      if s_idx > pos then
        table.insert(out, str:sub(pos, s_idx - 1))
      end
      table.insert(out, scheme .. ws .. M.REDACTED)
      pos = e_idx + 1
    else
      table.insert(out, str:sub(pos, s_idx))
      pos = s_idx + 1
    end
  end

  return table.concat(out)
end

---@param str string
---@return string
local function redact_kv_patterns(str)
  if type(str) ~= "string" or str == "" or not str:find("=", 1, true) then
    return str
  end

  local out = {}
  local pos = 1
  local len = #str

  while pos <= len do
    local s_idx, e_idx, key = str:find("([%w_%-]+)=", pos)
    if not s_idx then
      table.insert(out, str:sub(pos))
      break
    end

    local valid_boundary = s_idx == 1 or not is_ident_byte(str:byte(s_idx - 1))
    if valid_boundary and M.is_sensitive_key(key) then
      local after_eq = e_idx + 1
      if after_eq <= len then
        local first_ch = str:sub(after_eq, after_eq)
        if first_ch == '"' or first_ch == "'" then
          local close_idx = str:find(first_ch, after_eq + 1, true)
          if close_idx then
            local val = str:sub(after_eq + 1, close_idx - 1)
            if val ~= "" and val ~= M.REDACTED and not val:find(M.REDACTED, 1, true) then
              table.insert(out, str:sub(pos, e_idx))
              table.insert(out, first_ch .. M.REDACTED .. first_ch)
              pos = close_idx + 1
            else
              table.insert(out, str:sub(pos, close_idx))
              pos = close_idx + 1
            end
          else
            table.insert(out, str:sub(pos, e_idx))
            pos = e_idx + 1
          end
        elseif str:sub(after_eq, after_eq + 1) == '\\"' then
          local close_idx = str:find('\\"', after_eq + 2, true)
          if close_idx then
            local val = str:sub(after_eq + 2, close_idx - 1)
            if val ~= "" and val ~= M.REDACTED and not val:find(M.REDACTED, 1, true) then
              table.insert(out, str:sub(pos, e_idx))
              table.insert(out, '\\"' .. M.REDACTED .. '\\"')
              pos = close_idx + 2
            else
              table.insert(out, str:sub(pos, close_idx + 1))
              pos = close_idx + 2
            end
          else
            table.insert(out, str:sub(pos, e_idx))
            pos = e_idx + 1
          end
        else
          local v_s, v_e, val = str:find("^([^%s&\"'`<>%;%)%}%]\\]+)", after_eq)
          if v_s and val ~= "" and val ~= M.REDACTED and not val:find(M.REDACTED, 1, true) then
            table.insert(out, str:sub(pos, e_idx))
            table.insert(out, M.REDACTED)
            pos = v_e + 1
          else
            table.insert(out, str:sub(pos, e_idx))
            pos = e_idx + 1
          end
        end
      else
        table.insert(out, str:sub(pos, e_idx))
        pos = e_idx + 1
      end
    else
      table.insert(out, str:sub(pos, e_idx))
      pos = e_idx + 1
    end
  end

  return table.concat(out)
end

---@param s string
---@param open_idx integer
---@return integer|nil
local function find_json_string_end(s, open_idx)
  local i = open_idx + 1
  local len = #s
  while i <= len do
    local b = s:byte(i)
    if b == 92 then -- '\'
      i = i + 2
    elseif b == 34 then -- '"'
      return i
    else
      i = i + 1
    end
  end
  return nil
end

---@param s string
---@param idx integer
---@return integer
local function skip_ws(s, idx)
  local _, e = s:find("^[ \t\r\n]*", idx)
  return (e or (idx - 1)) + 1
end

---@param s string
---@param start_idx integer
---@return string, integer
local function redact_forced_json_block(s, start_idx)
  local out = {}
  local depth = 0
  local pos = start_idx
  local len = #s

  while pos <= len do
    local ch = s:sub(pos, pos)
    if ch == '"' then
      local q_end = find_json_string_end(s, pos)
      if not q_end then
        table.insert(out, s:sub(pos))
        pos = len + 1
        break
      end
      local after = skip_ws(s, q_end + 1)
      if after <= len and s:sub(after, after) == ":" then
        -- Object key: preserve key name
        table.insert(out, s:sub(pos, q_end))
      else
        -- String value inside sensitive container: redact
        local inner = s:sub(pos + 1, q_end - 1)
        if inner == "" or inner == M.REDACTED then
          table.insert(out, s:sub(pos, q_end))
        else
          table.insert(out, '"' .. M.REDACTED .. '"')
        end
      end
      pos = q_end + 1
    elseif ch == "{" or ch == "[" then
      depth = depth + 1
      table.insert(out, ch)
      pos = pos + 1
    elseif ch == "}" or ch == "]" then
      depth = depth - 1
      table.insert(out, ch)
      pos = pos + 1
      if depth <= 0 then
        break
      end
    else
      table.insert(out, ch)
      pos = pos + 1
    end
  end

  return table.concat(out), pos
end

---@param str string
---@return string
local function redact_json_like_text(str)
  if type(str) ~= "string" or str == "" or not str:find('"', 1, true) then
    return str
  end

  -- First handle escaped JSON strings (e.g. inside \"body_raw\":\"{\\\"password\\\":\\\"...\\\"}\")
  local work = str:gsub('(\\"([^"\\]+)\\"%s*:%s*)\\"([^"\\]*)\\"', function(prefix, key, val)
    if M.is_sensitive_key(key) and val ~= "" and val ~= M.REDACTED then
      return prefix .. '\\"' .. M.REDACTED .. '\\"'
    end
    return nil
  end)
  work = work:gsub('(%[%s*\\"([^"\\]+)\\"%s*,%s*)\\"([^"\\]*)\\"(%s*%])', function(p1, key, val, p2)
    if M.is_sensitive_key(key) and val ~= "" and val ~= M.REDACTED then
      return p1 .. '\\"' .. M.REDACTED .. '\\"' .. p2
    end
    return nil
  end)

  -- Scan unescaped JSON objects, arrays, and 2-element [key, value] tuples
  local out = {}
  local pos = 1
  local len = #work

  while pos <= len do
    local next_q = work:find('"', pos, true)
    local next_br = work:find("[", pos, true)

    local hit_br = next_br and (not next_q or next_br < next_q)
    if hit_br then
      -- Check if "[" starts a 2-element string array: [ "key", "value" ]
      local p1 = skip_ws(work, next_br + 1)
      if p1 <= len and work:sub(p1, p1) == '"' then
        local k_end = find_json_string_end(work, p1)
        if k_end then
          local p2 = skip_ws(work, k_end + 1)
          if p2 <= len and work:sub(p2, p2) == "," then
            local p3 = skip_ws(work, p2 + 1)
            if p3 <= len and work:sub(p3, p3) == '"' then
              local v_end = find_json_string_end(work, p3)
              if v_end then
                local p4 = skip_ws(work, v_end + 1)
                if p4 <= len and work:sub(p4, p4) == "]" then
                  local key = work:sub(p1 + 1, k_end - 1)
                  if M.is_sensitive_key(key) then
                    table.insert(out, work:sub(pos, p3 - 1))
                    table.insert(out, '"' .. M.REDACTED .. '"')
                    table.insert(out, work:sub(v_end + 1, p4))
                    pos = p4 + 1
                    goto continue
                  end
                end
              end
            end
          end
        end
      end
      table.insert(out, work:sub(pos, next_br))
      pos = next_br + 1
      goto continue
    end

    if not next_q then
      table.insert(out, work:sub(pos))
      break
    end

    -- Skip escaped quote \"
    if next_q > 1 and work:byte(next_q - 1) == 92 then
      table.insert(out, work:sub(pos, next_q))
      pos = next_q + 1
      goto continue
    end

    local q_end = find_json_string_end(work, next_q)
    if not q_end then
      table.insert(out, work:sub(pos))
      break
    end

    local after_q = skip_ws(work, q_end + 1)
    if after_q <= len and work:sub(after_q, after_q) == ":" then
      local key = work:sub(next_q + 1, q_end - 1)
      local val_start = skip_ws(work, after_q + 1)
      if M.is_sensitive_key(key) and val_start <= len then
        local v_ch = work:sub(val_start, val_start)
        if v_ch == '"' then
          local v_end = find_json_string_end(work, val_start)
          if v_end then
            table.insert(out, work:sub(pos, val_start - 1))
            table.insert(out, '"' .. M.REDACTED .. '"')
            pos = v_end + 1
            goto continue
          end
        elseif v_ch == "{" or v_ch == "[" then
          table.insert(out, work:sub(pos, val_start - 1))
          local block_red, after_block = redact_forced_json_block(work, val_start)
          table.insert(out, block_red)
          pos = after_block
          goto continue
        else
          local p_s, p_e, prim = work:find("^([%-%d%.]+)", val_start)
          if not p_s then
            p_s, p_e, prim = work:find("^(true)", val_start)
          end
          if not p_s then
            p_s, p_e, prim = work:find("^(false)", val_start)
          end
          if p_s and prim then
            local next_b = work:sub(p_e + 1, p_e + 1)
            if next_b == "" or next_b:match("[%s,%}%]]") then
              table.insert(out, work:sub(pos, val_start - 1))
              table.insert(out, '"' .. M.REDACTED .. '"')
              pos = p_e + 1
              goto continue
            end
          end
        end
      end
      -- Non-sensitive key (or unhandled value): advance past ':' so nested structures are scanned
      table.insert(out, work:sub(pos, after_q))
      pos = after_q + 1
    else
      -- Plain string literal (not an object key): preserve and continue after closing quote
      table.insert(out, work:sub(pos, q_end))
      pos = q_end + 1
    end

    ::continue::
  end

  return table.concat(out)
end

--- Mask a secret value for UI display (defaults to "••••••", or "ab••••yz" with reveal_edges)
---@param val any
---@param opts? { reveal_edges?: boolean }
---@return string
function M.mask_value(val, opts)
  opts = opts or {}
  if val == nil then
    return M.MASK
  end
  local s = tostring(val)
  if opts.reveal_edges and #s >= 8 then
    return s:sub(1, 2) .. "••••" .. s:sub(-2)
  end
  return M.MASK
end

--- Redact known secret values (>= MIN_SECRET_LENGTH chars) using boundary-aware literal matching
---@param text string|nil
---@param secret_values string[]|nil
---@return string
function M.redact_secret_values(text, secret_values)
  if type(text) ~= "string" or text == "" then
    return text or ""
  end
  if type(secret_values) ~= "table" or #secret_values == 0 then
    return text
  end

  local seen = {}
  local filtered = {}
  for _, sv in ipairs(secret_values) do
    if type(sv) == "string" and #sv >= M.MIN_SECRET_LENGTH and sv ~= M.REDACTED and not seen[sv] then
      seen[sv] = true
      table.insert(filtered, sv)
    end
  end

  if #filtered == 0 then
    return text
  end

  table.sort(filtered, function(a, b)
    return #a > #b
  end)

  local out = text
  for _, secret in ipairs(filtered) do
    local slen = #secret
    local check_start = is_ident_byte(secret:byte(1))
    local check_end = is_ident_byte(secret:byte(slen))
    local parts = {}
    local pos = 1
    local changed = false

    while pos <= #out do
      local s_idx, e_idx = out:find(secret, pos, true)
      if not s_idx then
        table.insert(parts, out:sub(pos))
        break
      end

      local valid_start = not check_start or s_idx == 1 or not is_ident_byte(out:byte(s_idx - 1))
      local valid_end = not check_end or e_idx == #out or not is_ident_byte(out:byte(e_idx + 1))

      if valid_start and valid_end then
        if s_idx > pos then
          table.insert(parts, out:sub(pos, s_idx - 1))
        end
        table.insert(parts, M.REDACTED)
        changed = true
        pos = e_idx + 1
      else
        table.insert(parts, out:sub(pos, s_idx))
        pos = s_idx + 1
      end
    end

    if changed then
      out = table.concat(parts)
    end
  end

  return out
end

--- Redact URL userinfo (user:pass@host) and sensitive query parameters
---@param url string|nil
---@param secret_values? string[]
---@return string
function M.redact_url(url, secret_values)
  if type(url) ~= "string" or url == "" then
    return url or ""
  end

  -- Redact authority userinfo before first /, ?, or #
  local out = url:gsub("^([%a][%w%+%-%.]*://)([^/%?#]+)@", "%1" .. M.REDACTED .. "@")

  local base_and_query, frag = out:match("^([^#]*)(#.*)$")
  if not base_and_query then
    base_and_query = out
    frag = ""
  end

  local base, query = base_and_query:match("^([^%?]*)%?(.*)$")
  if base and query then
    local q_parts = {}
    local start = 1
    while start <= #query + 1 do
      local amp = query:find("&", start, true)
      local segment = amp and query:sub(start, amp - 1) or query:sub(start)
      local eq = segment:find("=", 1, true)
      if eq then
        local raw_k = segment:sub(1, eq - 1)
        local raw_v = segment:sub(eq + 1)
        local dec_k = percent_decode(raw_k)
        if is_sensitive_query_key(dec_k) then
          table.insert(q_parts, raw_k .. "=" .. M.REDACTED)
        else
          local red_v = M.redact_secret_values(raw_v, secret_values)
          table.insert(q_parts, raw_k .. "=" .. red_v)
        end
      else
        table.insert(q_parts, M.redact_secret_values(segment, secret_values))
      end
      if not amp then
        break
      end
      start = amp + 1
    end
    out = base .. "?" .. table.concat(q_parts, "&") .. frag
  end

  return M.redact_secret_values(out, secret_values)
end

--- Redact sensitive headers (supports both map<string, string> and list of { key, value })
---@param headers table|nil
---@param secret_values? string[]
---@return table
function M.redact_headers(headers, secret_values)
  if type(headers) ~= "table" then
    return {}
  end

  if vim.islist(headers) then
    local out = {}
    for _, item in ipairs(headers) do
      if type(item) == "table" and item.key ~= nil then
        local copy = vim.deepcopy(item)
        if M.is_sensitive_key(item.key) then
          copy.value = M.REDACTED
        else
          local val = redact_auth_schemes(tostring(item.value or ""))
          copy.value = M.redact_secret_values(val, secret_values)
        end
        table.insert(out, copy)
      elseif type(item) == "table" and vim.islist(item) and #item >= 2 and type(item[1]) == "string" then
        local copy = vim.deepcopy(item)
        if M.is_sensitive_key(item[1]) then
          copy[2] = M.REDACTED
        else
          local val = redact_auth_schemes(tostring(item[2] or ""))
          copy[2] = M.redact_secret_values(val, secret_values)
        end
        table.insert(out, copy)
      end
    end
    return out
  end

  local out = {}
  for k, v in pairs(headers) do
    if M.is_sensitive_key(k) then
      out[k] = M.REDACTED
    else
      local val = redact_auth_schemes(tostring(v or ""))
      out[k] = M.redact_secret_values(val, secret_values)
    end
  end
  return out
end

local redact_json_table

---@param str string
---@param secret_values? string[]
---@param depth integer
---@return string, boolean
local function redact_string_value(str, secret_values, depth)
  if type(str) ~= "string" or str == "" or str == M.REDACTED then
    return str, false
  end

  if depth < 4 and str:match("^%s*[%{%[]") then
    local ok, decoded = pcall(vim.json.decode, str)
    if ok and type(decoded) == "table" then
      local red_tbl, changed = redact_json_table(decoded, false, secret_values, depth + 1)
      if changed then
        local ok_enc, enc = pcall(vim.json.encode, red_tbl)
        if ok_enc and type(enc) == "string" then
          return M.redact_secret_values(enc, secret_values), true
        end
      end
    end
  end

  local out = str
  if out:find("://", 1, true) then
    out = out:gsub("https?://[^%s\"'<>\\]+", function(u)
      return M.redact_url(u, secret_values)
    end)
  end
  out = redact_auth_schemes(out)
  out = redact_kv_patterns(out)
  out = M.redact_secret_values(out, secret_values)
  return out, out ~= str
end

---@param tbl table
---@param force_redact boolean
---@param secret_values? string[]
---@param depth? integer
---@return table, boolean
redact_json_table = function(tbl, force_redact, secret_values, depth)
  depth = depth or 0
  local changed = false

  if vim.islist(tbl) then
    if
      not force_redact
      and #tbl == 2
      and type(tbl[1]) == "string"
      and type(tbl[2]) == "string"
      and M.is_sensitive_key(tbl[1])
    then
      if tbl[2] ~= M.REDACTED then
        return { tbl[1], M.REDACTED }, true
      end
      return { tbl[1], tbl[2] }, false
    end

    local arr = {}
    for i, item in ipairs(tbl) do
      if type(item) == "table" then
        local sub, sub_changed = redact_json_table(item, force_redact, secret_values, depth)
        arr[i] = sub
        if sub_changed then
          changed = true
        end
      elseif force_redact and item ~= nil then
        arr[i] = M.REDACTED
        if item ~= M.REDACTED then
          changed = true
        end
      elseif type(item) == "string" then
        local red_s, s_changed = redact_string_value(item, secret_values, depth)
        arr[i] = red_s
        if s_changed then
          changed = true
        end
      else
        arr[i] = item
      end
    end
    return arr, changed
  end

  local out = {}
  for k, v in pairs(tbl) do
    local sensitive = force_redact or (type(k) == "string" and M.is_sensitive_key(k))
    if type(v) == "table" then
      local sub, sub_changed = redact_json_table(v, sensitive, secret_values, depth)
      out[k] = sub
      if sub_changed then
        changed = true
      end
    elseif sensitive and v ~= nil then
      out[k] = M.REDACTED
      if v ~= M.REDACTED then
        changed = true
      end
    elseif type(v) == "string" then
      local red_s, s_changed = redact_string_value(v, secret_values, depth)
      out[k] = red_s
      if s_changed then
        changed = true
      end
    else
      out[k] = v
    end
  end
  return out, changed
end

--- Redact sensitive fields and secret values inside a request/response body
---@param body string|nil
---@param content_type_or_mode? string
---@param secret_values? string[]
---@return string|nil
function M.redact_body(body, content_type_or_mode, secret_values)
  if body == nil or body == "" then
    return body
  end

  local mode = type(content_type_or_mode) == "string" and content_type_or_mode:lower() or ""
  local looks_json = mode:find("json", 1, true) ~= nil or body:match("^%s*[%{%[]") ~= nil

  if looks_json then
    local ok, decoded = pcall(vim.json.decode, body)
    if ok and type(decoded) == "table" then
      local redacted_tbl = redact_json_table(decoded, false, secret_values, 0)
      local ok_enc, encoded = pcall(vim.json.encode, redacted_tbl)
      if ok_enc and encoded then
        return M.redact_secret_values(encoded, secret_values)
      end
    elseif ok and type(decoded) == "string" then
      local red_str = redact_string_value(decoded, secret_values, 0)
      local ok_enc, encoded = pcall(vim.json.encode, red_str)
      if ok_enc and encoded then
        return M.redact_secret_values(encoded, secret_values)
      end
    end
    -- Fallback pattern redaction if JSON is malformed or truncated
    local patched = redact_json_like_text(body)
    if patched:find("://", 1, true) then
      patched = patched:gsub("https?://[^%s\"'<>\\]+", function(u)
        return M.redact_url(u, secret_values)
      end)
    end
    patched = redact_auth_schemes(patched)
    patched = redact_kv_patterns(patched)
    return M.redact_secret_values(patched, secret_values)
  end

  if mode:find("x%-www%-form%-urlencoded") or mode == "urlencoded" then
    local parts = {}
    local start = 1
    while start <= #body + 1 do
      local amp = body:find("&", start, true)
      local seg = amp and body:sub(start, amp - 1) or body:sub(start)
      local eq = seg:find("=", 1, true)
      if eq then
        local raw_k = seg:sub(1, eq - 1)
        local raw_v = seg:sub(eq + 1)
        if M.is_sensitive_key(percent_decode(raw_k)) then
          table.insert(parts, raw_k .. "=" .. M.REDACTED)
        else
          local red_v = redact_auth_schemes(raw_v)
          table.insert(parts, raw_k .. "=" .. M.redact_secret_values(red_v, secret_values))
        end
      else
        table.insert(parts, M.redact_secret_values(redact_auth_schemes(seg), secret_values))
      end
      if not amp then
        break
      end
      start = amp + 1
    end
    return table.concat(parts, "&")
  end

  local out = body
  if out:find("://", 1, true) then
    out = out:gsub("https?://[^%s\"'<>\\]+", function(u)
      return M.redact_url(u, secret_values)
    end)
  end
  out = redact_auth_schemes(out)
  out = redact_kv_patterns(out)
  return M.redact_secret_values(out, secret_values)
end

--- Redact URLs, sensitive header lines, auth schemes, key=value pairs, JSON fields, and secret values in arbitrary text/log lines
---@param text string|nil
---@param secret_values? string[]
---@return string
function M.redact_text(text, secret_values)
  if type(text) ~= "string" or text == "" then
    return text or ""
  end

  local out = text:gsub("https?://[^%s\"'<>\\]+", function(u)
    return M.redact_url(u, secret_values)
  end)

  out = out:gsub("([^\r\n]+)", function(line)
    local prefix, hk = line:match("^([<>]?%s*)([%w%-_%.]+)%s*:")
    if hk and M.is_sensitive_key(hk) then
      return prefix .. hk .. ": " .. M.REDACTED
    end
    return line
  end)

  out = redact_json_like_text(out)
  out = redact_auth_schemes(out)
  out = redact_kv_patterns(out)

  return M.redact_secret_values(out, secret_values)
end

--- Produce a redacted copy of a request snapshot for history persistence
---@param req table|nil
---@param secret_values? string[]
---@return table|nil
function M.redact_request(req, secret_values)
  if type(req) ~= "table" then
    return nil
  end
  local copy = vim.deepcopy(req)
  if copy.url then
    copy.url = M.redact_url(copy.url, secret_values)
  end
  if copy.headers then
    copy.headers = M.redact_headers(copy.headers, secret_values)
  end
  if copy.header_list then
    copy.header_list = M.redact_headers(copy.header_list, secret_values)
  end
  local ct = (copy.headers and (copy.headers["Content-Type"] or copy.headers["content-type"])) or copy.body_mode
  if copy.body then
    copy.body = M.redact_body(copy.body, ct, secret_values)
  end
  if copy.formatted_body then
    copy.formatted_body = M.redact_body(copy.formatted_body, ct, secret_values)
  end
  return copy
end

--- Produce a redacted copy of a response snapshot for history persistence
---@param resp table|nil
---@param secret_values? string[]
---@return table|nil
function M.redact_response(resp, secret_values)
  if type(resp) ~= "table" then
    return nil
  end
  local cfg = config.get()
  local max_body_bytes = (cfg.history and cfg.history.max_body_bytes) or 16384
  local copy = vim.deepcopy(resp)

  if copy.headers then
    copy.headers = M.redact_headers(copy.headers, secret_values)
  end
  if copy.header_list then
    copy.header_list = M.redact_headers(copy.header_list, secret_values)
  end
  if copy.headers_raw then
    copy.headers_raw = M.redact_text(copy.headers_raw, secret_values)
  end
  if type(copy.cookies) == "table" then
    for _, c in ipairs(copy.cookies) do
      if type(c) == "table" then
        c.value = M.REDACTED
      end
    end
  end
  if copy.timeline and copy.timeline.effective_url then
    copy.timeline.effective_url = M.redact_url(copy.timeline.effective_url, secret_values)
  end
  if copy.timeline and type(copy.timeline.hops) == "table" then
    for _, hop in ipairs(copy.timeline.hops) do
      if type(hop) == "table" and hop.headers then
        hop.headers = M.redact_headers(hop.headers, secret_values)
      end
    end
  end

  local ct = copy.content_type or ""
  if copy.body then
    copy.body = M.redact_body(copy.body, ct, secret_values)
    if type(copy.body) == "string" and #copy.body > max_body_bytes then
      copy.body = copy.body:sub(1, max_body_bytes)
      copy.is_truncated = true
    end
  end
  if copy.raw_body then
    copy.raw_body = M.redact_body(copy.raw_body, ct, secret_values)
    if type(copy.raw_body) == "string" and #copy.raw_body > max_body_bytes then
      copy.raw_body = copy.raw_body:sub(1, max_body_bytes)
      copy.is_truncated = true
    end
  end
  if copy.raw_http then
    copy.raw_http = M.redact_text(copy.raw_http, secret_values)
    if type(copy.raw_http) == "string" and #copy.raw_http > max_body_bytes then
      copy.raw_http = copy.raw_http:sub(1, max_body_bytes)
    end
  end

  return copy
end

return M
