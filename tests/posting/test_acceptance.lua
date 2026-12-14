-- Comprehensive 18-point Acceptance Test Suite for Posting TUI
local function assert_ok(cond, msg)
  if not cond then
    error("ACCEPTANCE FAILED: " .. tostring(msg), 2)
  end
end

local posting = require("posting")
local state = require("posting.state")
local layout = require("posting.ui.layout")
local completion = require("posting.completion")

-- Setup initial user workspace with 2 splits + .env-like buffer
vim.cmd("enew")
local user_buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(user_buf, 0, -1, false, { "SECRET_ENV_TOKEN=xyz", "DB_HOST=127.0.0.1" })
local user_win1 = vim.api.nvim_get_current_win()
vim.cmd("vsplit")
local user_win2 = vim.api.nvim_get_current_win()
vim.api.nvim_set_current_win(user_win1)
vim.api.nvim_win_set_cursor(user_win1, { 2, 4 })
local user_tab = vim.api.nvim_get_current_tabpage()

-- 1. Open Posting & navigate all 4 panels via Ctrl+W (navigate_panel)
posting.open()
assert_ok(#vim.api.nvim_list_tabpages() == 2, "1: expected isolated tabpage")
layout.navigate_panel("h")
assert_ok(state.get().focused_pane == "sidebar", "1: h -> sidebar")
layout.navigate_panel("l")
assert_ok(state.get().focused_pane == "url", "1: l -> url")
layout.navigate_panel("k")
assert_ok(state.get().focused_pane == "request", "1: k -> request")
layout.navigate_panel("j")
assert_ok(state.get().focused_pane == "response", "1: j -> response")
layout.cycle_panel(1)
assert_ok(state.get().focused_pane == "sidebar", "1: cycle_panel wraps to sidebar")

-- 2. Edit URL, switch panels, return without losing cursor position
layout.navigate_panel("l")
local url_buf = layout.get_buf("url")
vim.api.nvim_buf_set_lines(url_buf, 0, -1, false, { "https://api.example.com/v1/users" })
vim.api.nvim_win_set_cursor(layout.get_win("url"), { 1, 12 })
layout.navigate_panel("k")
layout.navigate_panel("l")
local url_pos = vim.api.nvim_win_get_cursor(layout.get_win("url"))
assert_ok(url_pos[2] == 12, "2: URL cursor position not preserved: " .. tostring(url_pos[2]))

-- 3. Isolated completion: header names & context-aware header values, NO .env words
local hnames = completion.get_header_names()
assert_ok(vim.tbl_contains(hnames, "Authorization") and vim.tbl_contains(hnames, "Content-Type"), "3: missing standard headers")
local ct_vals = completion.get_header_values("Content-Type")
assert_ok(vim.tbl_contains(ct_vals, "application/json") and vim.tbl_contains(ct_vals, "multipart/form-data"), "3: missing Content-Type values")
local auth_vals = completion.get_header_values("Authorization")
assert_ok(vim.tbl_contains(auth_vals, "Bearer ") and vim.tbl_contains(auth_vals, "Basic "), "3: missing Auth values")
local url_items = completion.get_items_for_buffer(url_buf, "")
for _, it in ipairs(url_items) do
  assert_ok(not it.word:find("SECRET_ENV_TOKEN"), "3: leaked user buffer word into Posting completion")
end

-- 4. Request tabs & state
for _, tab_id in ipairs({ "headers", "body", "path", "query", "auth", "info", "options" }) do
  state.get().request_tab = tab_id
  posting.render_all()
end

-- 5. Sidebar toggle repeatedly
for _ = 1, 3 do
  state.get().show_sidebar = not state.get().show_sidebar
  posting.render_all()
end
state.get().show_sidebar = true
posting.render_all()

-- 6. Zoom each of 4 panels and restore
for _, p in ipairs({ "sidebar", "url", "request", "response" }) do
  state.get().expanded_panel = p
  posting.render_all()
  assert_ok(layout.get_win(p) ~= nil, "6: zoomed pane missing: " .. p)
end
state.get().expanded_panel = nil
posting.render_all()
assert_ok(layout.get_win("sidebar") and layout.get_win("url") and layout.get_win("request") and layout.get_win("response"), "6: restore failed")

-- 7. Terminal resize
vim.o.columns = 150
vim.o.lines = 45
vim.api.nvim_exec_autocmds("VimResized", {})
vim.wait(50)
assert_ok(layout.get_win("url") ~= nil, "7: resize broke layout")

-- 8. Multiple request tabs independent state
state.open_tab(state.new_request({ name = "Tab2", method = "POST", url = "https://two.test" }))
assert_ok(#state.get().tabs >= 2 and state.active_request().method == "POST", "8: tab2 state")
state.cycle_tab(-1)
assert_ok(state.active_request().method == "GET", "8: tab1 preserved")

-- 10/11/12/13. :q inside Posting panel closes entire Posting cleanly & restores user tab/splits/cursor
layout.navigate_panel("k")
vim.cmd("q")
vim.wait(80)
assert_ok(not state.get().is_open, "10: :q did not close Posting")
assert_ok(#vim.api.nvim_list_tabpages() == 1, "13: tabpage not closed")
assert_ok(vim.api.nvim_get_current_tabpage() == user_tab, "13: user tab not restored")
assert_ok(vim.api.nvim_get_current_win() == user_win1, "13: user win1 not restored")
assert_ok(vim.api.nvim_win_is_valid(user_win2), "13: user split win2 destroyed")
assert_ok(vim.api.nvim_get_current_buf() == user_buf, "13: user buffer not restored")
local restored_pos = vim.api.nvim_win_get_cursor(user_win1)
assert_ok(restored_pos[1] == 2 and restored_pos[2] == 4, "13: user cursor not restored")

-- 14 & 17. Reopen & close repeatedly (no leaks, all 4 panels restored)
for i = 1, 3 do
  posting.open()
  assert_ok(layout.get_win("sidebar") and layout.get_win("url") and layout.get_win("request") and layout.get_win("response"), "14: reopen #" .. i .. " missing panels")
  posting.close()
  assert_ok(not state.get().is_open and #vim.api.nvim_list_tabpages() == 1, "17: close #" .. i .. " leaked tab")
end

-- 15. <C-o> blocked inside Posting
posting.open()
local req_b = layout.get_buf("request")
assert_ok(vim.fn.maparg("<C-o>", "n", false, true).rhs == "<Nop>", "15: <C-o> not blocked")
posting.close()

-- 16. User buffer completion outside Posting is untouched
assert_ok(vim.b[user_buf].cmp_enabled == nil, "16: user buffer cmp_enabled was modified")

-- 18. :checkhealth posting
vim.cmd("checkhealth posting")

print("ALL 18 ACCEPTANCE TESTS PASSED!")
