-- =============================================================================
-- lua/posting/keymaps.lua
-- Alt-based + Mnemonic <leader>p* Posting shortcuts & strict mode guards
-- Preserves <C-w>h/j/k/l window nav, <C-h> backspace, <C-j> newline, <leader>zi/zo
-- =============================================================================

local layout = require("posting.ui.layout")

local M = {}

local function map(bufnr, modes, lhs, rhs, desc)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.keymap.set(modes, lhs, rhs, {
    buffer = bufnr,
    silent = true,
    nowait = true,
    desc = "Posting: " .. desc,
  })
end

--- Wrap an action so it cleanly leaves Insert/Visual mode before running
local function safe_action(fn)
  return function()
    local m = vim.api.nvim_get_mode().mode
    if m:sub(1, 1) == "i" then
      vim.cmd("stopinsert")
    elseif m == "v" or m == "V" or m == "\22" then
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
    end
    vim.schedule(fn)
  end
end

--- Lock a read-only UI buffer against accidental Visual or Insert mode entry
local function lock_readonly_modes(bufnr, skip_keys)
  local skip = {}
  for _, k in ipairs(skip_keys or {}) do
    skip[k] = true
  end
  for _, k in ipairs({ "v", "V", "<C-v>", "i", "I", "a", "A", "o", "O", "c", "C", "s", "S", "R" }) do
    if not skip[k] then
      map(bufnr, "n", k, "<Nop>", "Read-only pane")
    end
  end
end

local function bind_global_posting_keys(bufnr, actions)
  local all_modes = { "n", "i", "v" }

  -- Send request
  for _, key in ipairs({ "<M-j>", "<M-CR>", "<F5>" }) do
    map(bufnr, all_modes, key, safe_action(actions.send_request), "Send request")
  end

  -- Alt-based workspace & navigation (works in Normal, Insert, Visual)
  map(bufnr, all_modes, "<M-o>", safe_action(actions.jump_mode), "Jump mode")
  map(bufnr, all_modes, "<M-p>", safe_action(actions.command_palette), "Command palette")
  map(bufnr, all_modes, "<M-h>", safe_action(actions.toggle_sidebar), "Toggle sidebar")
  map(bufnr, all_modes, "<M-l>", safe_action(actions.focus_url), "Focus URL bar")
  map(bufnr, all_modes, "<M-t>", safe_action(actions.select_method), "Searchable HTTP method picker")
  map(bufnr, all_modes, "<M-s>", safe_action(actions.save_request), "Save request")
  map(bufnr, all_modes, "<M-n>", safe_action(actions.new_request), "New request")
  map(bufnr, all_modes, "<M-w>", safe_action(actions.close_tab), "Close request tab")
  map(bufnr, all_modes, "<M-v>", safe_action(actions.show_variables), "Variables manager")
  map(bufnr, all_modes, "<M-z>", safe_action(actions.expand_panel), "Expand/restore panel")
  map(bufnr, all_modes, "<F1>", safe_action(actions.show_help), "Help / Shortcuts")

  -- Tab & sub-tab navigation across all modes
  map(bufnr, all_modes, "<M-[>", safe_action(function() actions.cycle_active_subtab(-1) end), "Previous sub-tab")
  map(bufnr, all_modes, "<M-]>", safe_action(function() actions.cycle_active_subtab(1) end), "Next sub-tab")

  -- Mnemonic <leader>pq* (Request tabs)
  map(bufnr, "n", "<leader>pqh", function() actions.open_request_tab("headers") end, "Request: Headers")
  map(bufnr, "n", "<leader>pqb", function() actions.open_request_tab("body") end, "Request: Body")
  map(bufnr, "n", "<leader>pqp", function() actions.open_request_tab("path") end, "Request: Path")
  map(bufnr, "n", "<leader>pqq", function() actions.open_request_tab("query") end, "Request: Query")
  map(bufnr, "n", "<leader>pqa", function() actions.open_request_tab("auth") end, "Request: Auth")
  map(bufnr, "n", "<leader>pqi", function() actions.open_request_tab("info") end, "Request: Info")
  map(bufnr, "n", "<leader>pqo", function() actions.open_request_tab("options") end, "Request: Options")

  -- Mnemonic <leader>ps* (Response tabs)
  map(bufnr, "n", "<leader>psb", function() actions.open_response_tab("body") end, "Response: Body")
  map(bufnr, "n", "<leader>psh", function() actions.open_response_tab("headers") end, "Response: Headers")
  map(bufnr, "n", "<leader>psc", function() actions.open_response_tab("cookies") end, "Response: Cookies")
  map(bufnr, "n", "<leader>pst", function() actions.open_response_tab("trace") end, "Response: Trace")

  -- Mnemonic <leader>p* (Core Actions)
  map(bufnr, "n", "<leader>pu", actions.focus_url, "Focus URL bar")
  map(bufnr, "n", "<leader>pm", actions.select_method, "HTTP Method picker")
  map(bufnr, "n", "<leader>pr", actions.send_request, "Run / Send request")
  map(bufnr, "n", "<leader>pw", actions.save_request, "Write / Save request")
  map(bufnr, "n", "<leader>pn", actions.new_request, "New request tab")
  map(bufnr, "n", "<leader>pc", actions.close_tab, "Close request tab")
  map(bufnr, "n", "<leader>px", actions.extract_variable, "Extract JSON variable")
  map(bufnr, "n", "<leader>pe", actions.select_env, "Select Environment")
  map(bufnr, "n", "<leader>pv", actions.show_variables, "Variables manager")
  map(bufnr, "n", "<leader>pl", actions.cycle_layout, "Cycle Layout (stacked/side-by-side)")
  map(bufnr, "n", "<leader>pb", actions.toggle_sidebar, "Toggle Sidebar")
  map(bufnr, "n", "<leader>pf", function() actions.open_collection_folder() end, "Open collection folder")
  map(bufnr, "n", "<leader>pp", actions.command_palette, "Command Palette")
  map(bufnr, "n", "<leader>pj", actions.jump_mode, "Jump Mode")
  map(bufnr, "n", "<leader>ph", actions.show_help, "Help / Shortcuts")

  -- Application-level Ctrl+W panel navigation (Sidebar=h, URL=l, Response=j, Request=k)
  map(bufnr, "n", "<C-w>h", function() layout.navigate_panel("h") end, "Focus Collection Sidebar")
  map(bufnr, "n", "<C-w>l", function() layout.navigate_panel("l") end, "Focus URL Bar")
  map(bufnr, "n", "<C-w>j", function() layout.navigate_panel("j") end, "Focus Response Panel")
  map(bufnr, "n", "<C-w>k", function() layout.navigate_panel("k") end, "Focus Request Panel")
  map(bufnr, "n", "<C-w><C-h>", function() layout.navigate_panel("h") end, "Focus Collection Sidebar")
  map(bufnr, "n", "<C-w><C-l>", function() layout.navigate_panel("l") end, "Focus URL Bar")
  map(bufnr, "n", "<C-w><C-j>", function() layout.navigate_panel("j") end, "Focus Response Panel")
  map(bufnr, "n", "<C-w><C-k>", function() layout.navigate_panel("k") end, "Focus Request Panel")
  map(bufnr, "n", "<C-w>w", function() layout.cycle_panel(1) end, "Cycle Posting panels")
  map(bufnr, "n", "<C-w><C-w>", function() layout.cycle_panel(1) end, "Cycle Posting panels")

  -- Normal-mode tab, zoom, quit & external tools
  map(bufnr, "n", "<C-o>", "<Nop>", "Block jumplist back in Posting float")
  map(bufnr, "n", "gt", function() actions.cycle_tab(1) end, "Next request tab")
  map(bufnr, "n", "gT", function() actions.cycle_tab(-1) end, "Previous request tab")
  map(bufnr, "n", "gs", actions.focus_sidebar, "Jump to Collection Sidebar")
  map(bufnr, "n", "gu", actions.focus_url, "Jump to URL Bar")
  map(bufnr, "n", "gr", actions.focus_request, "Jump to Request Panel")
  map(bufnr, "n", "gp", actions.focus_response, "Jump to Response Panel")
  map(bufnr, "n", "gh", function()
    actions.sidebar_set_tab("history")
    actions.focus_sidebar()
  end, "Jump to History")
  map(bufnr, "n", "go", actions.jump_mode, "Jump Mode")
  map(bufnr, "n", "gf", actions.toggle_sidebar, "Toggle Sidebar")
  map(bufnr, "n", "gF", function() actions.open_collection_folder() end, "Open collection folder")
  map(bufnr, "n", "<leader><CR>", actions.send_request, "Send request")
  map(bufnr, "n", "?", actions.show_help, "Help / Shortcuts")
  map(bufnr, "n", "<leader>zi", actions.zoom_in, "Zoom in active Posting panel")
  map(bufnr, "n", "<leader>zo", actions.zoom_out, "Zoom out / restore Posting layout")
  map(bufnr, "n", "<leader>qq", actions.quit, "Quit Posting TUI")
  map(bufnr, "n", "<F3>", actions.open_pager, "Open body in floating pager")
  map(bufnr, "n", "<F4>", actions.open_editor, "Open body in floating editor")
  map(bufnr, "n", "<Esc>", actions.cancel_request, "Cancel in-flight request")
  map(bufnr, "n", "q", actions.quit, "Quit Posting")
end

---@param actions table
function M.attach_all(actions)
  local sb_buf = layout.get_buf("sidebar")
  local url_buf = layout.get_buf("url")
  local req_buf = layout.get_buf("request")
  local resp_buf = layout.get_buf("response")

  local function needs_attach(b)
    return b and vim.api.nvim_buf_is_valid(b) and not vim.b[b].posting_keymaps_attached
  end

  for _, b in ipairs({ sb_buf, url_buf, req_buf, resp_buf }) do
    if needs_attach(b) then
      bind_global_posting_keys(b, actions)
    end
  end

  -- Sidebar-specific (read-only: block Visual & Insert modes)
  if needs_attach(sb_buf) then
    lock_readonly_modes(sb_buf, { "a", "A", "c", "o", "O" })
    map(sb_buf, "n", "<CR>", actions.sidebar_open, "Open request or toggle folder")
    map(sb_buf, "n", "o", actions.sidebar_open, "Open request or toggle folder")
    map(sb_buf, "n", "O", function() actions.open_collection_folder() end, "Open collection folder")
    map(sb_buf, "n", "l", actions.sidebar_expand, "Expand folder or open request")
    map(sb_buf, "n", "<Right>", actions.sidebar_expand, "Expand folder or open request")
    map(sb_buf, "n", "h", actions.sidebar_collapse, "Collapse folder")
    map(sb_buf, "n", "<Left>", actions.sidebar_collapse, "Collapse folder")
    map(sb_buf, "n", "<Tab>", actions.sidebar_toggle_tab, "Switch Requests / History")
    map(sb_buf, "n", "[", function() actions.sidebar_set_tab("requests") end, "Show Requests tab")
    map(sb_buf, "n", "]", function() actions.sidebar_set_tab("history") end, "Show History tab")
    map(sb_buf, "n", "H", function() actions.sidebar_set_tab("requests") end, "Show Requests tab")
    map(sb_buf, "n", "L", function() actions.sidebar_set_tab("history") end, "Show History tab")
    map(sb_buf, "n", "a", actions.sidebar_new_request, "New request in collection")
    map(sb_buf, "n", "A", actions.sidebar_new_folder, "New folder in collection")
    map(sb_buf, "n", "r", actions.sidebar_rename, "Rename item")
    map(sb_buf, "n", "d", actions.sidebar_delete, "Delete item")
    map(sb_buf, "n", "dd", actions.sidebar_delete, "Delete item")
    map(sb_buf, "n", "<Del>", actions.sidebar_delete, "Delete item")
    map(sb_buf, "n", "c", actions.sidebar_duplicate, "Duplicate request")
    vim.b[sb_buf].posting_keymaps_attached = true
  end

  -- URL bar-specific (Insert & Visual modes allowed!)
  if needs_attach(url_buf) then
    map(url_buf, { "n", "i" }, "<CR>", safe_action(actions.send_request), "Send request")
    map(url_buf, "n", "m", actions.select_method, "Select HTTP method")
    vim.b[url_buf].posting_keymaps_attached = true
  end

  -- Request panel-specific (Visual allowed only on Body raw via request.lua)
  if needs_attach(req_buf) then
    map(req_buf, "n", "[", function() actions.cycle_request_tab(-1) end, "Previous request sub-tab")
    map(req_buf, "n", "]", function() actions.cycle_request_tab(1) end, "Next request sub-tab")
    map(req_buf, "n", "a", actions.request_add_row, "Add row (searchable for Headers)")
    map(req_buf, "n", "i", actions.request_insert_or_edit, "Edit row or switch Body to raw")
    map(req_buf, "n", "e", actions.request_edit_row, "Edit Key & Value / field")
    map(req_buf, "n", "<CR>", actions.request_edit_row, "Edit Key & Value / toggle option")
    map(req_buf, "n", "K", actions.request_edit_key, "Edit Key only")
    map(req_buf, "n", "V", actions.request_edit_value, "Edit Value only")
    map(req_buf, "n", "d", actions.request_delete_row, "Delete row")
    map(req_buf, { "n", "i" }, "<M-r>", safe_action(actions.request_toggle_row), "Toggle row enabled")
    map(req_buf, "n", "m", actions.request_cycle_mode, "Cycle Body mode / Auth type")
    map(req_buf, "n", "t", actions.request_cycle_content_type, "Cycle Body Content-Type")
    vim.b[req_buf].posting_keymaps_attached = true
  end

  -- Response panel-specific (read-only: block Visual & Insert modes)
  if needs_attach(resp_buf) then
    lock_readonly_modes(resp_buf)
    map(resp_buf, "n", "[", function() actions.cycle_response_tab(-1) end, "Previous response sub-tab")
    map(resp_buf, "n", "]", function() actions.cycle_response_tab(1) end, "Next response sub-tab")
    map(resp_buf, "n", "/", actions.response_filter, "Filter JSON response (jq)")
    map(resp_buf, "n", "p", actions.response_toggle_pretty, "Toggle pretty/raw JSON")
    map(resp_buf, "n", "y", actions.response_copy, "Copy response body")
    map(resp_buf, "n", "x", actions.extract_variable, "Extract variable from response")
    vim.b[resp_buf].posting_keymaps_attached = true
  end
end

return M
