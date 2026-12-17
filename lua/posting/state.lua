-- =============================================================================
-- lua/posting/state.lua
-- Central reactive state for open tabs, active pane, layout, and requests
-- =============================================================================

local config = require("posting.config")

local M = {}

local next_id = 1
local function gen_id()
  local id = "req_" .. next_id
  next_id = next_id + 1
  return id
end

---@param overrides? table
---@return table
function M.new_request(overrides)
  local req = {
    id = gen_id(),
    name = "Untitled",
    file_path = nil,
    dirty = false,
    method = "GET",
    url = "",
    description = "",
    headers = {}, -- { { name = "", value = "", enabled = true } }
    params = {},  -- query params: { { name = "", value = "", enabled = true } }
    path_params = {}, -- { { name = "", value = "" } }
    body = {
      mode = "none", -- "none" | "raw" | "form" | "urlencoded"
      content_type = "application/json",
      raw = "",
      form = {}, -- { { name = "", value = "", enabled = true } }
    },
    auth = {
      type = "none", -- "none" | "bearer" | "basic" | "custom"
      bearer = { token = "" },
      basic = { username = "", password = "" },
      custom = { header = "X-API-Key", value = "" },
    },
    options = {
      follow_redirects = true,
      verify_ssl = true,
      substitute_variables = true,
      timeout = config.get().timeout or 30,
      proxy = "",
    },
    response = nil, -- last response object for this tab
    in_flight_id = nil, -- active curl request id if running
  }
  if overrides then
    req = vim.tbl_deep_extend("force", req, overrides)
  end
  return req
end

local state = {
  is_open = false,
  layout = "stacked", -- "stacked" | "side_by_side"
  show_sidebar = true,
  sidebar_tab = "requests", -- "requests" | "history"
  expanded_panel = nil, -- nil | "request" | "response"
  focused_pane = "url", -- "sidebar" | "url" | "request" | "response"
  request_tab = "headers", -- "headers" | "body" | "path" | "query" | "auth" | "info" | "options"
  response_tab = "body", -- "body" | "headers" | "cookies" | "trace"
  response_filter = "",
  tabs = {},
  active_tab_idx = 1,
  collection_dir = nil,
  collection_tree = {},
  sidebar_cursor_item = nil,
  history = {},
  active_env = "default",
  env_files = {},
  env_vars = {},
  session_vars = {},
}

function M.init()
  local cfg = config.get()
  state.layout = cfg.layout or "stacked"
  state.show_sidebar = cfg.show_sidebar ~= false
  if not state.collection_dir or state.collection_dir == "" then
    state.collection_dir = config.resolve_collection_dir()
  end
  if #state.tabs == 0 then
    table.insert(state.tabs, M.new_request())
    state.active_tab_idx = 1
  end
end

---@return table
function M.get()
  return state
end

---@return table
function M.active_request()
  if #state.tabs == 0 then
    table.insert(state.tabs, M.new_request())
    state.active_tab_idx = 1
  end
  if state.active_tab_idx < 1 or state.active_tab_idx > #state.tabs then
    state.active_tab_idx = 1
  end
  return state.tabs[state.active_tab_idx]
end

---@param req table
function M.open_tab(req)
  -- Reuse if already open by file_path
  if req.file_path then
    for i, t in ipairs(state.tabs) do
      if t.file_path == req.file_path then
        state.active_tab_idx = i
        return t
      end
    end
  end
  table.insert(state.tabs, req)
  state.active_tab_idx = #state.tabs
  return req
end

---@param idx? integer
function M.close_tab(idx)
  idx = idx or state.active_tab_idx
  if #state.tabs <= 1 then
    state.tabs[1] = M.new_request()
    state.active_tab_idx = 1
    return
  end
  table.remove(state.tabs, idx)
  if state.active_tab_idx > #state.tabs then
    state.active_tab_idx = #state.tabs
  end
end

---@param delta integer
function M.cycle_tab(delta)
  if #state.tabs <= 1 then
    return
  end
  state.active_tab_idx = ((state.active_tab_idx - 1 + delta) % #state.tabs) + 1
end

return M
