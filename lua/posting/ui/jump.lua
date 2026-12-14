-- =============================================================================
-- lua/posting/ui/jump.lua
-- Posting Jump Mode (Ctrl+O): EasyMotion-style single-key focus jumping
-- =============================================================================

local state = require("posting.state")
local layout = require("posting.ui.layout")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_jump")

local TARGETS = {
  s = { pane = "sidebar", desc = "Sidebar" },
  l = { pane = "url", desc = "URL Bar" },
  m = { action = "method", desc = "HTTP Method" },
  q = { pane = "request", tab = "headers", desc = "Request: Headers" },
  w = { pane = "request", tab = "body", desc = "Request: Body" },
  e = { pane = "request", tab = "path", desc = "Request: Path" },
  r = { pane = "request", tab = "query", desc = "Request: Query" },
  t = { pane = "request", tab = "auth", desc = "Request: Auth" },
  y = { pane = "request", tab = "info", desc = "Request: Info" },
  u = { pane = "request", tab = "options", desc = "Request: Options" },
  a = { pane = "response", tab = "body", desc = "Response: Body" },
  d = { pane = "response", tab = "headers", desc = "Response: Headers" },
  f = { pane = "response", tab = "cookies", desc = "Response: Cookies" },
  g = { pane = "response", tab = "trace", desc = "Response: Trace" },
}

local function clear_overlays()
  for _, bufnr in pairs(layout.all_bufs()) do
    if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    end
  end
end

local function place_badge(bufnr, row, col, label)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, row, col, {
    virt_text = { { " " .. label .. " ", "PostingJumpLabel" } },
    virt_text_pos = "overlay",
    priority = 200,
  })
end

---@param actions table
function M.activate(actions)
  clear_overlays()

  place_badge(layout.get_buf("sidebar"), 0, 0, "S")
  place_badge(layout.get_buf("url"), 0, 0, "L")

  local req_buf = layout.get_buf("request")
  if req_buf then
    local req_labels = { "Q", "W", "E", "R", "T", "Y", "U" }
    local col = 1
    for i, lbl in ipairs(req_labels) do
      place_badge(req_buf, 0, col, lbl)
      col = col + 9
      if i >= 7 then
        break
      end
    end
  end

  local resp_buf = layout.get_buf("response")
  if resp_buf then
    local resp_labels = { "A", "D", "F", "G" }
    local col = 1
    for _, lbl in ipairs(resp_labels) do
      place_badge(resp_buf, 0, col, lbl)
      col = col + 9
    end
  end

  vim.cmd("redraw")

  local ok, ch = pcall(vim.fn.getcharstr)
  clear_overlays()
  if not ok or not ch or ch == "\27" then
    return
  end

  local target = TARGETS[ch:lower()]
  if not target then
    return
  end

  local st = state.get()
  if target.action == "method" and actions.select_method then
    actions.select_method()
    return
  end
  if target.pane == "request" and target.tab then
    st.request_tab = target.tab
  elseif target.pane == "response" and target.tab then
    st.response_tab = target.tab
  end
  if target.pane == "sidebar" and not st.show_sidebar then
    st.show_sidebar = true
  end
  if actions.render_all then
    actions.render_all()
  end
  layout.focus_pane(target.pane)
end

return M
