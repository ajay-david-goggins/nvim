-- =============================================================================
-- lua/posting/ui/header.lua
-- Posting top header bar: App title, collection context, and active environment
-- =============================================================================

local state = require("posting.state")
local layout = require("posting.ui.layout")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_header")

function M.render()
  local bufnr = layout.get_buf("header")
  local winid = layout.get_win("header")
  if not bufnr or not winid then
    return
  end

  local st = state.get()
  local width = vim.api.nvim_win_get_width(winid)
  local col_name = st.collection_dir and vim.fn.fnamemodify(st.collection_dir, ":t") or "default"
  local user_host = (vim.env.USER or "user") .. "@" .. (vim.uv.os_gethostname() or "localhost")

  local left = " 󰘦 Posting  •  " .. col_name .. "  (" .. user_host .. ")"
  local env_badge = " env: " .. (st.active_env or "default") .. " "
  local pad = math.max(1, width - vim.fn.strdisplaywidth(left) - vim.fn.strdisplaywidth(env_badge) - 1)
  local line = left .. string.rep(" ", pad) .. env_badge .. " "

  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { line })
  vim.bo[bufnr].modifiable = false

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local host_start = left:find("%(")
  if host_start then
    vim.api.nvim_buf_set_extmark(bufnr, ns, 0, host_start - 1, {
      end_col = #left,
      hl_group = "PostingHeaderHost",
    })
  end
  local env_start = #left + pad
  vim.api.nvim_buf_set_extmark(bufnr, ns, 0, env_start, {
    end_col = env_start + #env_badge,
    hl_group = "PostingHeaderEnv",
  })
end

return M
