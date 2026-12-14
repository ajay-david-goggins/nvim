-- =============================================================================
-- lua/postman/ui/request_builder.lua
-- Interactive Request Builder / Studio Panel with Live JSON Diagnostics
-- (Level 6 -> config, ui/layout, utils/treesitter, utils/json, utils/validate,
--  env, collection, auth, runner)
-- =============================================================================

local config = require("postman.config")
local layout = require("postman.ui.layout")
local treesitter = require("postman.utils.treesitter")
local json = require("postman.utils.json")
local validate = require("postman.utils.validate")
local env = require("postman.env")
local collection = require("postman.collection")
local auth = require("postman.auth")
local runner = require("postman.runner")

local M = {}

local METHODS = { "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS" }
local BODY_MODES = { "json", "raw", "none", "urlencoded", "formdata" }
local VALID_BODY_MODES = {
  json = true,
  raw = true,
  none = true,
  urlencoded = true,
  formdata = true,
}
local DIAG_NS = vim.api.nvim_create_namespace("postman_request_builder_json")

local callbacks = {
  on_render_response = nil,
  on_execute = nil,
  on_execute_chain = nil,
  on_cancel = nil,
  on_save_request = nil,
  on_duplicate_request = nil,
  on_layout_change = nil,
}

local buffer_state = {} -- bufnr -> { req_meta = table, augroup = integer, active_handle = table|nil }

--- Inject cross-panel callbacks from `postman.ui`
---@param opts? table
function M.configure(opts)
  if type(opts) ~= "table" then
    return
  end
  local keys = {
    "on_render_response",
    "on_execute",
    "on_execute_chain",
    "on_cancel",
    "on_save_request",
    "on_duplicate_request",
    "on_layout_change",
  }
  for _, k in ipairs(keys) do
    if type(opts[k]) == "function" then
      callbacks[k] = opts[k]
    end
  end
end

---@return table
local function default_request()
  return {
    name = "Custom Request",
    method = "GET",
    url = "https://example.com/api",
    query_params = {},
    headers = {
      ["Content-Type"] = "application/json",
    },
    header_list = {
      { key = "Content-Type", value = "application/json", enabled = true },
    },
    auth = { type = "inherit" },
    body_mode = "json",
    body = '{\n  "key": "value"\n}',
    urlencoded = {},
    formdata = {},
    extract = {},
    next_request_id = nil,
  }
end

---@param url string
---@return { key: string, value: string, enabled: boolean }[]
local function parse_query_params_from_url(url)
  local params = {}
  if type(url) ~= "string" or url == "" then
    return params
  end
  local no_frag = url:match("^([^#]*)") or url
  local query = no_frag:match("^[^%?]*%?(.*)$")
  if not query or query == "" then
    return params
  end

  local function decode_part(s)
    return (s:gsub("+", " "):gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end))
  end

  local start = 1
  while start <= #query + 1 do
    local amp = query:find("&", start, true)
    local seg = amp and query:sub(start, amp - 1) or query:sub(start)
    if seg ~= "" then
      local eq = seg:find("=", 1, true)
      if eq then
        table.insert(params, {
          key = decode_part(seg:sub(1, eq - 1)),
          value = decode_part(seg:sub(eq + 1)),
          enabled = true,
        })
      else
        table.insert(params, {
          key = decode_part(seg),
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

---@param req table
---@return string
local function build_display_url(req)
  local url = tostring(req.url or "https://example.com/api")
  if url == "" then
    url = "https://example.com/api"
  end
  if type(req.query_params) == "table" and #req.query_params > 0 and not url:find("?", 1, true) then
    local base, frag = url:match("^([^#]*)(#?.*)$")
    local parts = {}
    for _, qp in ipairs(req.query_params) do
      if type(qp) == "table" and qp.key ~= nil then
        local enabled = (qp.enabled == nil or qp.enabled == true) and not qp.disabled
        if enabled then
          table.insert(parts, tostring(qp.key) .. "=" .. tostring(qp.value or ""))
        end
      end
    end
    if #parts > 0 then
      url = (base or url) .. "?" .. table.concat(parts, "&") .. (frag or "")
    end
  end
  return url
end

---@param auth_obj table|nil
---@return string
local function format_auth_directive(auth_obj)
  if type(auth_obj) ~= "table" or not auth_obj.type then
    return "# @auth inherit"
  end
  local t = tostring(auth_obj.type):lower()
  if t == "bearer" then
    local tok = (auth_obj.bearer and auth_obj.bearer.token) or auth_obj.token or ""
    return "# @auth bearer " .. tostring(tok)
  elseif t == "basic" then
    local user = (auth_obj.basic and auth_obj.basic.username) or auth_obj.username or ""
    local pass = (auth_obj.basic and auth_obj.basic.password) or auth_obj.password or ""
    return string.format("# @auth basic %s %s", tostring(user), tostring(pass))
  elseif t == "apikey" then
    local ak = auth_obj.apikey or auth_obj
    local target = tostring(ak.target or "header"):lower()
    if target ~= "query" then
      target = "header"
    end
    return string.format("# @auth apikey %s %s %s", target, tostring(ak.key or "X-API-Key"), tostring(ak.value or ""))
  elseif t == "noauth" then
    return "# @auth noauth"
  end
  return "# @auth " .. t
end

---@param line string
---@return table|nil
local function parse_auth_directive(line)
  local rest = line:match("^#%s*@auth%s+(.+)$")
  if not rest then
    return nil
  end
  local kind, tail = rest:match("^(%S+)%s*(.*)$")
  if not kind then
    return nil
  end
  kind = kind:lower()
  if kind == "inherit" or kind == "noauth" then
    return { type = kind }
  elseif kind == "bearer" then
    return { type = "bearer", bearer = { token = vim.trim(tail or "") } }
  elseif kind == "basic" then
    local user, pass = (tail or ""):match("^(%S*)%s*(.*)$")
    return { type = "basic", basic = { username = user or "", password = pass or "" } }
  elseif kind == "apikey" then
    local target, key, val = (tail or ""):match("^(%S+)%s+(%S+)%s*(.*)$")
    if target then
      target = target:lower()
      if target ~= "query" then
        target = "header"
      end
      return {
        type = "apikey",
        apikey = { target = target, key = key or "", value = val or "" },
      }
    end
  end
  return { type = kind }
end

---@param rule table
---@return string
local function format_extract_directive(rule)
  local scope = (rule.scope == "env" or rule.scope == "environment") and "env" or "runtime"
  local suffix = (scope == "env" and rule.confirm_persist == true) and "env!" or scope
  return string.format("# @extract %s -> %s [%s]", tostring(rule.path or ""), tostring(rule.var or ""), suffix)
end

---@param line string
---@return table|nil
local function parse_extract_directive(line)
  local rest = line:match("^#%s*@extract%s+(.+)$")
  if not rest then
    return nil
  end
  local path, var, scope_raw = rest:match("^(.+)%s+%->%s+(%S+)%s*(.*)$")
  if not path or not var then
    return nil
  end
  path = vim.trim(path)
  var = vim.trim(var)
  if path == "" or var == "" then
    return nil
  end
  local scope_tok = vim.trim((scope_raw or ""):gsub("[%[%]]", "")):lower()
  local scope = "runtime"
  local confirm_persist = nil
  if scope_tok == "env!" or scope_tok == "env:persist" or scope_tok == "env:confirmed" then
    scope = "env"
    confirm_persist = true
  elseif scope_tok == "env" or scope_tok == "environment" then
    scope = "env"
  end
  return {
    path = path,
    var = var,
    scope = scope,
    confirm_persist = confirm_persist,
  }
end

---@param req table
---@return string
local function resolve_inherited_auth_hint(req)
  local col = select(1, collection.get_active())
  local ancestors = {}
  if col and type(req.id) == "string" and req.id ~= "" then
    local _, found_anc = collection.get_request(req.id)
    ancestors = found_anc
  end
  local resolved = auth.resolve({ auth = { type = "inherit" } }, ancestors, col)
  return tostring((resolved and resolved.type) or "noauth")
end

---@param req table
---@return string[]
local function build_buffer_lines(req)
  local cfg = config.get()
  local method = validate.method(req.method or "GET") or "GET"
  local url = build_display_url(req)
  local body_mode = tostring(req.body_mode or ((req.body and req.body ~= "") and "json" or "none")):lower()
  local auth_obj = req.auth or { type = "inherit" }

  local col, col_file = collection.get_active()
  local col_label
  if col then
    local name = tostring(col.name or "Unnamed Collection")
    if type(col_file) == "string" and col_file ~= "" then
      col_label = string.format("# Collection: %s (%s)", name, vim.fn.fnamemodify(col_file, ":~"))
    else
      col_label = string.format("# Collection: %s (unsaved in-memory — press gs to save)", name)
    end
  else
    col_label = "# Collection: (No active collection — press gs to save into a collection)"
  end

  local lines = {
    "### " .. tostring(req.name or "Custom Request"),
    col_label,
    "# Keys: <C-s> Send | gC Chain | X Cancel | gm Method | ga Auth | gb Mode | gf Format | gs Save | gd Dup | ge Extract | gn Next | q Close",
  }

  if (cfg.tls and cfg.tls.insecure == true) or req.insecure == true then
    table.insert(lines, "# [TLS INSECURE] Certificate verification is disabled")
  end

  table.insert(lines, format_auth_directive(auth_obj))
  if not auth_obj.type or tostring(auth_obj.type):lower() == "inherit" then
    table.insert(lines, "# Inherited auth: " .. resolve_inherited_auth_hint(req))
  end

  table.insert(lines, "# @body_mode " .. body_mode)

  if type(req.extract) == "table" then
    for _, rule in ipairs(req.extract) do
      if type(rule) == "table" and rule.path and rule.var then
        table.insert(lines, format_extract_directive(rule))
      end
    end
  end

  if type(req.next_request_id) == "string" and req.next_request_id ~= "" then
    table.insert(lines, "# @next " .. req.next_request_id)
  end

  table.insert(lines, method .. " " .. url)

  if type(req.header_list) == "table" and #req.header_list > 0 then
    for _, h in ipairs(req.header_list) do
      if type(h) == "table" and h.key ~= nil then
        local enabled = (h.enabled == nil or h.enabled == true) and not h.disabled
        if enabled then
          table.insert(lines, string.format("%s: %s", tostring(h.key), tostring(h.value or "")))
        end
      end
    end
  elseif type(req.headers) == "table" then
    local hkeys = vim.tbl_keys(req.headers)
    table.sort(hkeys)
    for _, hk in ipairs(hkeys) do
      table.insert(lines, string.format("%s: %s", tostring(hk), tostring(req.headers[hk] or "")))
    end
  end

  table.insert(lines, "")

  if body_mode == "urlencoded" then
    if type(req.urlencoded) == "table" and #req.urlencoded > 0 then
      for _, p in ipairs(req.urlencoded) do
        if type(p) == "table" and p.key ~= nil then
          local enabled = (p.enabled == nil or p.enabled == true) and not p.disabled
          local pair = string.format("%s=%s", tostring(p.key), tostring(p.value or ""))
          table.insert(lines, enabled and pair or ("# disabled: " .. pair))
        end
      end
    elseif type(req.body) == "string" and req.body ~= "" then
      local normalized = req.body:gsub("\r\n", "\n"):gsub("\r", "")
      if not normalized:find("\n", 1, true) and normalized:find("&", 1, true) then
        local dec = function(s)
          return (
            s:gsub("+", " "):gsub("%%(%x%x)", function(hex)
              return string.char(tonumber(hex, 16))
            end)
          )
        end
        for _, seg in ipairs(vim.split(normalized, "&", { plain = true })) do
          if seg ~= "" then
            local k, v = seg:match("^([^=]*)=(.*)$")
            if k then
              table.insert(lines, dec(k) .. "=" .. dec(v))
            else
              table.insert(lines, dec(seg) .. "=")
            end
          end
        end
      else
        for _, bl in ipairs(vim.split(normalized, "\n", { plain = true })) do
          table.insert(lines, bl)
        end
      end
    else
      table.insert(lines, "# Format: key=value (one per line)")
    end
  elseif body_mode == "formdata" then
    if type(req.formdata) == "table" and #req.formdata > 0 then
      for _, p in ipairs(req.formdata) do
        if type(p) == "table" and p.key ~= nil then
          local enabled = (p.enabled == nil or p.enabled == true) and not p.disabled
          local line
          if p.type == "file" then
            line = string.format("file: %s=%s", tostring(p.key), tostring(p.src or p.value or ""))
          else
            line = string.format("text: %s=%s", tostring(p.key), tostring(p.value or ""))
          end
          table.insert(lines, enabled and line or ("# disabled: " .. line))
        end
      end
    else
      table.insert(lines, "# Format: text: key=value  |  file: key=/path/to/file")
    end
  elseif body_mode ~= "none" then
    local body_str = req.body or ""
    if body_str ~= "" then
      local normalized = body_str:gsub("\r\n", "\n"):gsub("\r", "")
      for _, bl in ipairs(vim.split(normalized, "\n", { plain = true })) do
        table.insert(lines, bl)
      end
    end
  end

  return lines
end

---@param body_lines string[]
---@return table[]
local function parse_urlencoded_lines(body_lines)
  local pairs_list = {}
  local function add_kv(k, v, enabled)
    if k == "" then
      return
    end
    table.insert(pairs_list, {
      key = k,
      value = v,
      enabled = enabled ~= false,
    })
  end

  local non_comment = {}
  for _, line in ipairs(body_lines) do
    local disabled_line = line:match("^#%s*disabled:%s*(.+)$")
    if disabled_line then
      local dk, dv = disabled_line:match("^([^=]+)=(.*)$")
      if dk then
        add_kv(vim.trim(dk), dv, false)
      end
    elseif not line:match("^%s*#") and vim.trim(line) ~= "" then
      table.insert(non_comment, line)
    end
  end

  if #non_comment == 1 and non_comment[1]:match("^[^=]+=.+&") then
    local function dec(s)
      return (s:gsub("+", " "):gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
      end))
    end
    for _, seg in ipairs(vim.split(non_comment[1], "&", { plain = true })) do
      if seg ~= "" then
        local eq = seg:find("=", 1, true)
        if eq then
          add_kv(dec(seg:sub(1, eq - 1)), dec(seg:sub(eq + 1)), true)
        else
          add_kv(dec(seg), "", true)
        end
      end
    end
    return pairs_list
  end

  for _, line in ipairs(non_comment) do
    local eq = line:find("=", 1, true)
    if eq then
      add_kv(vim.trim(line:sub(1, eq - 1)), line:sub(eq + 1), true)
    else
      add_kv(vim.trim(line), "", true)
    end
  end

  return pairs_list
end

---@param body_lines string[]
---@return table[]
local function parse_formdata_lines(body_lines)
  local parts = {}
  local function parse_part_line(raw, enabled)
    local fk, fsrc = raw:match("^file:%s*([^=]+)=(.*)$")
    if fk then
      table.insert(parts, {
        key = vim.trim(fk),
        value = "",
        type = "file",
        src = vim.trim(fsrc or ""),
        enabled = enabled ~= false,
      })
      return
    end
    local tk, tval = raw:match("^text:%s*([^=]+)=(.*)$")
    if tk then
      table.insert(parts, {
        key = vim.trim(tk),
        value = tval or "",
        type = "text",
        enabled = enabled ~= false,
      })
      return
    end
    local eq = raw:find("=", 1, true)
    if eq then
      table.insert(parts, {
        key = vim.trim(raw:sub(1, eq - 1)),
        value = raw:sub(eq + 1),
        type = "text",
        enabled = enabled ~= false,
      })
    end
  end

  for _, line in ipairs(body_lines) do
    local disabled_line = line:match("^#%s*disabled:%s*(.+)$")
    if disabled_line then
      parse_part_line(disabled_line, false)
    elseif not line:match("^%s*#") and vim.trim(line) ~= "" then
      parse_part_line(line, true)
    end
  end

  return parts
end

--- Parse Studio buffer lines back into a canonical PostmanRequest + metadata
---@param bufnr integer
---@return table, { body_start_line: integer, url_line: integer }
function M.parse_buffer(bufnr)
  local meta = (buffer_state[bufnr] and buffer_state[bufnr].req_meta) or {}
  local buf_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  local name = meta.name or "Studio Request"
  local method = "GET"
  local url = ""
  local headers = {}
  local header_list = {}
  local parsed_auth = nil
  local body_mode = nil
  local extract_rules = {}
  local next_request_id = nil
  local body_lines = {}
  local in_body = false
  local body_start_line = #buf_lines
  local url_line = 0

  for idx, line in ipairs(buf_lines) do
    if in_body then
      table.insert(body_lines, line)
    else
      if line:match("^%s*$") then
        in_body = true
        body_start_line = idx -- 0-indexed line of first body line (since idx is 1-based)
      elseif line:match("^###%s*(.+)$") then
        local title = vim.trim(line:match("^###%s*(.+)$"))
        if title ~= "" then
          name = title
        end
      elseif line:match("^#%s*@auth%s+") then
        parsed_auth = parse_auth_directive(line)
      elseif line:match("^#%s*@body_mode%s+") then
        local bm = vim.trim(line:match("^#%s*@body_mode%s+(%S+)"))
        if bm ~= "" then
          body_mode = bm:lower()
        end
      elseif line:match("^#%s*@extract%s+") then
        local rule = parse_extract_directive(line)
        if rule then
          -- Preserve confirm_persist from req_meta if exact path/var/scope match exists
          if rule.confirm_persist == nil and type(meta.extract) == "table" then
            for _, mr in ipairs(meta.extract) do
              if type(mr) == "table" and mr.path == rule.path and mr.var == rule.var and mr.scope == rule.scope then
                rule.confirm_persist = mr.confirm_persist
                break
              end
            end
          end
          table.insert(extract_rules, rule)
        end
      elseif line:match("^#%s*@next$") or line:match("^#%s*@next%s+") then
        local nxt = vim.trim(line:match("^#%s*@next%s*(.*)$") or "")
        next_request_id = nxt ~= "" and nxt or nil
      elseif line:match("^#") or line:match("^//") then
        -- Comment line
      else
        local m, u = line:match("^(%a+)%s+(.+)$")
        if m and validate.ALLOWED_METHODS[m:upper()] then
          method = m:upper()
          url = vim.trim(u)
          url_line = idx - 1
        else
          local hk, hv = line:match("^([%w_%-%.]+):%s*(.*)$")
          if hk and hv ~= nil then
            headers[hk] = hv
            table.insert(header_list, { key = hk, value = hv, enabled = true })
          end
        end
      end
    end
  end

  local raw_body = table.concat(body_lines, "\n")
  local trimmed_body = vim.trim(raw_body)
  local final_body = trimmed_body ~= "" and raw_body or nil

  if not body_mode or not VALID_BODY_MODES[body_mode] then
    if final_body and final_body:match("^%s*[%{%[]") then
      body_mode = "json"
    elseif final_body then
      body_mode = "raw"
    else
      body_mode = "none"
    end
  end

  local urlencoded = meta.urlencoded or {}
  local formdata = meta.formdata or {}

  if body_mode == "urlencoded" then
    urlencoded = parse_urlencoded_lines(body_lines)
    final_body = #urlencoded > 0 and validate.encode_urlencoded_pairs(urlencoded) or nil
  elseif body_mode == "formdata" then
    formdata = parse_formdata_lines(body_lines)
    final_body = nil
  elseif body_mode == "none" then
    final_body = nil
  end

  local query_params = parse_query_params_from_url(url)

  local req = {
    id = meta.id,
    name = name,
    method = method,
    url = url,
    query_params = query_params,
    headers = headers,
    header_list = header_list,
    auth = parsed_auth or meta.auth,
    body_mode = body_mode,
    body = final_body,
    urlencoded = urlencoded,
    formdata = formdata,
    extract = extract_rules,
    next_request_id = next_request_id,
    insecure = meta.insecure,
  }

  if buffer_state[bufnr] and buffer_state[bufnr].req_meta then
    buffer_state[bufnr].req_meta.extract = vim.deepcopy(extract_rules)
    buffer_state[bufnr].req_meta.next_request_id = next_request_id
  end

  return req, {
    body_start_line = body_start_line,
    url_line = url_line,
  }
end

--- Replace unquoted `{{var}}` placeholders with `0` so live JSON validation tolerates template vars
---@param text string
---@return string
local function mask_unquoted_templates(text)
  local out = {}
  local i = 1
  local len = #text
  local in_string = false

  while i <= len do
    local ch = text:sub(i, i)
    if in_string then
      if ch == "\\" and i < len then
        table.insert(out, text:sub(i, i + 1))
        i = i + 2
      else
        if ch == '"' then
          in_string = false
        end
        table.insert(out, ch)
        i = i + 1
      end
    else
      if ch == '"' then
        in_string = true
        table.insert(out, ch)
        i = i + 1
      elseif text:sub(i, i + 1) == "{{" then
        local close_s, close_e = text:find("}}", i + 2, true)
        if close_s then
          table.insert(out, "0")
          i = close_e + 1
        else
          table.insert(out, ch)
          i = i + 1
        end
      else
        table.insert(out, ch)
        i = i + 1
      end
    end
  end

  return table.concat(out)
end

--- Validate JSON body in Studio buffer and publish diagnostics via `vim.diagnostic.set`
---@param bufnr integer
---@return boolean
function M.validate_json_diagnostics(bufnr)
  if not layout.is_valid_buf(bufnr) then
    return true
  end

  local req, pos = M.parse_buffer(bufnr)
  if req.body_mode ~= "json" or not req.body or vim.trim(req.body) == "" then
    vim.diagnostic.reset(DIAG_NS, bufnr)
    return true
  end

  local _, err = json.decode(req.body)
  if not err then
    vim.diagnostic.reset(DIAG_NS, bufnr)
    return true
  end

  local sanitized = mask_unquoted_templates(req.body)
  local _, err2 = json.decode(sanitized)
  if not err2 then
    vim.diagnostic.reset(DIAG_NS, bufnr)
    return true
  end

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local err_lnum = math.max(0, math.min(pos.body_start_line, line_count - 1))
  local err_col = 0

  local char_offset = tonumber(tostring(err2):match("at char (%d+)"))
  if char_offset and char_offset > 0 then
    local prefix = sanitized:sub(1, math.min(char_offset, #sanitized))
    local newlines = 0
    local last_nl = 0
    for nl_pos in prefix:gmatch("()\n") do
      newlines = newlines + 1
      last_nl = nl_pos
    end
    err_lnum = math.max(0, math.min(pos.body_start_line + newlines, line_count - 1))
    err_col = math.max(0, #prefix - last_nl - 1)
  end

  vim.diagnostic.set(DIAG_NS, bufnr, {
    {
      lnum = err_lnum,
      col = err_col,
      severity = vim.diagnostic.severity.ERROR,
      source = "postman-json",
      message = tostring(err2),
    },
  })

  return false
end

---@param bufnr integer
---@param prefix string
---@param new_line string
local function replace_directive_line(bufnr, prefix, new_line)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for idx, line in ipairs(lines) do
    if line:match("^%s*$") then
      vim.api.nvim_buf_set_lines(bufnr, idx - 1, idx - 1, false, { new_line })
      return
    end
    if line:sub(1, #prefix) == prefix then
      vim.api.nvim_buf_set_lines(bufnr, idx - 1, idx, false, { new_line })
      return
    end
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { new_line })
end

---@param bufnr integer
---@param new_line string
local function append_directive_line(bufnr, new_line)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local insert_idx = 0
  for idx, line in ipairs(lines) do
    if line:match("^%s*$") then
      insert_idx = idx - 1
      break
    end
    local m = line:match("^(%a+)%s+.+$")
    if m and validate.ALLOWED_METHODS[m:upper()] then
      insert_idx = idx - 1
      break
    end
    insert_idx = idx
  end
  vim.api.nvim_buf_set_lines(bufnr, insert_idx, insert_idx, false, { new_line })
end

---@param bufnr integer
local function cycle_method(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for idx, line in ipairs(lines) do
    if line:match("^%s*$") then
      break
    end
    local m, rest = line:match("^(%a+)%s+(.+)$")
    if m and validate.ALLOWED_METHODS[m:upper()] then
      local upper = m:upper()
      local next_m = METHODS[1]
      for i, cand in ipairs(METHODS) do
        if cand == upper then
          next_m = METHODS[(i % #METHODS) + 1]
          break
        end
      end
      vim.api.nvim_buf_set_lines(bufnr, idx - 1, idx, false, { next_m .. " " .. rest })
      return
    end
  end
end

--- Switch Studio buffer body_mode programmatically or via UI cycling
---@param bufnr integer
---@param next_mode string
function M.set_body_mode(bufnr, next_mode)
  if not layout.is_valid_buf(bufnr) then
    return
  end
  local mode = tostring(next_mode or "none"):lower()
  if not VALID_BODY_MODES[mode] then
    return
  end

  local req, pos = M.parse_buffer(bufnr)
  replace_directive_line(bufnr, "# @body_mode ", "# @body_mode " .. mode)

  -- Re-read body_start_line after directive replacement
  local _, updated_pos = M.parse_buffer(bufnr)
  local body_start = updated_pos.body_start_line or pos.body_start_line
  local cur_body_lines = vim.api.nvim_buf_get_lines(bufnr, body_start, -1, false)
  local has_body = vim.trim(table.concat(cur_body_lines, "\n")) ~= ""

  if mode == "formdata" and not has_body then
    local meta = buffer_state[bufnr] and buffer_state[bufnr].req_meta or {}
    if type(meta.formdata) == "table" and #meta.formdata > 0 then
      local flines = {}
      for _, p in ipairs(meta.formdata) do
        if p.type == "file" then
          table.insert(flines, string.format("file: %s=%s", tostring(p.key), tostring(p.src or p.value or "")))
        else
          table.insert(flines, string.format("text: %s=%s", tostring(p.key), tostring(p.value or "")))
        end
      end
      vim.api.nvim_buf_set_lines(bufnr, body_start, -1, false, flines)
    else
      vim.api.nvim_buf_set_lines(bufnr, body_start, -1, false, {
        "# Format: text: key=value  |  file: key=/path/to/file",
      })
    end
  elseif mode == "urlencoded" and not has_body then
    local meta = buffer_state[bufnr] and buffer_state[bufnr].req_meta or {}
    if type(meta.urlencoded) == "table" and #meta.urlencoded > 0 then
      local ulines = {}
      for _, p in ipairs(meta.urlencoded) do
        table.insert(ulines, string.format("%s=%s", tostring(p.key), tostring(p.value or "")))
      end
      vim.api.nvim_buf_set_lines(bufnr, body_start, -1, false, ulines)
    else
      vim.api.nvim_buf_set_lines(bufnr, body_start, -1, false, {
        "# Format: key=value (one per line)",
      })
    end
  elseif mode == "json" and req.body_mode ~= "json" then
    local first = vim.trim(cur_body_lines[1] or "")
    if first:match("^# Format:") then
      vim.api.nvim_buf_set_lines(bufnr, body_start, -1, false, { "{", '  "key": "value"', "}" })
    end
  elseif mode == "none" then
    local first = vim.trim(cur_body_lines[1] or "")
    if first:match("^# Format:") then
      vim.api.nvim_buf_set_lines(bufnr, body_start, -1, false, {})
    end
  end

  M.validate_json_diagnostics(bufnr)
end

---@param bufnr integer
local function cycle_body_mode(bufnr)
  local req = M.parse_buffer(bufnr)
  local cur = req.body_mode or "json"
  local next_mode = BODY_MODES[1]
  for i, bm in ipairs(BODY_MODES) do
    if bm == cur then
      next_mode = BODY_MODES[(i % #BODY_MODES) + 1]
      break
    end
  end
  M.set_body_mode(bufnr, next_mode)
end

--- Add an extraction rule directive to the Studio buffer
---@param bufnr integer
---@param rule { path: string, var: string, scope?: "runtime"|"env", confirm_persist?: boolean }
function M.add_extract_rule(bufnr, rule)
  if not layout.is_valid_buf(bufnr) or type(rule) ~= "table" then
    return
  end
  append_directive_line(bufnr, format_extract_directive(rule))
  if buffer_state[bufnr] and buffer_state[bufnr].req_meta then
    local existing = buffer_state[bufnr].req_meta.extract
    if type(existing) ~= "table" then
      existing = {}
      buffer_state[bufnr].req_meta.extract = existing
    end
    table.insert(existing, vim.deepcopy(rule))
  end
end

--- Replace or clear all `@extract` directives in the Studio buffer
---@param bufnr integer
---@param rules table[]|nil
function M.set_extractions(bufnr, rules)
  if not layout.is_valid_buf(bufnr) then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local header_end = #lines
  for idx, line in ipairs(lines) do
    if line:match("^%s*$") then
      header_end = idx - 1
      break
    end
  end
  for i = header_end, 1, -1 do
    if lines[i]:match("^#%s*@extract$") or lines[i]:match("^#%s*@extract%s+") then
      vim.api.nvim_buf_set_lines(bufnr, i - 1, i, false, {})
    end
  end

  local normalized = {}
  if type(rules) == "table" then
    for _, rule in ipairs(rules) do
      if
        type(rule) == "table"
        and type(rule.path) == "string"
        and vim.trim(rule.path) ~= ""
        and type(rule.var) == "string"
        and vim.trim(rule.var) ~= ""
      then
        local scope = (rule.scope == "env" or rule.scope == "environment") and "env" or "runtime"
        local clean_rule = {
          path = vim.trim(rule.path),
          var = vim.trim(rule.var),
          scope = scope,
          confirm_persist = type(rule.confirm_persist) == "boolean" and rule.confirm_persist or nil,
        }
        table.insert(normalized, clean_rule)
        append_directive_line(bufnr, format_extract_directive(clean_rule))
      end
    end
  end

  if buffer_state[bufnr] and buffer_state[bufnr].req_meta then
    buffer_state[bufnr].req_meta.extract = vim.deepcopy(normalized)
  end
end

--- Set or clear `@next <request_id>` directive in the Studio buffer
---@param bufnr integer
---@param next_id string|nil
function M.set_next_request(bufnr, next_id)
  if not layout.is_valid_buf(bufnr) then
    return
  end
  local trimmed = type(next_id) == "string" and vim.trim(next_id) or ""
  if trimmed ~= "" then
    replace_directive_line(bufnr, "# @next", "# @next " .. trimmed)
    if buffer_state[bufnr] and buffer_state[bufnr].req_meta then
      buffer_state[bufnr].req_meta.next_request_id = trimmed
    end
  else
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local header_end = #lines
    for idx, line in ipairs(lines) do
      if line:match("^%s*$") then
        header_end = idx - 1
        break
      end
    end
    for i = header_end, 1, -1 do
      if lines[i]:match("^#%s*@next$") or lines[i]:match("^#%s*@next%s+") then
        vim.api.nvim_buf_set_lines(bufnr, i - 1, i, false, {})
      end
    end
    if buffer_state[bufnr] and buffer_state[bufnr].req_meta then
      buffer_state[bufnr].req_meta.next_request_id = nil
    end
  end
end

---@param bufnr integer
local function prompt_extract_rule(bufnr)
  vim.ui.input({ prompt = "JSONPath to extract (e.g. data.token): ", default = "token" }, function(path)
    if not path or vim.trim(path) == "" or not layout.is_valid_buf(bufnr) then
      return
    end
    local default_var = vim.trim(path):match("[^%.%[%]]+$") or "token"
    vim.ui.input({ prompt = "Target variable name: ", default = default_var }, function(var)
      if not var or vim.trim(var) == "" or not layout.is_valid_buf(bufnr) then
        return
      end
      vim.ui.select({ "runtime", "env" }, { prompt = "Target variable scope:" }, function(scope)
        if not scope or not layout.is_valid_buf(bufnr) then
          return
        end
        if scope == "env" then
          vim.ui.select(
            { "No (require confirm_persist later)", "Yes (confirm persist to env file)" },
            { prompt = "Confirm writing extracted value to environment file on disk?" },
            function(confirm_choice)
              if not confirm_choice or not layout.is_valid_buf(bufnr) then
                return
              end
              M.add_extract_rule(bufnr, {
                path = vim.trim(path),
                var = vim.trim(var),
                scope = "env",
                confirm_persist = confirm_choice:sub(1, 3) == "Yes",
              })
            end
          )
        else
          M.add_extract_rule(bufnr, {
            path = vim.trim(path),
            var = vim.trim(var),
            scope = "runtime",
          })
        end
      end)
    end)
  end)
end

---@param bufnr integer
local function prompt_next_request(bufnr)
  local col = select(1, collection.get_active())
  local items = {
    { label = "(Clear @next follow-up request)", id = nil },
  }
  if col and type(col.requests) == "table" then
    for _, r in ipairs(col.requests) do
      table.insert(items, {
        label = string.format(
          "[%s] %s (%s)",
          tostring(r.method or "GET"),
          tostring(r.name or ""),
          tostring(r.id or "")
        ),
        id = r.id,
      })
    end
  end

  if #items == 1 then
    vim.ui.input({ prompt = "Next Request ID (empty to clear): " }, function(val)
      if val == nil or not layout.is_valid_buf(bufnr) then
        return
      end
      M.set_next_request(bufnr, val)
    end)
    return
  end

  vim.ui.select(items, {
    prompt = "Select Follow-Up Request (@next):",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if not choice or not layout.is_valid_buf(bufnr) then
      return
    end
    M.set_next_request(bufnr, choice.id)
  end)
end

---@param bufnr integer
local function configure_auth(bufnr)
  local choices = {
    { label = "inherit (from Folder / Collection)", type = "inherit" },
    { label = "noauth (disable authentication)", type = "noauth" },
    { label = "bearer (Bearer Token)", type = "bearer" },
    { label = "basic (Username + Password)", type = "basic" },
    { label = "apikey (Header)", type = "apikey_header" },
    { label = "apikey (Query Param)", type = "apikey_query" },
  }

  vim.ui.select(choices, {
    prompt = "Select Request Authentication:",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if not choice or not layout.is_valid_buf(bufnr) then
      return
    end
    if choice.type == "inherit" or choice.type == "noauth" then
      replace_directive_line(bufnr, "# @auth ", "# @auth " .. choice.type)
      return
    elseif choice.type == "bearer" then
      vim.ui.input({ prompt = "Bearer Token: ", default = "{{token}}" }, function(tok)
        if tok == nil or not layout.is_valid_buf(bufnr) then
          return
        end
        replace_directive_line(bufnr, "# @auth ", format_auth_directive({ type = "bearer", bearer = { token = tok } }))
      end)
    elseif choice.type == "basic" then
      vim.ui.input({ prompt = "Basic Username: " }, function(user)
        if user == nil or not layout.is_valid_buf(bufnr) then
          return
        end
        vim.ui.input({ prompt = "Basic Password: " }, function(pass)
          if pass == nil or not layout.is_valid_buf(bufnr) then
            return
          end
          replace_directive_line(
            bufnr,
            "# @auth ",
            format_auth_directive({ type = "basic", basic = { username = user, password = pass } })
          )
        end)
      end)
    elseif choice.type == "apikey_header" or choice.type == "apikey_query" then
      local target = (choice.type == "apikey_query") and "query" or "header"
      vim.ui.input({ prompt = "API Key Name: ", default = "X-API-Key" }, function(k)
        if not k or k == "" or not layout.is_valid_buf(bufnr) then
          return
        end
        vim.ui.input({ prompt = "API Key Value: ", default = "{{api_key}}" }, function(v)
          if v == nil or not layout.is_valid_buf(bufnr) then
            return
          end
          replace_directive_line(
            bufnr,
            "# @auth ",
            format_auth_directive({ type = "apikey", apikey = { target = target, key = k, value = v } })
          )
        end)
      end)
    end
  end)
end

---@param bufnr integer
local function format_json_body(bufnr)
  local req, pos = M.parse_buffer(bufnr)
  if not req.body or vim.trim(req.body) == "" then
    return
  end
  local cfg = config.get()
  local formatted, ok, err = json.pretty_format(req.body, {
    max_bytes = (cfg.ui and cfg.ui.max_pretty_bytes) or 524288,
  })
  if not ok then
    vim.notify("Cannot format JSON: " .. tostring(err), vim.log.levels.WARN, { title = "Postman Studio" })
    return
  end
  local new_lines = vim.split(formatted, "\n", { plain = true })
  vim.api.nvim_buf_set_lines(bufnr, pos.body_start_line, -1, false, new_lines)
  M.validate_json_diagnostics(bufnr)
end

---@param req table
---@return table, table[]
local function resolve_exec_context(req)
  local col = select(1, collection.get_active())
  local ancestors = {}
  if col and type(req.id) == "string" and req.id ~= "" then
    local _, found_anc = collection.get_request(req.id)
    ancestors = found_anc
  end
  return col, ancestors
end

--- Execute the request defined in the Studio buffer via injected callback or `runner.execute`
---@param bufnr integer
---@return table|nil
function M.send(bufnr)
  if not layout.is_valid_buf(bufnr) then
    return nil
  end
  local req = M.parse_buffer(bufnr)
  local col, ancestors = resolve_exec_context(req)
  local resolved_auth = auth.resolve(req, ancestors, col)
  if resolved_auth and resolved_auth.type and not req.auth then
    req.auth = resolved_auth
  end

  local exec_opts = {
    collection = col,
    ancestors = ancestors,
    callback = function(resp, err)
      if buffer_state[bufnr] then
        buffer_state[bufnr].active_handle = nil
      end
      if err then
        vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Postman Studio" })
      elseif type(callbacks.on_render_response) == "function" then
        callbacks.on_render_response(resp)
      end
    end,
  }

  local handle
  if type(callbacks.on_execute) == "function" then
    handle = callbacks.on_execute(req, exec_opts)
  else
    handle = runner.execute(req, exec_opts)
  end

  if buffer_state[bufnr] then
    buffer_state[bufnr].active_handle = handle
  end
  return handle
end

--- Execute single-chain follow-up requests starting from the Studio buffer request
---@param bufnr integer
---@return table|nil
function M.send_chain(bufnr)
  if not layout.is_valid_buf(bufnr) then
    return nil
  end
  local req = M.parse_buffer(bufnr)
  local col, ancestors = resolve_exec_context(req)

  local exec_opts = {
    collection = col,
    ancestors = ancestors,
    resolve_request = collection.get_request,
  }

  local cb = function(resp, err, responses)
    if buffer_state[bufnr] then
      buffer_state[bufnr].active_handle = nil
    end
    if err then
      vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Postman Chain" })
    elseif resp and type(callbacks.on_render_response) == "function" then
      callbacks.on_render_response(resp)
      if type(responses) == "table" and #responses > 1 then
        vim.notify(
          string.format("Completed request chain (%d step(s))", #responses),
          vim.log.levels.INFO,
          { title = "Postman Chain" }
        )
      end
    end
  end

  local handle
  if type(callbacks.on_execute_chain) == "function" then
    handle = callbacks.on_execute_chain(req, exec_opts, cb)
  else
    handle = runner.execute_chain(req, exec_opts, cb)
  end

  if buffer_state[bufnr] then
    buffer_state[bufnr].active_handle = handle
  end
  return handle
end

--- Cancel active request started from Studio (or all active requests)
---@param bufnr? integer
---@return boolean
function M.cancel(bufnr)
  local st = bufnr and buffer_state[bufnr] or nil
  local handle = st and st.active_handle or nil
  local cancelled = false
  if type(callbacks.on_cancel) == "function" then
    cancelled = callbacks.on_cancel(handle and handle.id or nil) == true
  elseif handle and type(handle.cancel) == "function" then
    cancelled = handle.cancel() == true
  else
    cancelled = runner.cancel() == true
  end

  if st then
    st.active_handle = nil
  end

  if cancelled then
    vim.notify("Cancelled active Postman request", vim.log.levels.INFO, { title = "Postman Studio" })
  else
    vim.notify("No active Postman request to cancel", vim.log.levels.INFO, { title = "Postman Studio" })
  end
  return cancelled
end

--- Save/update the current Studio request into the active collection
---@param bufnr integer
---@return table|nil, string|nil
function M.save(bufnr)
  if not layout.is_valid_buf(bufnr) then
    return nil, "Invalid Studio buffer"
  end

  local req = M.parse_buffer(bufnr)
  local save_req = vim.deepcopy(req)
  save_req.extract = req.extract or {}
  save_req.next_request_id = req.next_request_id or ""

  if type(callbacks.on_save_request) == "function" then
    local saved, err = callbacks.on_save_request(save_req)
    if saved then
      if buffer_state[bufnr] and buffer_state[bufnr].req_meta then
        buffer_state[bufnr].req_meta.id = saved.id
        buffer_state[bufnr].req_meta.name = saved.name
        buffer_state[bufnr].req_meta.extract = vim.deepcopy(saved.extract or req.extract or {})
        buffer_state[bufnr].req_meta.next_request_id = saved.next_request_id
      end
      vim.bo[bufnr].modified = false
    end
    return saved, err
  end

  local col = select(1, collection.get_active())
  if not col then
    col = collection.new_collection("Postman Collection")
  end

  local existing = (type(save_req.id) == "string" and save_req.id ~= "") and collection.get_request(save_req.id) or nil
  local saved, err
  if existing then
    saved, err = collection.update_request(save_req.id, save_req)
  else
    saved, err = collection.create_request(save_req)
  end

  if not saved then
    vim.notify("Failed to save request: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Studio" })
    return nil, err
  end

  if buffer_state[bufnr] and buffer_state[bufnr].req_meta then
    buffer_state[bufnr].req_meta.id = saved.id
    buffer_state[bufnr].req_meta.name = saved.name
    buffer_state[bufnr].req_meta.extract = vim.deepcopy(saved.extract or req.extract or {})
    buffer_state[bufnr].req_meta.next_request_id = saved.next_request_id
  end
  vim.bo[bufnr].modified = false
  vim.notify(
    "Saved request '" .. tostring(saved.name) .. "' to collection",
    vim.log.levels.INFO,
    { title = "Postman Studio" }
  )
  return saved, nil
end

--- Duplicate the current Studio request in collection (or in-memory) and open the duplicate
---@param bufnr integer
---@return table|nil, string|nil
function M.duplicate(bufnr)
  if not layout.is_valid_buf(bufnr) then
    return nil, "Invalid Studio buffer"
  end

  local req = M.parse_buffer(bufnr)
  if type(callbacks.on_duplicate_request) == "function" then
    return callbacks.on_duplicate_request(req)
  end

  local col = select(1, collection.get_active())
  if col and type(req.id) == "string" and req.id ~= "" and collection.get_request(req.id) then
    local dup, err = collection.duplicate_request(req.id)
    if not dup then
      vim.notify("Failed to duplicate request: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Studio" })
      return nil, err
    end
    vim.notify("Duplicated request '" .. tostring(dup.name) .. "'", vim.log.levels.INFO, { title = "Postman Studio" })
    M.open(dup, { reuse = true })
    return dup, nil
  end

  local dup = vim.deepcopy(req)
  dup.id = nil
  dup.name = tostring(req.name or "Request") .. " (Copy)"
  if col then
    local created, err = collection.create_request(dup)
    if created then
      vim.notify(
        "Duplicated request '" .. tostring(created.name) .. "'",
        vim.log.levels.INFO,
        { title = "Postman Studio" }
      )
      M.open(created, { reuse = true })
      return created, nil
    end
    return nil, err
  end

  M.open(dup, { reuse = true })
  return dup, nil
end

--- Open or update the Request Builder / Studio panel
---@param req? table
---@param opts? table
---@return integer, integer
function M.open(req, opts)
  opts = opts or {}
  local target_req = vim.deepcopy(req or runner.last_request or default_request())
  local cfg = config.get()

  local bufnr, winid, resolved = layout.open_panel("studio", {
    layout = opts.layout,
    columns = opts.columns,
    lines = opts.lines,
    split_dir = opts.split_dir or "left",
    width = opts.width,
    height = opts.height,
    width_ratio = opts.width_ratio or 0.48,
    height_ratio = opts.height_ratio or 0.44,
    title = opts.title or " Postman Request Studio ",
    name = "[Postman Request Studio]",
    filetype = "http",
    modifiable = true,
    wrap = true,
    number = true,
    enter = opts.enter ~= false,
    on_wipe = function(wiped_buf)
      local st = buffer_state[wiped_buf]
      if st and st.augroup then
        pcall(vim.api.nvim_del_augroup_by_id, st.augroup)
      end
      buffer_state[wiped_buf] = nil
      pcall(vim.diagnostic.reset, DIAG_NS, wiped_buf)
      treesitter.detach(wiped_buf)
    end,
  })

  buffer_state[bufnr] = buffer_state[bufnr] or {}
  buffer_state[bufnr].req_meta = {
    id = target_req.id,
    name = target_req.name,
    auth = target_req.auth,
    urlencoded = target_req.urlencoded,
    formdata = target_req.formdata,
    extract = target_req.extract,
    next_request_id = target_req.next_request_id,
    insecure = target_req.insecure,
  }

  local lines = build_buffer_lines(target_req)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modified = false

  local text_len = #table.concat(lines, "\n")
  if cfg.ui and cfg.ui.treesitter and cfg.ui.treesitter.enabled ~= false then
    treesitter.attach(bufnr, "http", text_len)
  end

  local tls_warn = ((cfg.tls and cfg.tls.insecure == true) or target_req.insecure == true)
      and "  %#DiagnosticWarn#[TLS INSECURE]%*"
    or ""
  local winbar_text = string.format(
    "%%#Title# Request Studio %%*│ %%#TabLine#%s%%*%s │ <C-s> Send │ gC Chain │ X Cancel │ gs Save │ gd Dup │ q Close",
    layout.escape_statusline(env.active_env_name or "No Env"),
    tls_warn
  )
  layout.set_winbar(winid, winbar_text)

  -- Live JSON diagnostics & header autocompletion autocmds using `{ buf = bufnr }`
  if buffer_state[bufnr].augroup then
    pcall(vim.api.nvim_del_augroup_by_id, buffer_state[bufnr].augroup)
  end
  local augroup = vim.api.nvim_create_augroup("PostmanStudioDiag_" .. bufnr, { clear = true })
  buffer_state[bufnr].augroup = augroup

  vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
    group = augroup,
    buf = bufnr,
    callback = function()
      M.validate_json_diagnostics(bufnr)
    end,
  })

  vim.api.nvim_create_autocmd("TextChangedI", {
    group = augroup,
    buf = bufnr,
    callback = function()
      M._complete_headers_in_insert(bufnr, false)
    end,
  })

  vim.keymap.set("i", "<C-x><C-o>", function()
    M._complete_headers_in_insert(bufnr, true)
  end, { buf = bufnr, silent = true, desc = "Postman: Complete HTTP header or directive" })

  M.validate_json_diagnostics(bufnr)

  layout.set_keymaps(bufnr, {
    {
      "n",
      "<C-s>",
      function()
        M.send(bufnr)
      end,
      "Send Request",
    },
    {
      "n",
      "<leader>r",
      function()
        M.send(bufnr)
      end,
      "Send Request",
    },
    {
      "n",
      "<C-c><C-c>",
      function()
        M.send(bufnr)
      end,
      "Send Request",
    },
    {
      "n",
      "gC",
      function()
        M.send_chain(bufnr)
      end,
      "Send Request Chain (@next)",
    },
    {
      "n",
      "X",
      function()
        M.cancel(bufnr)
      end,
      "Cancel Active Request",
    },
    {
      "n",
      "gm",
      function()
        cycle_method(bufnr)
      end,
      "Cycle HTTP Method",
    },
    {
      "n",
      "ga",
      function()
        configure_auth(bufnr)
      end,
      "Configure Request Auth",
    },
    {
      "n",
      "gb",
      function()
        cycle_body_mode(bufnr)
      end,
      "Cycle Body Mode",
    },
    {
      "n",
      "gf",
      function()
        format_json_body(bufnr)
      end,
      "Format JSON Body",
    },
    {
      "n",
      "gs",
      function()
        M.save(bufnr)
      end,
      "Save Request to Collection",
    },
    {
      "n",
      "gd",
      function()
        M.duplicate(bufnr)
      end,
      "Duplicate Request",
    },
    {
      "n",
      "ge",
      function()
        prompt_extract_rule(bufnr)
      end,
      "Add JSONPath Extraction Rule",
    },
    {
      "n",
      "gn",
      function()
        prompt_next_request(bufnr)
      end,
      "Set Follow-Up Request (@next)",
    },
    {
      "n",
      "gl",
      function()
        if type(callbacks.on_layout_change) == "function" then
          callbacks.on_layout_change()
        else
          local next_l = layout.cycle_layout()
          vim.notify("Workspace layout: " .. tostring(next_l), vim.log.levels.INFO, { title = "Postman Layout" })
        end
      end,
      "Cycle Workspace Layout",
    },
    {
      "n",
      "q",
      function()
        layout.close_panel("studio")
      end,
      "Close Studio",
    },
  })

  if resolved.mode == "float" and opts.enter ~= false and layout.is_valid_win(winid) then
    vim.api.nvim_set_current_win(winid)
  end

  return bufnr, winid
end

local COMMON_HEADERS = {
  { word = "Accept: ", menu = "Header", info = "Media types acceptable for the response" },
  { word = "Accept-Encoding: ", menu = "Header", info = "Content encoding (gzip, deflate, br)" },
  { word = "Accept-Language: ", menu = "Header", info = "Preferred natural languages" },
  { word = "Authorization: ", menu = "Header", info = "Credentials (Bearer <token>, Basic <b64>)" },
  { word = "Cache-Control: ", menu = "Header", info = "Caching directives (no-cache, max-age)" },
  { word = "Connection: ", menu = "Header", info = "Connection options (keep-alive, close)" },
  { word = "Content-Type: ", menu = "Header", info = "Media type of the request body" },
  { word = "Cookie: ", menu = "Header", info = "HTTP cookies sent to the server" },
  { word = "If-Match: ", menu = "Header", info = "Conditional request ETag match" },
  { word = "If-None-Match: ", menu = "Header", info = "Conditional request ETag non-match" },
  { word = "Origin: ", menu = "Header", info = "Origin of the cross-site request" },
  { word = "Referer: ", menu = "Header", info = "Address of the previous web page" },
  { word = "User-Agent: ", menu = "Header", info = "Client user agent string" },
  { word = "X-API-Key: ", menu = "Header", info = "Custom API key header" },
  { word = "X-Requested-With: ", menu = "Header", info = "Identifies Ajax/XHR requests" },
  { word = "X-Request-ID: ", menu = "Header", info = "Request correlation identifier" },
}

local HEADER_VALUES = {
  ["content-type"] = {
    { word = "application/json", menu = "Content-Type" },
    { word = "application/x-www-form-urlencoded", menu = "Content-Type" },
    { word = "multipart/form-data", menu = "Content-Type" },
    { word = "text/plain", menu = "Content-Type" },
    { word = "application/xml", menu = "Content-Type" },
  },
  ["accept"] = {
    { word = "application/json", menu = "Accept" },
    { word = "*/*", menu = "Accept" },
    { word = "text/plain", menu = "Accept" },
    { word = "application/xml", menu = "Accept" },
  },
  ["authorization"] = {
    { word = "Bearer ", menu = "Auth" },
    { word = "Basic ", menu = "Auth" },
  },
  ["cache-control"] = {
    { word = "no-cache", menu = "Cache" },
    { word = "no-store", menu = "Cache" },
    { word = "max-age=0", menu = "Cache" },
  },
  ["accept-encoding"] = {
    { word = "gzip, deflate, br", menu = "Encoding" },
  },
  ["connection"] = {
    { word = "keep-alive", menu = "Connection" },
    { word = "close", menu = "Connection" },
  },
  ["x-requested-with"] = {
    { word = "XMLHttpRequest", menu = "XHR" },
  },
}

local DIRECTIVE_SUGGESTIONS = {
  {
    word = "@auth ",
    menu = "Directive",
    info = "inherit | noauth | bearer <tok> | basic <u> <p> | apikey <target> <key> <val>",
  },
  { word = "@body_mode ", menu = "Directive", info = "json | raw | none | urlencoded | formdata" },
  { word = "@extract ", menu = "Directive", info = "<json.path> -> <var_name> [runtime|env]" },
  { word = "@next ", menu = "Directive", info = "<follow_up_request_id>" },
}

--- Determine whether cursor `(lnum, col)` is in headers or directives section
---@param bufnr integer
---@param lnum integer 1-based
---@param col integer 0-based
---@return "header_name"|"header_value"|"directive"|"other", integer, string|nil
local function detect_completion_context(bufnr, lnum, col)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, lnum, false)
  local cur_line = lines[lnum] or ""
  local before = cur_line:sub(1, col)

  local saw_method = false
  for i = 1, lnum - 1 do
    local l = lines[i]
    if l:match("^%s*$") then
      return "other", -3, nil
    end
    local m = l:match("^(%a+)%s+.+$")
    if m and validate.ALLOWED_METHODS[m:upper()] then
      saw_method = true
    end
  end

  if before:match("^#%s*@[%w_]*$") then
    local at_idx = before:find("@[%w_]*$")
    return "directive", (at_idx and (at_idx - 1) or -3), nil
  end

  if not saw_method or cur_line:match("^#") or cur_line:match("^//") or cur_line:match("^%s*$") then
    return "other", -3, nil
  end

  local hkey, sep = before:match("^([%w_%-%.]+)(:%s*)")
  if hkey and sep then
    return "header_value", #hkey + #sep, hkey:lower()
  end

  return "header_name", 0, nil
end

---@param items table[]
---@param prefix string
---@return table[]
local function filter_completion_items(items, prefix)
  local p = tostring(prefix or ""):lower()
  local out = {}
  for _, item in ipairs(items) do
    if p == "" or item.word:lower():sub(1, #p) == p then
      table.insert(out, item)
    end
  end
  return out
end

--- Trigger lightweight header/directive completion popup while typing in Request Studio
---@param bufnr integer
---@param force? boolean
function M._complete_headers_in_insert(bufnr, force)
  if not layout.is_valid_buf(bufnr) or vim.api.nvim_get_current_buf() ~= bufnr then
    return
  end
  if vim.api.nvim_get_mode().mode:sub(1, 1) ~= "i" or vim.fn.pumvisible() ~= 0 then
    return
  end

  local pos = vim.api.nvim_win_get_cursor(0)
  local ctx, start_col, hkey = detect_completion_context(bufnr, pos[1], pos[2])
  if ctx == "other" or start_col < 0 then
    return
  end

  local line = vim.api.nvim_buf_get_lines(bufnr, pos[1] - 1, pos[1], false)[1] or ""
  local base = line:sub(start_col + 1, pos[2])
  local items = {}

  if ctx == "header_name" and (force or #base >= 1) then
    items = filter_completion_items(COMMON_HEADERS, base)
  elseif ctx == "header_value" then
    local vals = HEADER_VALUES[hkey or ""]
    if vals then
      items = filter_completion_items(vals, base)
    end
  elseif ctx == "directive" then
    items = filter_completion_items(DIRECTIVE_SUGGESTIONS, base)
  end

  if #items > 0 then
    vim.fn.complete(start_col + 1, items)
  end
end

--- Close the Request Studio panel
function M.close()
  layout.close_panel("studio")
end

return M
