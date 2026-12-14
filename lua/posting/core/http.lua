-- =============================================================================
-- lua/posting/core/http.lua
-- Asynchronous cURL executor using vim.system, response & timing parser
-- =============================================================================

local config = require("posting.config")
local variables = require("posting.core.variables")

local M = {}

local METRICS_SENTINEL = "\n__POSTING_METRICS__"
local seq_counter = 0
local active_jobs = {}
local active_temp_files = {}

local cleanup_group = vim.api.nvim_create_augroup("PostingHttpCleanup", { clear = true })
vim.api.nvim_create_autocmd("VimLeavePre", {
  group = cleanup_group,
  callback = function()
    for _, job in pairs(active_jobs) do
      job.cancelled = true
      if job.sys_obj then
        pcall(function()
          job.sys_obj:kill("sigterm")
        end)
        pcall(function()
          job.sys_obj:close()
        end)
      end
    end
    active_jobs = {}
    for path, _ in pairs(active_temp_files) do
      pcall(vim.uv.fs_unlink, path)
      active_temp_files[path] = nil
    end
  end,
})

---@param files string[]|nil
local function cleanup_temp_files(files)
  if type(files) ~= "table" then
    return
  end
  for _, path in ipairs(files) do
    if type(path) == "string" and path ~= "" then
      pcall(vim.uv.fs_unlink, path)
      active_temp_files[path] = nil
    end
  end
end

---@param data string
---@return string|nil, string|nil
local function write_secure_temp_file(data)
  local path = vim.fn.tempname()
  local fd, oerr = vim.uv.fs_open(path, "w", tonumber("600", 8))
  if not fd then
    return nil, "Failed to create temp file: " .. tostring(oerr)
  end
  local offset = 0
  local total = #data
  while offset < total do
    local chunk = offset == 0 and data or data:sub(offset + 1)
    local written, werr = vim.uv.fs_write(fd, chunk, -1)
    if not written then
      vim.uv.fs_close(fd)
      pcall(vim.uv.fs_unlink, path)
      return nil, "Failed to write temp file: " .. tostring(werr)
    end
    offset = offset + written
  end
  vim.uv.fs_close(fd)
  active_temp_files[path] = true
  return path, nil
end

--- Percent-encode a string per RFC 3986
---@param str string
---@return string
local function url_encode(str)
  return (tostring(str):gsub("([^%w%-_%.~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

--- Encode key/value pairs as `k=v&...`
---@param pairs_list table[]
---@return string
local function encode_urlencoded(pairs_list)
  local parts = {}
  for _, item in ipairs(pairs_list) do
    table.insert(parts, url_encode(item.name or "") .. "=" .. url_encode(item.value or ""))
  end
  return table.concat(parts, "&")
end

--- Case-insensitive header lookup
---@param headers_list table[]
---@param target_name string
---@return boolean
local function has_header(headers_list, target_name)
  local lower = target_name:lower()
  for _, h in ipairs(headers_list) do
    if type(h.name) == "string" and h.name:lower() == lower then
      return true
    end
  end
  return false
end

--- Remove a header by case-insensitive name
---@param headers_list table[]
---@param target_name string
local function remove_header(headers_list, target_name)
  local lower = target_name:lower()
  for i = #headers_list, 1, -1 do
    if type(headers_list[i].name) == "string" and headers_list[i].name:lower() == lower then
      table.remove(headers_list, i)
    end
  end
end

--- Replace `:param` and `{param}` in URL with substituted & encoded path_params
---@param url string
---@param path_params table[]
---@param sub fun(s: string): string
---@return string
local function apply_path_params(url, path_params, sub)
  if type(path_params) ~= "table" or #path_params == 0 then
    return url
  end
  local map = {}
  for _, p in ipairs(path_params) do
    if type(p) == "table" and p.name and p.name ~= "" then
      map[sub(tostring(p.name))] = url_encode(sub(tostring(p.value or "")))
    end
  end
  local base, rest = url:match("^([^%?#]*)(.*)$")
  base = base or url
  rest = rest or ""

  base = base:gsub("{([%a_][%w_%-]*)}", function(name)
    return map[name] or ("{" .. name .. "}")
  end)
  base = base:gsub("(/):([%a_][%w_]*)", function(slash, name)
    if map[name] then
      return slash .. map[name]
    end
    return slash .. ":" .. name
  end)
  return base .. rest
end

--- Append enabled query parameters to URL
---@param url string
---@param params table[]
---@param sub fun(s: string): string
---@return string
local function apply_query_params(url, params, sub)
  if type(params) ~= "table" or #params == 0 then
    return url
  end
  local active = {}
  for _, p in ipairs(params) do
    if type(p) == "table" and p.enabled ~= false and p.name and p.name ~= "" then
      table.insert(active, {
        name = sub(tostring(p.name)),
        value = sub(tostring(p.value or "")),
      })
    end
  end
  if #active == 0 then
    return url
  end
  local encoded = encode_urlencoded(active)
  local base_and_q, frag = url:match("^([^#]*)(#.*)$")
  if not base_and_q then
    base_and_q = url
    frag = ""
  end
  local sep = base_and_q:find("?", 1, true) and "&" or "?"
  if base_and_q:sub(-1) == "?" or base_and_q:sub(-1) == "&" then
    sep = ""
  end
  return base_and_q .. sep .. encoded .. frag
end

--- Parse HTTP header blocks and remaining body from `curl -i` stdout
---@param raw_output string
---@param method string
---@return table[], string
local function split_headers_and_body(raw_output, method)
  local hops = {}
  local pos = 1
  local len = #raw_output

  while pos <= len do
    -- Only treat block as HTTP header block if it starts with `HTTP/`
    if not raw_output:sub(pos, pos + 4):match("^HTTP/") then
      break
    end

    local sep_s, sep_e = raw_output:find("\r\n\r\n", pos, true)
    local lf_s, lf_e = raw_output:find("\n\n", pos, true)
    if lf_s and (not sep_s or lf_s < sep_s) then
      sep_s, sep_e = lf_s, lf_e
    end

    local block
    if sep_s then
      block = raw_output:sub(pos, sep_s - 1)
      pos = sep_e + 1
    else
      block = raw_output:sub(pos)
      pos = len + 1
    end

    local norm = block:gsub("\r\n", "\n")
    local status_line = ""
    local status_code = 0
    local status_text = ""
    local headers = {}

    for line in (norm .. "\n"):gmatch("([^\n]*)\n") do
      if line:match("^HTTP/") then
        status_line = line
        local code, text = line:match("^HTTP/[%d%.]+%s+(%d+)%s*(.*)$")
        status_code = tonumber(code) or 0
        status_text = vim.trim(text or "")
      else
        local hk, hv = line:match("^([^:%s]+)%s*:%s*(.*)$")
        if hk then
          table.insert(headers, { name = hk, value = hv })
        end
      end
    end

    table.insert(hops, {
      status = status_code,
      status_text = status_text,
      status_line = status_line,
      headers = headers,
    })

    -- Skip 100 Continue / 1xx informational headers and continue parsing next header block
    -- (also if followed redirects, next block will also start with HTTP/)
  end

  local raw_body = (method == "HEAD") and "" or raw_output:sub(pos)
  return hops, raw_body
end

--- Parse Set-Cookie headers into structured cookie objects
---@param headers table[]
---@return table[]
local function parse_set_cookies(headers)
  local cookies = {}
  for _, h in ipairs(headers or {}) do
    if type(h.name) == "string" and h.name:lower() == "set-cookie" and type(h.value) == "string" then
      local segments = vim.split(h.value, ";", { plain = true })
      local first = segments[1] or ""
      local eq = first:find("=", 1, true)
      if eq then
        local cname = vim.trim(first:sub(1, eq - 1))
        local cval = vim.trim(first:sub(eq + 1))
        if cname ~= "" then
          local cookie = {
            name = cname,
            value = cval,
            domain = nil,
            path = nil,
            expires = nil,
            http_only = false,
            secure = false,
            same_site = nil,
          }
          for i = 2, #segments do
            local attr = vim.trim(segments[i])
            if attr ~= "" then
              local aeq = attr:find("=", 1, true)
              if aeq then
                local ak = vim.trim(attr:sub(1, aeq - 1)):lower()
                local av = vim.trim(attr:sub(aeq + 1))
                if ak == "domain" then
                  cookie.domain = av
                elseif ak == "path" then
                  cookie.path = av
                elseif ak == "expires" then
                  cookie.expires = av
                elseif ak == "samesite" then
                  cookie.same_site = av
                end
              else
                local flag = attr:lower()
                if flag == "httponly" then
                  cookie.http_only = true
                elseif flag == "secure" then
                  cookie.secure = true
                end
              end
            end
          end
          table.insert(cookies, cookie)
        end
      end
    end
  end
  return cookies
end

--- Pretty-format JSON via python3 or jq if available, else return raw
---@param raw_body string
---@param max_bytes integer
---@return string
local function pretty_json_if_possible(raw_body, max_bytes)
  if #raw_body > max_bytes then
    return raw_body
  end
  if vim.fn.executable("jq") == 1 then
    local res = vim.system({ "jq", "." }, { stdin = raw_body, text = true }):wait()
    if res and res.code == 0 and res.stdout and res.stdout ~= "" then
      return (res.stdout:gsub("\n$", ""))
    end
  elseif vim.fn.executable("python3") == 1 then
    local res = vim.system(
      { "python3", "-c", "import sys,json; print(json.dumps(json.load(sys.stdin), indent=2, ensure_ascii=False))" },
      { stdin = raw_body, text = true }
    ):wait()
    if res and res.code == 0 and res.stdout and res.stdout ~= "" then
      return (res.stdout:gsub("\n$", ""))
    end
  end
  return raw_body
end

--- Cancel an in-flight HTTP request by job_id.
---@param job_id string|integer
---@return boolean
function M.cancel(job_id)
  local id = tostring(job_id or "")
  local job = active_jobs[id]
  if not job then
    return false
  end
  job.cancelled = true
  if job.sys_obj then
    pcall(function()
      job.sys_obj:kill("sigterm")
    end)
    pcall(function()
      job.sys_obj:close()
    end)
  end
  cleanup_temp_files(job.temp_files)
  active_jobs[id] = nil
  return true
end

--- Send an HTTP request asynchronously using `curl` via `vim.system`.
---@param req table Posting request table
---@param vars_map? table<string, string>
---@param on_done fun(resp: table|nil, err: string|nil)
---@return string job_id
function M.send(req, vars_map, on_done)
  on_done = type(on_done) == "function" and on_done or function() end

  local function fail_early(err_msg)
    vim.schedule(function()
      on_done({ error = err_msg }, err_msg)
    end)
    return "0"
  end

  if type(req) ~= "table" then
    return fail_early("Invalid request")
  end

  local opts = type(req.options) == "table" and req.options or {}
  local should_sub = opts.substitute_variables ~= false
  local function sub(s)
    if not should_sub then
      return tostring(s or "")
    end
    return variables.substitute(tostring(s or ""), vars_map)
  end

  local method = tostring(req.method or "GET"):upper()
  local url = sub(req.url or "")
  url = apply_path_params(url, req.path_params or {}, sub)
  url = apply_query_params(url, req.params or {}, sub)

  if vim.trim(url) == "" then
    return fail_early("Request URL is empty")
  end
  if not url:match("^https?://") then
    url = "http://" .. url
  end

  -- Build headers
  local headers = {}
  for _, h in ipairs(req.headers or {}) do
    if type(h) == "table" and h.enabled ~= false and h.name and h.name ~= "" then
      local hn = sub(h.name):gsub("[\r\n]", "")
      local hv = sub(h.value or ""):gsub("[\r\n]", "")
      table.insert(headers, { name = hn, value = hv })
    end
  end

  -- Apply auth
  local auth = type(req.auth) == "table" and req.auth or {}
  local auth_type = tostring(auth.type or "none"):lower()
  if auth_type == "bearer" and type(auth.bearer) == "table" then
    local tok = sub(auth.bearer.token or "")
    if tok ~= "" and not has_header(headers, "Authorization") then
      table.insert(headers, { name = "Authorization", value = "Bearer " .. tok })
    end
  elseif auth_type == "basic" and type(auth.basic) == "table" then
    local user = sub(auth.basic.username or "")
    local pass = sub(auth.basic.password or "")
    if (user ~= "" or pass ~= "") and not has_header(headers, "Authorization") then
      local encoded = vim.base64.encode(user .. ":" .. pass)
      table.insert(headers, { name = "Authorization", value = "Basic " .. encoded })
    end
  elseif auth_type == "custom" and type(auth.custom) == "table" then
    local ch = sub(auth.custom.header or ""):gsub("[\r\n]", "")
    local cv = sub(auth.custom.value or ""):gsub("[\r\n]", "")
    if ch ~= "" and not has_header(headers, ch) then
      table.insert(headers, { name = ch, value = cv })
    end
  end

  -- Build body
  local body_cfg = type(req.body) == "table" and req.body or {}
  local body_mode = tostring(body_cfg.mode or "none"):lower()
  local temp_files = {}
  local body_args = {}
  local can_send_body = (method ~= "GET" and method ~= "HEAD")

  if can_send_body and body_mode == "raw" then
    local raw_data = sub(body_cfg.raw or "")
    if raw_data ~= "" then
      local ct = sub(body_cfg.content_type or "application/json")
      if ct ~= "" and not has_header(headers, "Content-Type") then
        table.insert(headers, { name = "Content-Type", value = ct })
      end
      if #raw_data > 4096 or raw_data:sub(1, 1) == "@" or raw_data:find("%z") then
        local tpath, terr = write_secure_temp_file(raw_data)
        if not tpath then
          return fail_early(terr or "Failed to write body temp file")
        end
        table.insert(temp_files, tpath)
        table.insert(body_args, "--data-binary")
        table.insert(body_args, "@" .. tpath)
      else
        table.insert(body_args, "--data-binary")
        table.insert(body_args, raw_data)
      end
    end
  elseif can_send_body and body_mode == "urlencoded" then
    local pairs_list = {}
    for _, row in ipairs(body_cfg.form or {}) do
      if type(row) == "table" and row.enabled ~= false and row.name and row.name ~= "" then
        table.insert(pairs_list, { name = sub(row.name), value = sub(row.value or "") })
      end
    end
    local encoded = encode_urlencoded(pairs_list)
    if not has_header(headers, "Content-Type") then
      table.insert(headers, { name = "Content-Type", value = "application/x-www-form-urlencoded" })
    end
    table.insert(body_args, "--data-binary")
    table.insert(body_args, encoded)
  elseif can_send_body and body_mode == "form" then
    remove_header(headers, "Content-Type")
    for _, row in ipairs(body_cfg.form or {}) do
      if type(row) == "table" and row.enabled ~= false and row.name and row.name ~= "" then
        local k = sub(row.name)
        local v = sub(row.value or "")
        table.insert(body_args, "--form-string")
        table.insert(body_args, k .. "=" .. v)
      end
    end
  end

  local cfg = config.get()
  local timeout = tonumber(opts.timeout) or tonumber(cfg.timeout) or 30
  local follow_redirects = opts.follow_redirects ~= nil and opts.follow_redirects or (cfg.follow_redirects ~= false)
  local verify_ssl = opts.verify_ssl ~= nil and opts.verify_ssl or (cfg.verify_ssl ~= false)
  local proxy = sub(opts.proxy or cfg.proxy or "")

  local cmd = {
    "curl",
    "-sS",
    "-i",
    "--max-time",
    tostring(timeout),
    "-w",
    METRICS_SENTINEL .. "%{json}",
  }

  if method == "HEAD" then
    table.insert(cmd, "--head")
  else
    table.insert(cmd, "-X")
    table.insert(cmd, method)
  end

  if follow_redirects then
    table.insert(cmd, "-L")
    table.insert(cmd, "--max-redirs")
    table.insert(cmd, "10")
  end

  if not verify_ssl then
    table.insert(cmd, "-k")
  end

  if proxy ~= "" then
    table.insert(cmd, "--proxy")
    table.insert(cmd, proxy)
  end

  for _, h in ipairs(headers) do
    table.insert(cmd, "-H")
    table.insert(cmd, h.name .. ": " .. h.value)
  end

  for _, arg in ipairs(body_args) do
    table.insert(cmd, arg)
  end

  table.insert(cmd, "--")
  table.insert(cmd, url)

  seq_counter = seq_counter + 1
  local job_id = tostring(seq_counter)
  local job = {
    id = job_id,
    cancelled = false,
    sys_obj = nil,
    temp_files = temp_files,
  }
  active_jobs[job_id] = job

  local start_ns = vim.uv.hrtime()

  local ok_spawn, sys_or_err = pcall(vim.system, cmd, { text = false }, function(res)
    local fallback_ms = (vim.uv.hrtime() - start_ns) / 1e6

    vim.schedule(function()
      active_jobs[job_id] = nil
      cleanup_temp_files(job.temp_files)

      if job.cancelled then
        return
      end

      if res.code ~= 0 then
        local err_text = vim.trim((res.stderr and res.stderr ~= "") and res.stderr or "curl request failed")
        local err_msg = string.format("cURL error (%s): %s", tostring(res.code), err_text)
        on_done({ error = err_msg }, err_msg)
        return
      end

      local stdout = res.stdout or ""
      local metrics = {}
      local payload = stdout

      local sentinel_pos = stdout:find(METRICS_SENTINEL, 1, true)
      if sentinel_pos then
        payload = stdout:sub(1, sentinel_pos - 1)
        local json_str = stdout:sub(sentinel_pos + #METRICS_SENTINEL)
        local ok_j, decoded = pcall(vim.json.decode, json_str)
        if ok_j and type(decoded) == "table" then
          metrics = decoded
        end
      end

      local hops, raw_body = split_headers_and_body(payload, method)
      local final_hop = hops[#hops] or { status = 0, status_text = "", status_line = "", headers = {} }
      local redirects = {}
      for i = 1, math.max(0, #hops - 1) do
        table.insert(redirects, hops[i])
      end

      local resp_headers = final_hop.headers or {}
      local headers_map = {}
      for _, h in ipairs(resp_headers) do
        headers_map[h.name] = h.value
      end

      local cookies = parse_set_cookies(resp_headers)
      local ct = tostring(metrics.content_type or headers_map["Content-Type"] or headers_map["content-type"] or "")
      local is_json = ct:lower():find("json", 1, true) ~= nil or raw_body:match("^%s*[%{%[]") ~= nil

      local max_pretty = (cfg.response and cfg.response.max_pretty_bytes) or 524288
      local display_body = raw_body
      if is_json and (not cfg.response or cfg.response.pretty_json ~= false) then
        display_body = pretty_json_if_possible(raw_body, max_pretty)
      end

      local t_dns = tonumber(metrics.time_namelookup) or 0
      local t_conn = tonumber(metrics.time_connect) or 0
      local t_app = tonumber(metrics.time_appconnect) or 0
      local t_pre = tonumber(metrics.time_pretransfer) or 0
      local t_start = tonumber(metrics.time_starttransfer) or 0
      local t_total = tonumber(metrics.time_total) or (fallback_ms / 1000)

      local timings = {
        dns_ms = math.max(0, t_dns * 1000),
        connect_ms = math.max(0, (t_conn - t_dns) * 1000),
        tls_ms = t_app > 0 and math.max(0, (t_app - t_conn) * 1000) or 0,
        ttfb_ms = math.max(0, (t_start - t_pre) * 1000),
        transfer_ms = math.max(0, (t_total - t_start) * 1000),
        total_ms = math.max(0, t_total * 1000),
      }

      local status = tonumber(metrics.http_code) or final_hop.status or 0
      local size_bytes = tonumber(metrics.size_download) or #raw_body

      local resp = {
        status = math.floor(status),
        status_text = final_hop.status_text or "",
        headers = resp_headers,
        headers_map = headers_map,
        cookies = cookies,
        body = display_body,
        raw_body = raw_body,
        size_bytes = math.floor(size_bytes),
        duration_ms = timings.total_ms,
        timings = timings,
        redirects = redirects,
        redirect_count = tonumber(metrics.num_redirects) or #redirects,
        effective_url = metrics.url_effective or url,
        content_type = ct,
        error = nil,
      }

      on_done(resp, nil)
    end)
  end)

  if not ok_spawn then
    active_jobs[job_id] = nil
    cleanup_temp_files(temp_files)
    return fail_early("Failed to spawn curl: " .. tostring(sys_or_err))
  end

  job.sys_obj = sys_or_err
  return job_id
end

return M
