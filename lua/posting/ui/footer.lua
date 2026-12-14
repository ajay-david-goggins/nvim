-- =============================================================================
-- lua/posting/ui/footer.lua
-- Posting contextual bottom footer showing active pane keybindings
-- =============================================================================

local state = require("posting.state")
local layout = require("posting.ui.layout")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_footer")

local CONTEXT_HINTS = {
  sidebar = {
    { "^o", "Jump" },
    { "M-h", "Hide" },
    { "Tab", "Req/Hist" },
    { "Enter", "Open" },
    { "a", "New Req" },
    { "A", "New Dir" },
    { "r", "Rename" },
    { "d", "Delete" },
    { "^p", "Palette" },
    { "F1", "Help" },
  },
  url = {
    { "^o", "Jump" },
    { "M-j", "Send" },
    { "^t", "Method" },
    { "^s", "Save" },
    { "M-h", "Sidebar" },
    { "^p", "Palette" },
    { "F1", "Help" },
  },
  request = {
    { "^o", "Jump" },
    { "M-j", "Send" },
    { "[]", "Sub-tab" },
    { "a", "Add" },
    { "e/K/V", "Edit" },
    { "^r", "Toggle" },
    { "M-z", "Expand" },
    { "^p", "Palette" },
  },
  response = {
    { "^o", "Jump" },
    { "[]", "Sub-tab" },
    { "/", "jq" },
    { "y", "Copy" },
    { "x", "Extract" },
    { "M-z", "Expand" },
    { "F4", "$EDITOR" },
    { "^p", "Palette" },
  },
}

function M.render()
  local bufnr = layout.get_buf("footer")
  local winid = layout.get_win("footer")
  if not bufnr or not winid then
    return
  end

  local st = state.get()
  local hints = CONTEXT_HINTS[st.focused_pane] or CONTEXT_HINTS.url
  local parts = { " " }
  local key_spans = {}
  local col = 1

  for _, item in ipairs(hints) do
    local k = " " .. item[1] .. " "
    local d = " " .. item[2] .. "  "
    table.insert(key_spans, { s = col, e = col + #k })
    table.insert(parts, k)
    col = col + #k
    table.insert(parts, d)
    col = col + #d
  end

  local line = table.concat(parts, "")
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { line })
  vim.bo[bufnr].modifiable = false

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for _, sp in ipairs(key_spans) do
    vim.api.nvim_buf_set_extmark(bufnr, ns, 0, sp.s, {
      end_col = sp.e,
      hl_group = "PostingFooterKey",
    })
  end
end

return M
