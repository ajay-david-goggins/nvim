-- =============================================================================
-- lua/posting/keymaps.lua
-- Alt-based Posting shortcuts across Normal/Insert/Visual modes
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

  -- Normal-mode tab & zoom & external tools
  map(bufnr, "n", "<C-o>", "<Nop>", "Block jumplist back in Posting float")
  map(bufnr, "n", "gt", function() actions.cycle_tab(1) end, "Next request tab")
  map(bufnr, "n", "gT", function() actions.cycle_tab(-1) end, "Previous request tab")
  map(bufnr, "n", "<leader>zi", actions.zoom_in, "Zoom in active Posting panel")
  map(bufnr, "n", "<leader>zo", actions.zoom_out, "Zoom out / restore Posting layout")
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

  for _, b in ipairs({ sb_buf, url_buf, req_buf, resp_buf }) do
    if b then
      bind_global_posting_keys(b, actions)
    end
  end

  -- Sidebar-specific
  if sb_buf then
    map(sb_buf, "n", "<CR>", actions.sidebar_open, "Open request or toggle folder")
    map(sb_buf, "n", "<Tab>", actions.sidebar_toggle_tab, "Switch Requests / History")
    map(sb_buf, "n", "a", actions.sidebar_new_request, "New request in collection")
    map(sb_buf, "n", "A", actions.sidebar_new_folder, "New folder in collection")
    map(sb_buf, "n", "r", actions.sidebar_rename, "Rename item")
    map(sb_buf, "n", "d", actions.sidebar_delete, "Delete item")
    map(sb_buf, "n", "c", actions.sidebar_duplicate, "Duplicate request")
  end

  -- URL bar-specific
  if url_buf then
    map(url_buf, { "n", "i" }, "<CR>", safe_action(actions.send_request), "Send request")
    map(url_buf, "n", "m", actions.select_method, "Select HTTP method")
  end

  -- Request panel-specific
  if req_buf then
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
  end

  -- Response panel-specific
  if resp_buf then
    map(resp_buf, "n", "[", function() actions.cycle_response_tab(-1) end, "Previous response sub-tab")
    map(resp_buf, "n", "]", function() actions.cycle_response_tab(1) end, "Next response sub-tab")
    map(resp_buf, "n", "/", actions.response_filter, "Filter JSON response (jq)")
    map(resp_buf, "n", "p", actions.response_toggle_pretty, "Toggle pretty/raw JSON")
    map(resp_buf, "n", "y", actions.response_copy, "Copy response body")
    map(resp_buf, "n", "x", actions.extract_variable, "Extract variable from response")
  end
end

return M
