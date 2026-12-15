-- =============================================================================
-- lua/posting/completion.lua
-- Isolated, context-aware completion & suggestions for Posting buffers only
-- =============================================================================

local state = require("posting.state")
local environments = require("posting.core.environments")
local config = require("posting.config")

local M = {}

M.HEADER_NAMES = {
  "Authorization",
  "Content-Type",
  "Accept",
  "User-Agent",
  "Cache-Control",
  "Cookie",
  "Set-Cookie",
  "Host",
  "Origin",
  "Referer",
  "X-Request-ID",
  "X-API-Key",
  "Accept-Encoding",
  "Accept-Language",
  "X-Correlation-ID",
}

M.HEADER_VALUES = {
  ["content-type"] = {
    "application/json",
    "application/xml",
    "text/plain",
    "multipart/form-data",
    "application/x-www-form-urlencoded",
    "text/html",
  },
  ["accept"] = {
    "application/json",
    "text/html",
    "*/*",
    "application/xml",
    "text/plain",
  },
  ["authorization"] = {
    "Bearer ",
    "Basic ",
  },
  ["cache-control"] = {
    "no-cache",
    "no-store",
    "max-age=0",
    "must-revalidate",
  },
}

M.HTTP_METHODS = { "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS" }
M.AUTH_TYPES = { "none", "bearer", "basic", "custom" }
M.BODY_CONTENT_TYPES = { "application/json", "text/plain", "application/xml", "text/html", "multipart/form-data" }
M.COMMON_OPTIONS = { "follow_redirects", "verify_ssl", "substitute_variables", "timeout", "proxy" }

local custom_header_history = {}
local cmp_registered = false

---@param name string
function M.record_custom_header(name)
  if type(name) == "string" and name ~= "" then
    custom_header_history[name] = true
  end
end

---@return string[]
function M.get_header_names()
  local seen = {}
  local out = {}
  for _, h in ipairs(M.HEADER_NAMES) do
    seen[h:lower()] = true
    table.insert(out, h)
  end
  -- Include headers from active request & recorded custom headers
  local req = state.active_request()
  for _, h in ipairs(req.headers or {}) do
    if h.name and h.name ~= "" and not seen[h.name:lower()] then
      seen[h.name:lower()] = true
      table.insert(out, h.name)
    end
  end
  for h, _ in pairs(custom_header_history) do
    if not seen[h:lower()] then
      seen[h:lower()] = true
      table.insert(out, h)
    end
  end
  return out
end

---@param header_name string
---@return string[]
function M.get_header_values(header_name)
  local key = tostring(header_name or ""):lower()
  local vals = M.HEADER_VALUES[key]
  if vals then
    return vim.deepcopy(vals)
  end
  return {}
end

---@return string[]
function M.get_variable_completions()
  local st = state.get()
  local cfg = config.get()
  local resolved = environments.resolve_all(st.collection_dir, st.active_env, st.session_vars, cfg.use_host_environment)
  local out = { "${$uuid}", "${$timestamp}" }
  local keys = vim.tbl_keys(resolved)
  table.sort(keys)
  for _, k in ipairs(keys) do
    table.insert(out, "${" .. k .. "}")
  end
  return out
end

---@param bufnr integer
---@param base string
---@return table[]
function M.get_items_for_buffer(bufnr, base)
  local items = {}
  local prefix = tostring(base or ""):lower()
  local bname = vim.api.nvim_buf_get_name(bufnr)

  local candidates = {}
  if bname:match("posting://url/") then
    for _, v in ipairs(M.get_variable_completions()) do
      table.insert(candidates, { word = v, menu = "[Posting Var]" })
    end
    for _, u in ipairs({ "https://", "http://localhost:", "http://" }) do
      table.insert(candidates, { word = u, menu = "[URL]" })
    end
  elseif bname:match("posting://request/") then
    local st = state.get()
    if st.request_tab == "body" then
      for _, v in ipairs(M.get_variable_completions()) do
        table.insert(candidates, { word = v, menu = "[Posting Var]" })
      end
    elseif st.request_tab == "headers" then
      for _, h in ipairs(M.get_header_names()) do
        table.insert(candidates, { word = h, menu = "[HTTP Header]" })
      end
    elseif st.request_tab == "query" or st.request_tab == "path" then
      for _, v in ipairs(M.get_variable_completions()) do
        table.insert(candidates, { word = v, menu = "[Posting Var]" })
      end
    end
  end

  for _, c in ipairs(candidates) do
    if prefix == "" or c.word:lower():find(prefix, 1, true) then
      table.insert(items, c)
    end
  end
  return items
end

--- Native omnifunc for Posting buffers
function _G.PostingComplete(findstart, base)
  local bufnr = vim.api.nvim_get_current_buf()
  if findstart == 1 then
    local line = vim.api.nvim_get_current_line()
    local col = vim.api.nvim_win_get_cursor(0)[2]
    local start = col
    while start > 0 do
      local ch = line:sub(start, start)
      if ch:match("[%s\"'=,;]") then
        break
      end
      start = start - 1
    end
    return start
  end
  return M.get_items_for_buffer(bufnr, base)
end

--- Register isolated nvim-cmp source (if nvim-cmp is installed) and attach to buffer
---@param bufnr integer
---@param allow_cmp boolean
function M.attach_buffer(bufnr, allow_cmp)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  vim.bo[bufnr].complete = ""
  vim.bo[bufnr].completefunc = ""
  vim.bo[bufnr].omnifunc = allow_cmp and "v:lua.PostingComplete" or ""

  local ok_cmp, cmp = pcall(require, "cmp")
  if not ok_cmp or not cmp then
    vim.b[bufnr].cmp_enabled = false
    return
  end

  if not cmp_registered and cmp.register_source then
    cmp_registered = true
    local source = {}
    function source:is_available()
      local name = vim.api.nvim_buf_get_name(0)
      return name:match("^posting://") ~= nil
    end
    function source:complete(params, callback)
      local bufnr_cur = vim.api.nvim_get_current_buf()
      local cur_before = params.context.cursor_before_line or ""
      local base = cur_before:match("([%w%$_%-%{%}%.:/]+)$") or ""
      local raw_items = M.get_items_for_buffer(bufnr_cur, base)
      local cmp_items = {}
      for _, it in ipairs(raw_items) do
        table.insert(cmp_items, {
          label = it.word,
          detail = it.menu,
        })
      end
      callback({ items = cmp_items, isIncomplete = false })
    end
    pcall(cmp.register_source, "posting", source)
  end

  if allow_cmp and cmp.setup and cmp.setup.buffer then
    vim.b[bufnr].cmp_enabled = true
    vim.api.nvim_buf_call(bufnr, function()
      pcall(cmp.setup.buffer, {
        enabled = true,
        sources = { { name = "posting" } },
      })
    end)
  else
    vim.b[bufnr].cmp_enabled = false
    vim.api.nvim_buf_call(bufnr, function()
      pcall(cmp.setup.buffer, { enabled = false, sources = {} })
    end)
  end
end

return M
