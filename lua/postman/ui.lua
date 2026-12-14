-- =============================================================================
-- lua/postman/ui.lua
-- UI Orchestrator & Backward-Compatible Facade
-- (Level 7 -> ui/layout, ui/request_builder, ui/response_viewer, ui/browser,
--  collection, runner)
-- =============================================================================

local layout = require("postman.ui.layout")
local request_builder = require("postman.ui.request_builder")
local response_viewer = require("postman.ui.response_viewer")
local browser = require("postman.ui.browser")
local collection = require("postman.collection")
local runner = require("postman.runner")

local M = {
  current_tab = response_viewer.current_tab,
}

local workspace_state = {
  last_req = nil,
  last_resp = nil,
}

local handlers = {
  on_execute = function(req, exec_opts)
    return runner.execute(req, exec_opts)
  end,
  on_execute_chain = function(req, exec_opts, cb)
    local opts = vim.tbl_extend("force", exec_opts or {}, {
      resolve_request = (exec_opts and exec_opts.resolve_request) or collection.get_request,
    })
    return runner.execute_chain(req, opts, cb)
  end,
  on_cancel = function(id)
    local cancelled = runner.cancel(id)
    if cancelled then
      vim.notify("Cancelled active Postman request", vim.log.levels.INFO, { title = "Postman" })
    else
      vim.notify("No active Postman request to cancel", vim.log.levels.INFO, { title = "Postman" })
    end
    return cancelled
  end,
  on_save_request = function(req)
    local col = select(1, collection.get_active())
    if not col then
      col = collection.new_collection("Postman Collection")
    end
    local existing = (type(req.id) == "string" and req.id ~= "") and collection.get_request(req.id) or nil
    local saved, err
    if existing then
      saved, err = collection.update_request(req.id, req)
    else
      saved, err = collection.create_request(req)
    end
    if not saved then
      vim.notify("Failed to save request: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Studio" })
      return nil, err
    end
    vim.notify(
      "Saved request '" .. tostring(saved.name) .. "' to collection",
      vim.log.levels.INFO,
      { title = "Postman Studio" }
    )
    return saved, nil
  end,
  on_duplicate_request = function(req)
    local col = select(1, collection.get_active())
    if col and type(req.id) == "string" and req.id ~= "" and collection.get_request(req.id) then
      local dup, err = collection.duplicate_request(req.id)
      if not dup then
        vim.notify("Failed to duplicate request: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Studio" })
        return nil, err
      end
      vim.notify("Duplicated request '" .. tostring(dup.name) .. "'", vim.log.levels.INFO, { title = "Postman Studio" })
      M.open_request_studio(dup, { reuse = true })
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
        M.open_request_studio(created, { reuse = true })
        return created, nil
      end
      return nil, err
    end
    M.open_request_studio(dup, { reuse = true })
    return dup, nil
  end,
  on_layout_change = function(layout_name)
    if layout_name == nil then
      return M.cycle_layout()
    end
    return M.switch_layout(layout_name)
  end,
}

local function wire_panel_callbacks()
  request_builder.configure({
    on_render_response = function(resp)
      M.render_response(resp)
    end,
    on_execute = handlers.on_execute,
    on_execute_chain = handlers.on_execute_chain,
    on_cancel = handlers.on_cancel,
    on_save_request = handlers.on_save_request,
    on_duplicate_request = handlers.on_duplicate_request,
    on_layout_change = handlers.on_layout_change,
  })

  response_viewer.configure({
    on_open_studio = function(req)
      M.open_request_studio(req)
    end,
    on_extract_var = function(res)
      M.prompt_extract_variable(res)
    end,
    on_execute = handlers.on_execute,
    on_cancel = handlers.on_cancel,
    on_layout_change = handlers.on_layout_change,
  })

  browser.configure({
    on_open_studio = function(req)
      M.open_request_studio(req)
    end,
    on_render_response = function(resp)
      M.render_response(resp)
    end,
    on_execute = handlers.on_execute,
    on_execute_chain = handlers.on_execute_chain,
    on_layout_change = handlers.on_layout_change,
  })
end

wire_panel_callbacks()

--- Override or extend orchestrator callbacks and propagate to Level 6 panels
---@param opts? table
function M.configure(opts)
  if type(opts) ~= "table" then
    return
  end
  for k, v in pairs(opts) do
    if handlers[k] ~= nil and type(v) == "function" then
      handlers[k] = v
    end
  end
  wire_panel_callbacks()
end

--- Render a PostmanResponse in the 6-tab Response Viewer
---@param resp table
---@param opts? table
---@return integer|nil, integer|nil
function M.render_response(resp, opts)
  opts = opts or {}
  workspace_state.last_resp = resp
  if not opts.tab and M.current_tab and M.current_tab ~= response_viewer.current_tab then
    response_viewer.current_tab = M.current_tab
  end
  local bufnr, winid = response_viewer.render(resp, opts)
  M.current_tab = response_viewer.current_tab
  return bufnr, winid
end

--- Switch active response tab (`body`/`1` .. `raw`/`6`)
---@param tab string
function M.switch_tab(tab)
  response_viewer.switch_tab(tab)
  M.current_tab = response_viewer.current_tab
end

--- Search active response across buffer preview and full raw_body
---@param query string
---@param opts? table
---@return table
function M.search_response(query, opts)
  return response_viewer.search(query, opts)
end

--- Query JSONPath against active response full raw_body
---@param path string
---@param opts? table
---@return table
function M.query_jsonpath(path, opts)
  return response_viewer.query_jsonpath(path, opts)
end

--- Open interactive JSONPath Inspector
---@param resp? table
---@param initial_path? string
function M.open_jsonpath_inspector(resp, initial_path)
  response_viewer.open_jsonpath_inspector(resp, initial_path)
end

--- Open the interactive Request Builder / Studio
---@param req? table
---@param opts? table
---@return integer, integer
function M.open_request_studio(req, opts)
  if type(req) == "table" then
    workspace_state.last_req = req
  end
  return request_builder.open(req, opts)
end

--- Open the Collection Request Browser (Telescope or native CRUD fallback)
---@param col? table
---@param opts? table
---@return integer|nil, integer|nil
function M.open_request_picker(col, opts)
  return browser.open_request_picker(col, opts)
end

--- Open the Request History Browser (Telescope or native filter/replay fallback)
---@param opts? table
---@return integer|nil, integer|nil
function M.open_history_picker(opts)
  return browser.open_history_picker(opts)
end

--- Show active variables across scopes (secrets masked by default)
---@param opts? table
---@return integer, integer
function M.show_variables(opts)
  return browser.show_variables(opts)
end

--- Open interactive Variable Manager UI across collection/environment/runtime scopes
---@param opts? table
---@return integer, integer
function M.manage_variables(opts)
  return browser.manage_variables(opts)
end

--- Prompt to extract a JSONPath variable from response or JSON string
---@param res_or_json table|string
function M.prompt_extract_variable(res_or_json)
  browser.prompt_extract_variable(res_or_json)
end

--- Switch workspace layout (`auto`, `split-vertical`, `split-horizontal`, `float`, `compact`)
--- and reflow open workspace panes cleanly without orphaned windows/buffers.
---@param layout_name string
---@param opts? table
---@return boolean, table|string
function M.switch_layout(layout_name, opts)
  if layout_name == nil then
    local next_name, res = M.cycle_layout(opts)
    return true, { layout = next_name, resolved = res }
  end
  local ok, res = layout.set_layout(layout_name)
  if not ok then
    vim.notify(tostring(res), vim.log.levels.WARN, { title = "Postman Layout" })
    return false, res
  end
  if layout.is_workspace_open() then
    local ws_opts = vim.tbl_extend("force", opts or {}, {
      layout = layout_name,
      force_reopen = true,
    })
    M.open_workspace(
      workspace_state.last_req or runner.last_request,
      workspace_state.last_resp or runner.get_last_response(),
      ws_opts
    )
  end
  return true, res
end

--- Cycle through workspace layouts and reflow open workspace panes cleanly
---@param opts? table
---@return string, table
function M.cycle_layout(opts)
  local next_name, res = layout.cycle_layout()
  if layout.is_workspace_open() then
    local ws_opts = vim.tbl_extend("force", opts or {}, {
      layout = next_name,
      force_reopen = true,
    })
    M.open_workspace(
      workspace_state.last_req or runner.last_request,
      workspace_state.last_resp or runner.get_last_response(),
      ws_opts
    )
  end
  vim.notify("Workspace layout: " .. tostring(next_name), vim.log.levels.INFO, { title = "Postman Layout" })
  return next_name, res
end

--- Open coordinated Studio + Response workspace panes adaptively
---@param req? table
---@param resp? table
---@param opts? table
---@return table
function M.open_workspace(req, resp, opts)
  workspace_state.last_req = req or workspace_state.last_req
  workspace_state.last_resp = resp or workspace_state.last_resp

  local panes = layout.open_workspace_panes(opts)
  local panel_layout = opts and opts.layout
  if opts and (opts.columns ~= nil or opts.lines ~= nil) and panes.layout and panes.layout.mode then
    panel_layout = panes.layout.mode
  end
  local panel_columns = opts and opts.columns
  local panel_lines = opts and opts.lines

  request_builder.open(req, {
    layout = panel_layout,
    columns = panel_columns,
    lines = panel_lines,
    reuse = true,
    enter = true,
  })
  if resp then
    M.render_response(resp, {
      layout = panel_layout,
      columns = panel_columns,
      lines = panel_lines,
      reuse = true,
      enter = false,
    })
  else
    local placeholder = {
      status_code = 0,
      status_line = "No response yet",
      time_duration = "0ms",
      size_formatted = "0 B",
      size_bytes = 0,
      duration_ms = 0,
      content_type = "text/plain",
      body = "Press <C-s> in the Request Studio to execute a request.",
      raw_body = "",
      raw_http = "",
      is_json = false,
      is_binary = false,
      is_truncated = false,
      cookies = {},
      header_list = {},
      headers = {},
      timeline = {
        dns_ms = 0,
        connect_ms = 0,
        tls_ms = 0,
        ttfb_ms = 0,
        transfer_ms = 0,
        total_ms = 0,
        redirect_count = 0,
        effective_url = "",
        tls_verified = false,
        hops = {},
      },
      request = req or {},
    }
    M.render_response(placeholder, {
      layout = panel_layout,
      columns = panel_columns,
      lines = panel_lines,
      reuse = true,
      enter = false,
    })
  end
  if layout.is_valid_win(panes.studio.winid) then
    vim.api.nvim_set_current_win(panes.studio.winid)
  end
  return panes
end

--- Close managed Postman workspace panes (or all panels)
function M.close_workspace()
  layout.close_all()
end

return M
