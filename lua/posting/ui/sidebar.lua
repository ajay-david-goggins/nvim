-- =============================================================================
-- lua/posting/ui/sidebar.lua
-- Posting Left Sidebar: Collections (Requests tree) & History tabs
-- =============================================================================

local state = require("posting.state")
local layout = require("posting.ui.layout")
local highlights = require("posting.ui.highlights")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_sidebar")
local line_items = {} -- map 1-based line_nr -> node or history entry
local expanded_dirs = {}

---@param path string
---@return boolean
function M.is_expanded(path)
  if expanded_dirs[path] == nil then
    expanded_dirs[path] = true
  end
  return expanded_dirs[path]
end

---@param path string
function M.toggle_folder(path)
  expanded_dirs[path] = not M.is_expanded(path)
end

---@param path string
---@param expanded boolean|nil
function M.set_expanded(path, expanded)
  if path and path ~= "" then
    expanded_dirs[path] = expanded
  end
end

---@return table<string, boolean>
function M.get_expanded_map()
  return expanded_dirs
end

---@return table|nil
function M.get_selected_item()
  local winid = layout.get_win("sidebar")
  if not winid then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(winid)[1]
  return line_items[row]
end

local function flatten_tree(nodes, out)
  for _, node in ipairs(nodes or {}) do
    table.insert(out, node)
    if node.type == "folder" and M.is_expanded(node.path) and node.children then
      flatten_tree(node.children, out)
    end
  end
end

function M.render()
  local bufnr = layout.get_buf("sidebar")
  local winid = layout.get_win("sidebar")
  if not bufnr or not winid then
    return
  end

  local st = state.get()
  local width = vim.api.nvim_win_get_width(winid)
  line_items = {}

  local lines = {}
  local hls = {}

  -- Sub-tab header row (Requests | History)
  local req_lbl = st.sidebar_tab == "requests" and " [Requests] " or "  Requests  "
  local hist_lbl = st.sidebar_tab == "history" and " [History] " or "  History  "
  local tab_line = req_lbl .. "│" .. hist_lbl
  table.insert(lines, tab_line)
  table.insert(hls, {
    row = 0,
    s = 0,
    e = #req_lbl,
    hl = st.sidebar_tab == "requests" and "PostingSubTabActive" or "PostingSubTabInactive",
  })
  table.insert(hls, {
    row = 0,
    s = #req_lbl + #"│",
    e = #tab_line,
    hl = st.sidebar_tab == "history" and "PostingSubTabActive" or "PostingSubTabInactive",
  })
  table.insert(lines, string.rep("─", math.max(1, width)))
  table.insert(hls, { row = 1, s = 0, e = -1, hl = "PostingBorder" })

  if st.sidebar_tab == "requests" then
    local flat = {}
    flatten_tree(st.collection_tree, flat)
    if #flat == 0 then
      table.insert(lines, "")
      table.insert(lines, "  No requests yet")
      table.insert(lines, "  Press 'a' to create")
      table.insert(lines, "  Press 'A' for folder")
      table.insert(hls, { row = 3, s = 0, e = -1, hl = "PostingMuted" })
      table.insert(hls, { row = 4, s = 0, e = -1, hl = "PostingMuted" })
      table.insert(hls, { row = 5, s = 0, e = -1, hl = "PostingMuted" })
    else
      for _, node in ipairs(flat) do
        local row_idx = #lines
        local indent = string.rep("  ", node.depth or 0)
        if node.type == "folder" then
          local arrow = M.is_expanded(node.path) and "▾ " or "▸ "
          local text = " " .. indent .. arrow .. "󰉋 " .. node.name
          table.insert(lines, text)
          table.insert(hls, { row = row_idx, s = 0, e = -1, hl = "PostingTreeFolder" })
          line_items[row_idx + 1] = node
        else
          local method = tostring(node.method or "GET"):upper()
          local pad_m = string.format("%-6s", method:sub(1, 6))
          local prefix = " " .. indent .. "  "
          local text = prefix .. pad_m .. " " .. node.name
          table.insert(lines, text)
          table.insert(hls, {
            row = row_idx,
            s = #prefix,
            e = #prefix + #pad_m,
            hl = highlights.method_hl(method),
          })
          line_items[row_idx + 1] = node
        end
      end
    end
  else
    -- History tab
    local hist = st.history or {}
    if #hist == 0 then
      table.insert(lines, "")
      table.insert(lines, "  No history yet")
      table.insert(lines, "  Send a request (^j)")
      table.insert(hls, { row = 3, s = 0, e = -1, hl = "PostingMuted" })
      table.insert(hls, { row = 4, s = 0, e = -1, hl = "PostingMuted" })
    else
      for i = #hist, 1, -1 do
        local entry = hist[i]
        local row_idx = #lines
        local status_str = entry.status and tostring(entry.status) or "ERR"
        local method = tostring(entry.method or "GET"):upper()
        local label = entry.name or entry.url or "Request"
        local text = string.format(" %s %-4s %s", status_str, method:sub(1, 4), label)
        table.insert(lines, text)
        table.insert(hls, {
          row = row_idx,
          s = 1,
          e = 1 + #status_str,
          hl = highlights.status_hl(entry.status),
        })
        table.insert(hls, {
          row = row_idx,
          s = 2 + #status_str,
          e = 2 + #status_str + 4,
          hl = highlights.method_hl(method),
        })
        line_items[row_idx + 1] = { type = "history", entry = entry }
      end
    end
  end

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for _, h in ipairs(hls) do
    local end_col = h.e == -1 and #lines[h.row + 1] or h.e
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, h.row, h.s, {
      end_col = end_col,
      hl_group = h.hl,
    })
  end

  -- Keep cursor on a valid item line (>= 3)
  local cur = vim.api.nvim_win_get_cursor(winid)
  if cur[1] < 3 and #lines >= 3 then
    pcall(vim.api.nvim_win_set_cursor, winid, { 3, 0 })
  end
end

return M
