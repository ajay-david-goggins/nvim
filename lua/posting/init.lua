-- =============================================================================
-- lua/posting/init.lua
-- Posting TUI Entrypoint: Orchestrates UI, Keymaps, and Core HTTP/Collection Engine
-- =============================================================================

local config = require("posting.config")
local state = require("posting.state")
local highlights = require("posting.ui.highlights")
local layout = require("posting.ui.layout")
local header = require("posting.ui.header")
local tabs = require("posting.ui.tabs")
local sidebar = require("posting.ui.sidebar")
local url_bar = require("posting.ui.url_bar")
local request_ui = require("posting.ui.request")
local response_ui = require("posting.ui.response")
local footer = require("posting.ui.footer")
local jump = require("posting.ui.jump")
local palette = require("posting.ui.palette")
local dialogs = require("posting.ui.dialogs")
local keymaps = require("posting.keymaps")

local storage = require("posting.core.storage")
local collections = require("posting.core.collections")
local environments = require("posting.core.environments")
local variables = require("posting.core.variables")
local http = require("posting.core.http")
local history = require("posting.core.history")
local import_export = require("posting.core.import_export")

local M = {}

local actions = {}
local prev_win = nil

local function refresh_tree_and_history()
  local st = state.get()
  st.collection_tree = collections.scan_tree(st.collection_dir, sidebar.get_expanded_map())
  st.history = history.list()
end

local function sync_path_params(url)
  local req = state.active_request()
  local names = variables.extract_path_params(url)
  local existing = {}
  for _, p in ipairs(req.path_params or {}) do
    existing[p.name] = p.value
  end
  req.path_params = {}
  for _, name in ipairs(names) do
    table.insert(req.path_params, { name = name, value = existing[name] or "" })
  end
end

function M.render_all()
  if not state.get().is_open then
    return
  end
  local st = state.get()
  local req = state.active_request()
  local titles = {
    sidebar = st.sidebar_tab == "requests" and " Collection " or " History ",
    url = " URL ",
    request = " Request: " .. (req.name or "Untitled") .. (req.dirty and " •" or "") .. " ",
    response = " Response ",
  }
  layout.sync_windows(titles)
  keymaps.attach_all(actions)
  header.render()
  tabs.render()
  sidebar.render()
  url_bar.render()
  request_ui.render()
  response_ui.render()
  footer.render()
end

local function get_resolved_vars()
  local st = state.get()
  local cfg = config.get()
  local resolved = environments.resolve_all(st.collection_dir, st.active_env, st.session_vars, cfg.use_host_environment)
  return environments.flat_map(resolved)
end

-- ---------------------------------------------------------------------------
-- Core Actions
-- ---------------------------------------------------------------------------

function actions.render_all()
  M.render_all()
end

function actions.quit()
  M.close()
end

local req_seq = 0

function actions.send_request()
  url_bar.sync_from_buf()
  local req = state.active_request()
  if req.in_flight_id then
    vim.notify("Request already in flight. Press Esc to cancel.", vim.log.levels.WARN, { title = "Posting" })
    return
  end
  local vars_map = get_resolved_vars()
  req_seq = req_seq + 1
  local my_seq = req_seq
  req.in_flight_seq = my_seq
  req.in_flight_id = "pending"
  M.render_all()

  local job_id = http.send(req, vars_map, function(resp)
    vim.schedule(function()
      -- Ignore stale/cancelled responses (prevents race condition)
      if req.in_flight_seq ~= my_seq then
        return
      end
      req.in_flight_id = nil
      req.in_flight_seq = nil
      req.response = resp
      history.append(req, resp)
      state.get().history = history.list()
      if state.get().is_open then
        M.render_all()
      end
    end)
  end)
  if req.in_flight_seq == my_seq then
    req.in_flight_id = job_id
  end
end

function actions.cancel_request()
  local req = state.active_request()
  if req.in_flight_id then
    http.cancel(req.in_flight_id)
    req.in_flight_id = nil
    req.in_flight_seq = nil
    M.render_all()
    vim.notify("Cancelled in-flight request", vim.log.levels.INFO, { title = "Posting" })
  end
end

function actions.save_request()
  url_bar.sync_from_buf()
  local st = state.get()
  local req = state.active_request()
  if not req.file_path or req.file_path == "" then
    vim.ui.input({ prompt = "Request name: ", default = req.name ~= "Untitled" and req.name or "" }, function(name)
      if not name or vim.trim(name) == "" then
        return
      end
      req.name = vim.trim(name)
      local slug = req.name:lower():gsub("[^a-z0-9_%-]+", "_"):gsub("^_+", ""):gsub("_+$", "")
      if slug == "" then
        slug = "request"
      end
      local target = vim.fs.joinpath(st.collection_dir, slug .. ".posting.yaml")
      local ok, res = storage.save_request_file(req, target)
      if ok then
        req.file_path = res
        req.dirty = false
        refresh_tree_and_history()
        M.render_all()
        vim.notify("Saved: " .. vim.fn.fnamemodify(res, ":t"), vim.log.levels.INFO, { title = "Posting" })
      else
        vim.notify("Save failed: " .. tostring(res), vim.log.levels.ERROR, { title = "Posting" })
      end
    end)
    return
  end

  local ok, res = storage.save_request_file(req, req.file_path)
  if ok then
    req.dirty = false
    refresh_tree_and_history()
    M.render_all()
    vim.notify("Saved: " .. vim.fn.fnamemodify(res, ":t"), vim.log.levels.INFO, { title = "Posting" })
  else
    vim.notify("Save failed: " .. tostring(res), vim.log.levels.ERROR, { title = "Posting" })
  end
end

function actions.new_request()
  state.open_tab(state.new_request())
  M.render_all()
  layout.focus_pane("url")
end

function actions.close_tab()
  state.close_tab()
  M.render_all()
end

function actions.cycle_tab(delta)
  state.cycle_tab(delta)
  M.render_all()
end

function actions.toggle_sidebar()
  local st = state.get()
  st.show_sidebar = not st.show_sidebar
  if not st.show_sidebar and st.focused_pane == "sidebar" then
    st.focused_pane = "url"
  end
  M.render_all()
  layout.focus_pane(st.focused_pane)
end

function actions.focus_url()
  layout.focus_pane("url")
  footer.render()
end

function actions.zoom_in()
  local st = state.get()
  local target = st.focused_pane or "request"
  if st.expanded_panel ~= target then
    st.expanded_panel = target
    M.render_all()
    layout.focus_pane(target)
  end
end

function actions.zoom_out()
  local st = state.get()
  if st.expanded_panel ~= nil then
    local prev = st.expanded_panel
    st.expanded_panel = nil
    M.render_all()
    layout.focus_pane(prev)
  end
end

function actions.expand_panel()
  local st = state.get()
  if st.expanded_panel then
    actions.zoom_out()
  else
    actions.zoom_in()
  end
end

function actions.select_method()
  url_bar.sync_from_buf()
  dialogs.select_method(function(method)
    local req = state.active_request()
    req.method = method
    req.dirty = true
    M.render_all()
  end)
end

function actions.jump_mode()
  jump.activate(actions)
  footer.render()
end

function actions.show_variables()
  dialogs.show_variables(function()
    M.render_all()
  end)
end

function actions.show_help()
  dialogs.show_help()
end

function actions.open_pager()
  local req = state.active_request()
  local text = (state.get().focused_pane == "response" and req.response)
      and tostring(req.response.raw_body or req.response.body or "")
    or tostring(req.body.raw or "")
  if text == "" then
    vim.notify("Body is empty", vim.log.levels.INFO, { title = "Posting" })
    return
  end
  local W, H = vim.o.columns, vim.o.lines
  local pw, ph = math.max(40, W - 8), math.max(12, H - 6)
  local buf = layout.create_scratch_buf("pager", false)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  vim.bo[buf].modifiable = false
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.floor((H - ph) / 2),
    col = math.floor((W - pw) / 2),
    width = pw,
    height = ph,
    style = "minimal",
    border = "rounded",
    title = " Pager (q / Esc to close) ",
    title_pos = "left",
    zindex = 85,
  })
  vim.wo[win].winhighlight = "Normal:PostingNormal,NormalFloat:PostingNormal,FloatBorder:PostingPaletteBorder"
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  vim.keymap.set("n", "q", close, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true, nowait = true })
end

function actions.open_editor()
  local req = state.active_request()
  local is_resp = (state.get().focused_pane == "response")
  local text = is_resp and (req.response and tostring(req.response.raw_body or req.response.body or "") or "")
    or tostring(req.body.raw or "")
  local W, H = vim.o.columns, vim.o.lines
  local pw, ph = math.max(40, W - 8), math.max(12, H - 6)
  local buf = layout.create_scratch_buf("editor", not is_resp)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  if is_resp then
    vim.bo[buf].modifiable = false
  end
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.floor((H - ph) / 2),
    col = math.floor((W - pw) / 2),
    width = pw,
    height = ph,
    style = "minimal",
    border = "rounded",
    title = is_resp and " Response Viewer (q to close) " or " Body Editor (q / Esc in Normal to save & close) ",
    title_pos = "left",
    zindex = 85,
  })
  vim.wo[win].winhighlight = "Normal:PostingNormal,NormalFloat:PostingNormal,FloatBorder:PostingPaletteBorder"
  if req.body and req.body.content_type and req.body.content_type:find("json") then
    pcall(vim.treesitter.start, buf, "json")
  end
  local function close_and_sync()
    if not is_resp and vim.api.nvim_buf_is_valid(buf) then
      req.body.raw = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      req.dirty = true
    end
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    vim.schedule(M.render_all)
  end
  vim.keymap.set("n", "q", close_and_sync, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set("n", "<Esc>", close_and_sync, { buffer = buf, silent = true, nowait = true })
end

-- Sidebar actions
function actions.sidebar_toggle_tab()
  local st = state.get()
  st.sidebar_tab = (st.sidebar_tab == "requests") and "history" or "requests"
  M.render_all()
end

function actions.sidebar_set_tab(tab_name)
  local st = state.get()
  if tab_name == "requests" or tab_name == "history" then
    st.sidebar_tab = tab_name
    M.render_all()
  end
end

function actions.sidebar_open()
  local item = sidebar.get_selected_item()
  if not item then
    return
  end
  if item.type == "folder" then
    sidebar.toggle_folder(item.path)
    M.render_all()
  elseif item.type == "request" then
    local req, err = storage.load_request_file(item.path)
    if req then
      state.open_tab(req)
      M.render_all()
      layout.focus_pane("url")
    else
      vim.notify("Failed to load request: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
    end
  elseif item.type == "history" and item.entry then
    local req = state.new_request({
      name = item.entry.name or "History",
      method = item.entry.method or "GET",
      url = item.entry.url or "",
      response = item.entry.response,
    })
    state.open_tab(req)
    M.render_all()
  end
end

function actions.sidebar_expand()
  local item = sidebar.get_selected_item()
  if not item then
    return
  end
  if item.type == "folder" then
    if not sidebar.is_expanded(item.path) then
      sidebar.set_expanded(item.path, true)
      M.render_all()
    end
  else
    actions.sidebar_open()
  end
end

function actions.sidebar_collapse()
  local item = sidebar.get_selected_item()
  if not item then
    return
  end
  if item.type == "folder" and sidebar.is_expanded(item.path) then
    sidebar.set_expanded(item.path, false)
    M.render_all()
  elseif item.path then
    local parent = vim.fs.dirname(item.path)
    local st = state.get()
    if parent and parent ~= "" and parent ~= st.collection_dir then
      sidebar.set_expanded(parent, false)
      M.render_all()
    end
  end
end

local function resolve_sidebar_target_dir()
  local st = state.get()
  if st.sidebar_tab ~= "requests" then
    st.sidebar_tab = "requests"
    return st.collection_dir
  end
  local item = sidebar.get_selected_item()
  if item and item.type == "folder" and item.path then
    return item.path
  elseif item and item.type == "request" and item.path then
    return vim.fs.dirname(item.path)
  end
  return st.collection_dir
end

function actions.sidebar_new_request()
  local target_dir = resolve_sidebar_target_dir()
  vim.ui.input({ prompt = "New Request name: " }, function(name)
    if not name or vim.trim(name) == "" then
      return
    end
    local req, err = collections.create_request(target_dir, vim.trim(name))
    if req then
      sidebar.set_expanded(target_dir, true)
      refresh_tree_and_history()
      state.open_tab(req)
      M.render_all()
      layout.focus_pane("url")
    else
      vim.notify("Create failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
    end
  end)
end

function actions.sidebar_new_folder()
  local target_dir = resolve_sidebar_target_dir()
  vim.ui.input({ prompt = "New Folder name: " }, function(name)
    if not name or vim.trim(name) == "" then
      return
    end
    local trimmed = vim.trim(name)
    local ok, err = collections.create_folder(target_dir, trimmed)
    if ok then
      sidebar.set_expanded(target_dir, true)
      sidebar.set_expanded(vim.fs.joinpath(target_dir, trimmed), true)
      refresh_tree_and_history()
      M.render_all()
    else
      vim.notify("Create folder failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
    end
  end)
end

function actions.sidebar_rename()
  local item = sidebar.get_selected_item()
  if not item or item.type == "history" then
    return
  end
  vim.ui.input({ prompt = "Rename to: ", default = item.name }, function(new_name)
    if not new_name or vim.trim(new_name) == "" then
      return
    end
    local ok, res = collections.rename_item(item.path, vim.trim(new_name))
    if ok then
      refresh_tree_and_history()
      M.render_all()
    else
      vim.notify("Rename failed: " .. tostring(res), vim.log.levels.ERROR, { title = "Posting" })
    end
  end)
end

function actions.sidebar_delete()
  local item = sidebar.get_selected_item()
  if not item then
    return
  end
  if item.type == "history" and item.entry then
    local label = item.entry.name or item.entry.url or "history entry"
    vim.ui.select({ "No", "Yes, delete " .. label }, { prompt = "Delete history entry?" }, function(choice)
      if choice and choice:match("^Yes") then
        history.remove(item.entry.id)
        refresh_tree_and_history()
        M.render_all()
      end
    end)
    return
  end
  vim.ui.select({ "No", "Yes, delete " .. item.name }, { prompt = "Confirm delete?" }, function(choice)
    if choice and choice:match("^Yes") then
      local ok, err = collections.delete_item(item.path)
      if ok then
        local st = state.get()
        local prefix = item.path .. "/"
        for i = #(st.tabs or {}), 1, -1 do
          local fp = st.tabs[i].file_path
          if fp and (fp == item.path or fp:sub(1, #prefix) == prefix) then
            state.close_tab(i)
          end
        end
        if item.type == "folder" then
          sidebar.set_expanded(item.path, nil)
        end
        refresh_tree_and_history()
        M.render_all()
      else
        vim.notify("Delete failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
      end
    end
  end)
end

function actions.open_collection_folder(dir_arg)
  local st = state.get()
  local function apply_dir(dir)
    if not dir or vim.trim(dir) == "" then
      return
    end
    local expanded = vim.fn.expand(vim.trim(dir))
    vim.fn.mkdir(expanded, "p")
    st.collection_dir = expanded
    st.sidebar_tab = "requests"
    refresh_tree_and_history()
    M.render_all()
    vim.notify("Opened collection: " .. expanded, vim.log.levels.INFO, { title = "Posting" })
  end

  if dir_arg and vim.trim(dir_arg) ~= "" then
    apply_dir(dir_arg)
    return
  end

  vim.ui.input({ prompt = "Open collection folder: ", default = st.collection_dir, completion = "dir" }, apply_dir)
end

function actions.focus_sidebar()
  local st = state.get()
  if not st.show_sidebar then
    st.show_sidebar = true
    M.render_all()
  end
  layout.focus_pane("sidebar")
  footer.render()
end

function actions.focus_request()
  layout.focus_pane("request")
  footer.render()
end

function actions.focus_response()
  layout.focus_pane("response")
  footer.render()
end

function actions.sidebar_duplicate()
  local item = sidebar.get_selected_item()
  if not item or item.type ~= "request" then
    return
  end
  local new_path, err = collections.duplicate_request(item.path)
  if new_path then
    refresh_tree_and_history()
    M.render_all()
  else
    vim.notify("Duplicate failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
  end
end

-- Request panel actions
function actions.cycle_request_tab(delta)
  request_ui.cycle_tab(delta)
  M.render_all()
end

function actions.open_request_tab(tab_id)
  state.get().request_tab = tab_id
  M.render_all()
  layout.focus_pane("request")
end

function actions.open_response_tab(tab_id)
  state.get().response_tab = tab_id
  M.render_all()
  layout.focus_pane("response")
end

function actions.select_env()
  dialogs.select_environment(M.render_all)
end

function actions.cycle_layout()
  local st = state.get()
  st.layout = (st.layout == "stacked") and "side_by_side" or "stacked"
  M.render_all()
end

function actions.cycle_active_subtab(delta)
  if state.get().focused_pane == "response" then
    response_ui.cycle_tab(delta)
  else
    request_ui.cycle_tab(delta)
  end
  M.render_all()
end

local function target_kv_list()
  local st = state.get()
  local req = state.active_request()
  if st.request_tab == "headers" then
    return req.headers
  elseif st.request_tab == "query" then
    return req.params
  elseif st.request_tab == "body" and (req.body.mode == "form" or req.body.mode == "urlencoded") then
    req.body.form = req.body.form or {}
    return req.body.form
  end
  return nil
end

function actions.request_insert_or_edit()
  local st = state.get()
  local req = state.active_request()
  if st.request_tab == "body" and req.body.mode == "none" then
    req.body.mode = "raw"
    req.dirty = true
    M.render_all()
    local winid = layout.get_win("request")
    if winid and vim.api.nvim_win_is_valid(winid) then
      pcall(vim.api.nvim_win_set_cursor, winid, { 4, 0 })
      vim.cmd("startinsert")
    end
    return
  end
  local info = request_ui.get_cursor_row_info()
  if info then
    actions.request_edit_row()
  else
    actions.request_add_row()
  end
end

function actions.request_add_row()
  local st = state.get()
  local list = target_kv_list()
  if not list then
    return
  end
  local function finish_add(k, v)
    table.insert(list, { name = k, value = v, enabled = true })
    state.active_request().dirty = true
    M.render_all()
  end

  if st.request_tab == "headers" then
    dialogs.select_header_key(function(k)
      dialogs.select_header_value(k, "", function(v)
        finish_add(k, v)
      end)
    end)
  else
    vim.ui.input({ prompt = "Key / Name: " }, function(k)
      if not k or k == "" then
        return
      end
      vim.ui.input({ prompt = "Value for " .. k .. ": " }, function(v)
        if v ~= nil then
          finish_add(k, v)
        end
      end)
    end)
  end
end

function actions.request_edit_key()
  local info = request_ui.get_cursor_row_info()
  if not info or info.kind ~= "kv" then
    return
  end
  vim.ui.input({ prompt = "Edit Key: ", default = tostring(info.item.name or "") }, function(k)
    if k ~= nil and k ~= "" then
      info.item.name = k
      state.active_request().dirty = true
      M.render_all()
    end
  end)
end

function actions.request_edit_value()
  local info = request_ui.get_cursor_row_info()
  if not info then
    return
  end
  if info.kind == "kv" and state.get().request_tab == "headers" then
    dialogs.select_header_value(tostring(info.item.name or ""), tostring(info.item.value or ""), function(v)
      info.item.value = v
      state.active_request().dirty = true
      M.render_all()
    end)
  elseif info.kind == "kv" or info.kind == "path" then
    vim.ui.input({ prompt = "Value for " .. tostring(info.item.name) .. ": ", default = info.item.value or "" }, function(v)
      if v ~= nil then
        info.item.value = v
        state.active_request().dirty = true
        M.render_all()
      end
    end)
  end
end

function actions.request_edit_row()
  local info = request_ui.get_cursor_row_info()
  if not info then
    return
  end
  local req = state.active_request()
  if info.kind == "kv" then
    vim.ui.input({ prompt = "Key: ", default = tostring(info.item.name or "") }, function(k)
      if k == nil or k == "" then
        return
      end
      info.item.name = k
      if state.get().request_tab == "headers" then
        dialogs.select_header_value(k, tostring(info.item.value or ""), function(v)
          info.item.value = v
          req.dirty = true
          M.render_all()
        end)
      else
        vim.ui.input({ prompt = "Value for " .. k .. ": ", default = tostring(info.item.value or "") }, function(v)
          if v ~= nil then
            info.item.value = v
            req.dirty = true
            M.render_all()
          end
        end)
      end
    end)
  elseif info.kind == "path" then
    vim.ui.input({ prompt = "Value for " .. tostring(info.item.name) .. ": ", default = info.item.value or "" }, function(v)
      if v ~= nil then
        info.item.value = v
        req.dirty = true
        M.render_all()
      end
    end)
  elseif info.kind == "auth" then
    local group, field = info.field:match("^([^%.]+)%.(.+)$")
    if group and field then
      vim.ui.input({ prompt = info.field .. ": ", default = req.auth[group][field] or "" }, function(v)
        if v ~= nil then
          req.auth[group][field] = v
          req.dirty = true
          M.render_all()
        end
      end)
    end
  elseif info.kind == "info" then
    vim.ui.input({ prompt = info.field .. ": ", default = req[info.field] or "" }, function(v)
      if v ~= nil then
        req[info.field] = v
        req.dirty = true
        M.render_all()
      end
    end)
  elseif info.kind == "option" then
    local k = info.key
    if type(req.options[k]) == "boolean" then
      req.options[k] = not req.options[k]
      req.dirty = true
      M.render_all()
    else
      vim.ui.input({ prompt = k .. ": ", default = tostring(req.options[k] or "") }, function(v)
        if v ~= nil then
          req.options[k] = (k == "timeout") and (tonumber(v) or 30) or v
          req.dirty = true
          M.render_all()
        end
      end)
    end
  end
end

function actions.request_delete_row()
  local info = request_ui.get_cursor_row_info()
  local list = target_kv_list()
  if info and info.kind == "kv" and list then
    table.remove(list, info.idx)
    state.active_request().dirty = true
    M.render_all()
  end
end

function actions.request_toggle_row()
  local info = request_ui.get_cursor_row_info()
  if info and info.kind == "kv" then
    info.item.enabled = (info.item.enabled == false)
    state.active_request().dirty = true
    M.render_all()
  end
end

function actions.request_cycle_mode()
  local st = state.get()
  local req = state.active_request()
  if st.request_tab == "body" then
    local modes = { "none", "raw", "form", "urlencoded" }
    local idx = 1
    for i, m in ipairs(modes) do
      if m == req.body.mode then
        idx = (i % #modes) + 1
        break
      end
    end
    req.body.mode = modes[idx]
    req.dirty = true
    M.render_all()
  elseif st.request_tab == "auth" then
    local types = { "none", "bearer", "basic", "custom" }
    local idx = 1
    for i, t in ipairs(types) do
      if t == req.auth.type then
        idx = (i % #types) + 1
        break
      end
    end
    req.auth.type = types[idx]
    req.dirty = true
    M.render_all()
  end
end

function actions.request_cycle_content_type()
  local req = state.active_request()
  if state.get().request_tab ~= "body" then
    return
  end
  local cts = { "application/json", "text/plain", "application/xml", "text/html" }
  local idx = 1
  for i, ct in ipairs(cts) do
    if ct == req.body.content_type then
      idx = (i % #cts) + 1
      break
    end
  end
  req.body.content_type = cts[idx]
  req.dirty = true
  M.render_all()
end

-- Response panel actions
function actions.cycle_response_tab(delta)
  response_ui.cycle_tab(delta)
  M.render_all()
end

function actions.response_filter()
  local st = state.get()
  vim.ui.input({ prompt = "jq filter (empty to clear): ", default = st.response_filter or "" }, function(f)
    if f ~= nil then
      st.response_filter = vim.trim(f)
      M.render_all()
    end
  end)
end

function actions.response_toggle_pretty()
  response_ui.toggle_pretty()
end

function actions.response_copy()
  local resp = state.active_request().response
  if not resp then
    return
  end
  vim.fn.setreg("+", tostring(resp.raw_body or resp.body or ""))
  vim.notify("Copied response body to clipboard", vim.log.levels.INFO, { title = "Posting" })
end

function actions.extract_variable()
  local resp = state.active_request().response
  if not resp then
    vim.notify("No response to extract from. Send a request first.", vim.log.levels.WARN, { title = "Posting" })
    return
  end
  local raw = tostring(resp.raw_body or resp.body or "")
  local ok_dec, decoded = pcall(vim.json.decode, raw)
  if not ok_dec or type(decoded) ~= "table" then
    vim.notify("Response body is not JSON; cannot extract field.", vim.log.levels.WARN, { title = "Posting" })
    return
  end
  vim.ui.input({ prompt = "JSON path (e.g. data.token or id): " }, function(path)
    if not path or vim.trim(path) == "" then
      return
    end
    local cur = decoded
    for seg in vim.trim(path):gmatch("[^%.]+") do
      local idx = tonumber(seg)
      cur = (idx and cur[idx + 1]) or cur[seg]
      if cur == nil then
        break
      end
    end
    if cur == nil then
      vim.notify("Path not found in JSON: " .. path, vim.log.levels.ERROR, { title = "Posting" })
      return
    end
    vim.ui.input({ prompt = "Save into session variable name: " }, function(var_name)
      if var_name and vim.trim(var_name) ~= "" then
        state.get().session_vars[vim.trim(var_name)] = tostring(cur)
        M.render_all()
        vim.notify("Saved ${" .. vim.trim(var_name) .. "}", vim.log.levels.INFO, { title = "Posting" })
      end
    end)
  end)
end

-- Command Palette
function actions.command_palette()
  local st = state.get()
  local cmds = {
    { label = "Layout: side by side", run = function() st.layout = "side_by_side"; M.render_all() end },
    { label = "Layout: stacked", run = function() st.layout = "stacked"; M.render_all() end },
    { label = "View: toggle collection sidebar", key = "Alt+H", run = actions.toggle_sidebar },
    { label = "View: expand/restore panel", key = "Alt+Z", run = actions.expand_panel },
    { label = "Request: send", key = "Alt+J", run = actions.send_request },
    { label = "Request: save (.posting.yaml)", key = "Alt+S", run = actions.save_request },
    { label = "Request: new tab", key = "Alt+N", run = actions.new_request },
    { label = "Request: copy as cURL", run = function()
      local cmd = import_export.to_curl(state.active_request(), get_resolved_vars())
      vim.fn.setreg("+", cmd)
      vim.notify("Copied cURL command to clipboard", vim.log.levels.INFO, { title = "Posting" })
    end },
    { label = "Response: extract JSON variable", key = "x", run = actions.extract_variable },
    { label = "Environment: select environment", run = function()
      dialogs.select_environment(M.render_all)
    end },
    { label = "Environment: create new .env file", run = function()
      vim.ui.input({ prompt = "Environment name (e.g. staging): " }, function(name)
        if not name or vim.trim(name) == "" then
          return
        end
        local slug = vim.trim(name):lower():gsub("[^a-z0-9_%-]+", "_")
        local target = vim.fs.joinpath(st.collection_dir, slug .. ".env")
        if vim.fn.filereadable(target) == 0 then
          vim.fn.mkdir(st.collection_dir, "p")
          vim.fn.writefile({ "# " .. slug .. " environment", "BASE_URL=https://api.example.com" }, target)
        end
        st.active_env = slug
        M.render_all()
        vim.notify("Created & activated env: " .. slug, vim.log.levels.INFO, { title = "Posting" })
      end)
    end },
    { label = "Environment: edit active .env file", run = function()
      local files = environments.discover_env_files(st.collection_dir)
      local target = nil
      for _, f in ipairs(files) do
        local n = vim.fn.fnamemodify(f, ":t:r"):gsub("%.postman_environment$", "")
        if n == st.active_env or (st.active_env == "default" and vim.fs.basename(f) == ".env") then
          target = f
          break
        end
      end
      if not target then
        target = vim.fs.joinpath(st.collection_dir, (st.active_env == "default" and ".env" or (st.active_env .. ".env")))
        if vim.fn.filereadable(target) == 0 then
          vim.fn.mkdir(st.collection_dir, "p")
          vim.fn.writefile({ "# " .. (st.active_env or "default") .. " environment" }, target)
        end
      end
      local W, H = vim.o.columns, vim.o.lines
      local pw, ph = math.min(72, W - 8), math.min(22, H - 6)
      local buf = layout.create_scratch_buf("env_editor", true)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.fn.readfile(target))
      local win = vim.api.nvim_open_win(buf, true, {
        relative = "editor",
        row = math.floor((H - ph) / 2),
        col = math.floor((W - pw) / 2),
        width = pw,
        height = ph,
        style = "minimal",
        border = "rounded",
        title = " Env: " .. vim.fs.basename(target) .. " (q / Esc in Normal to save & close) ",
        title_pos = "left",
        zindex = 85,
      })
      vim.wo[win].winhighlight = "Normal:PostingNormal,NormalFloat:PostingNormal,FloatBorder:PostingPaletteBorder"
      local function save_close()
        if vim.api.nvim_buf_is_valid(buf) then
          vim.fn.writefile(vim.api.nvim_buf_get_lines(buf, 0, -1, false), target)
        end
        if vim.api.nvim_win_is_valid(win) then
          pcall(vim.api.nvim_win_close, win, true)
        end
        vim.schedule(M.render_all)
      end
      vim.keymap.set("n", "q", save_close, { buffer = buf, silent = true, nowait = true })
      vim.keymap.set("n", "<Esc>", save_close, { buffer = buf, silent = true, nowait = true })
    end },
    { label = "Variables: open manager", key = "Alt+V", run = actions.show_variables },
    { label = "Collection: switch / open folder", key = "gF / <leader>pf", run = function()
      actions.open_collection_folder()
    end },
    { label = "Collection: export to Postman v2.1 JSON", run = function()
      vim.ui.input({ prompt = "Export Postman JSON path: ", default = "collection.postman_collection.json", completion = "file" }, function(p)
        if p and vim.trim(p) ~= "" then
          local cnt, err = import_export.export_postman_v21(st.collection_dir, vim.trim(p))
          if err then
            vim.notify("Export failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
          else
            vim.notify("Exported " .. tostring(cnt) .. " requests to " .. p, vim.log.levels.INFO, { title = "Posting" })
          end
        end
      end)
    end },
    { label = "Collection: export to .http file", run = function()
      vim.ui.input({ prompt = "Export .http path: ", default = "requests.http", completion = "file" }, function(p)
        if p and vim.trim(p) ~= "" then
          local cnt, err = import_export.export_to_http(st.collection_dir, vim.trim(p))
          if err then
            vim.notify("Export failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
          else
            vim.notify("Exported " .. tostring(cnt) .. " requests to " .. p, vim.log.levels.INFO, { title = "Posting" })
          end
        end
      end)
    end },
    { label = "Import: paste cURL command", run = function()
      vim.ui.input({ prompt = "cURL command: " }, function(cmd)
        if cmd and cmd ~= "" then
          local parsed, err = import_export.parse_curl(cmd)
          if parsed then
            state.open_tab(state.new_request(parsed))
            M.render_all()
          else
            vim.notify("cURL parse error: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
          end
        end
      end)
    end },
    { label = "Import: Postman v2.1 collection", run = function()
      vim.ui.input({ prompt = "Postman JSON path: ", completion = "file" }, function(p)
        if p and p ~= "" then
          local cnt, err = import_export.import_postman_v21(p, st.collection_dir)
          if err then
            vim.notify("Import failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
          else
            refresh_tree_and_history()
            M.render_all()
            vim.notify("Imported " .. tostring(cnt) .. " requests", vim.log.levels.INFO, { title = "Posting" })
          end
        end
      end)
    end },
    { label = "Import: OpenAPI JSON spec", run = function()
      vim.ui.input({ prompt = "OpenAPI JSON path: ", completion = "file" }, function(p)
        if p and p ~= "" then
          local cnt, err = import_export.import_openapi(p, st.collection_dir)
          if err then
            vim.notify("Import failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Posting" })
          else
            refresh_tree_and_history()
            M.render_all()
            vim.notify("Imported " .. tostring(cnt) .. " endpoints", vim.log.levels.INFO, { title = "Posting" })
          end
        end
      end)
    end },
    { label = "History: clear all", run = function()
      history.clear()
      st.history = {}
      M.render_all()
    end },
    { label = "Help: keyboard shortcuts", key = "F1", run = actions.show_help },
  }
  palette.open(cmds)
end

-- ---------------------------------------------------------------------------
-- Public Lifecycle
-- ---------------------------------------------------------------------------

function M.open(dir_arg)
  local st = state.get()
  if dir_arg and vim.trim(dir_arg) ~= "" then
    local expanded = vim.fn.expand(vim.trim(dir_arg))
    vim.fn.mkdir(expanded, "p")
    st.collection_dir = expanded
    st.sidebar_tab = "requests"
  end
  if st.is_open then
    if dir_arg and vim.trim(dir_arg) ~= "" then
      refresh_tree_and_history()
      M.render_all()
    end
    layout.focus_pane(st.focused_pane or "url")
    return
  end

  if vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
    vim.cmd("stopinsert")
  end
  prev_win = vim.api.nvim_get_current_win()

  layout.open_isolated_tab()
  highlights.setup()
  state.init()
  history.load()
  refresh_tree_and_history()
  st.is_open = true

  M.render_all()
  url_bar.attach_listener()
  url_bar.on_url_change(function(url)
    sync_path_params(url)
    request_ui.render()
  end)
  url_bar.on_curl_paste(function(curl_str)
    local parsed = import_export.parse_curl(curl_str)
    if parsed then
      local req = state.active_request()
      req.method = parsed.method or req.method
      req.url = parsed.url or req.url
      req.headers = parsed.headers or req.headers
      req.body = parsed.body or req.body
      req.dirty = true
      sync_path_params(req.url)
      M.render_all()
      vim.notify("Imported cURL into active request", vim.log.levels.INFO, { title = "Posting" })
    end
  end)
  request_ui.attach_body_listener()
  keymaps.attach_all(actions)
  layout.on_resize(M.render_all)
  layout.on_quit(M.close)
  layout.setup_autocmds()
  layout.focus_pane("url")
  footer.render()
end

function M.close()
  local st = state.get()
  for _, tab in ipairs(st.tabs or {}) do
    if tab.in_flight_id then
      http.cancel(tab.in_flight_id)
      tab.in_flight_id = nil
      tab.in_flight_seq = nil
    end
  end
  layout.close()
  if prev_win and vim.api.nvim_win_is_valid(prev_win) then
    pcall(vim.api.nvim_set_current_win, prev_win)
  end
  prev_win = nil
end

function M.toggle()
  if state.get().is_open then
    M.close()
  else
    M.open()
  end
end

---@param opts? table
function M.setup(opts)
  local cfg = config.setup(opts)
  highlights.setup()

  vim.api.nvim_create_user_command("Posting", function(opts)
    M.open(opts.args ~= "" and opts.args or nil)
  end, { nargs = "?", complete = "dir", desc = "Open Posting TUI HTTP Client (optional collection folder)" })

  vim.api.nvim_create_user_command("PostingClose", function()
    M.close()
  end, { desc = "Close Posting TUI" })

  vim.api.nvim_create_user_command("PostingToggle", function()
    M.toggle()
  end, { desc = "Toggle Posting TUI" })

  if cfg.launch_keymap and type(cfg.launch_keymap) == "string" then
    local existing = vim.fn.maparg(cfg.launch_keymap, "n", false, true)
    if not existing or vim.tbl_isempty(existing) then
      vim.keymap.set("n", cfg.launch_keymap, M.toggle, { desc = "Open Posting HTTP Client", silent = true })
    end
  end
end

return M
