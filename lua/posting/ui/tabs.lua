-- =============================================================================
-- lua/posting/ui/tabs.lua
-- Posting Request Tabs bar (row 1): multi-tab strip with method & dirty badges
-- =============================================================================

local state = require("posting.state")
local layout = require("posting.ui.layout")
local highlights = require("posting.ui.highlights")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_tabs")

function M.render()
  local bufnr = layout.get_buf("tabs")
  local winid = layout.get_win("tabs")
  if not bufnr or not winid then
    return
  end

  local st = state.get()
  local parts = { " " }
  local spans = {}
  local col = 1

  for i, req in ipairs(st.tabs) do
    local is_active = (i == st.active_tab_idx)
    local method = tostring(req.method or "GET"):upper()
    local name = tostring(req.name or "Untitled")
    if #name > 22 then
      name = name:sub(1, 21) .. "…"
    end
    local dirty = req.dirty and " •" or ""
    local prefix = is_active and "▌" or " "
    local label = string.format("%s%s %s%s ", prefix, method, name, dirty)

    local start_col = col
    local end_col = start_col + #label
    table.insert(parts, label)
    table.insert(spans, {
      start_col = start_col,
      end_col = end_col,
      active = is_active,
      method = method,
      method_start = start_col + #prefix,
      method_end = start_col + #prefix + #method,
      dirty = req.dirty,
    })
    col = end_col

    if i < #st.tabs then
      table.insert(parts, "│")
      col = col + #"│"
    end
  end

  table.insert(parts, "  [+ M-n]")
  local line = table.concat(parts, "")

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { line })
  vim.bo[bufnr].modifiable = false

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for _, sp in ipairs(spans) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, 0, sp.start_col, {
      end_col = sp.end_col,
      hl_group = sp.active and "PostingTabActive" or "PostingTabInactive",
    })
    vim.api.nvim_buf_set_extmark(bufnr, ns, 0, sp.method_start, {
      end_col = sp.method_end,
      hl_group = highlights.method_hl(sp.method),
    })
  end
end

return M
