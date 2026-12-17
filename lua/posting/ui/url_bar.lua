-- =============================================================================
-- lua/posting/ui/url_bar.lua
-- Posting URL Bar: HTTP Method badge + editable URL input + Send/Cancel badge
-- =============================================================================

local state = require("posting.state")
local layout = require("posting.ui.layout")
local highlights = require("posting.ui.highlights")

local M = {}

local ns = vim.api.nvim_create_namespace("posting_url_bar")
local syncing = false
local on_curl_paste_cb = nil
local on_url_change_cb = nil

---@param cb fun(curl_str: string)
function M.on_curl_paste(cb)
  on_curl_paste_cb = cb
end

---@param cb fun(new_url: string)
function M.on_url_change(cb)
  on_url_change_cb = cb
end

--- Synchronously read the URL buffer into the active request's `url`.
function M.sync_from_buf()
  local bufnr = layout.get_buf("url")
  if syncing or not state.get().is_open or not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local text = vim.trim(table.concat(lines, " "))
  if text:match("^curl%s+") and on_curl_paste_cb then
    on_curl_paste_cb(text)
    return
  end
  local req = state.active_request()
  if req.url ~= text then
    req.url = text
    req.dirty = true
    M.render_decorations()
    if on_url_change_cb then
      on_url_change_cb(text)
    end
  end
end

function M.attach_listener()
  local bufnr = layout.get_buf("url")
  if not bufnr or vim.b[bufnr].posting_url_attached then
    return
  end
  vim.b[bufnr].posting_url_attached = true
  vim.api.nvim_buf_attach(bufnr, false, {
    on_lines = function()
      if syncing or not state.get().is_open then
        return
      end
      vim.schedule(function()
        M.sync_from_buf()
      end)
    end,
  })
end

function M.render_decorations()
  local bufnr = layout.get_buf("url")
  if not bufnr then
    return
  end
  local req = state.active_request()
  local method = tostring(req.method or "GET"):upper()
  local m_hl = highlights.method_hl(method)

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)

  -- Left virtual badge: [ GET ▼ ]
  vim.api.nvim_buf_set_extmark(bufnr, ns, 0, 0, {
    virt_text = {
      { " " .. method .. " ▼ ", m_hl },
      { " │ ", "PostingBorder" },
    },
    virt_text_pos = "inline",
  })

  -- Right virtual badge: Send or Cancel
  local right_badge = req.in_flight_id and { " ⏳ Sending (Esc) ", "PostingStatus4xx" }
    or { " M-j Send ", "PostingSendBtn" }
  vim.api.nvim_buf_set_extmark(bufnr, ns, 0, 0, {
    virt_text = { right_badge },
    virt_text_pos = "right_align",
  })

  -- Highlight ${VAR} and $VAR inside URL
  local line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] or ""
  local pos = 1
  while pos <= #line do
    local s, e = line:find("%${[^}]+}", pos)
    if not s then
      s, e = line:find("%$[A-Za-z_][A-Za-z0-9_]*", pos)
    end
    if not s then
      break
    end
    vim.api.nvim_buf_set_extmark(bufnr, ns, 0, s - 1, {
      end_col = e,
      hl_group = "PostingVariable",
    })
    pos = e + 1
  end
end

function M.render()
  local bufnr = layout.get_buf("url")
  if not bufnr then
    return
  end
  local req = state.active_request()
  syncing = true
  vim.bo[bufnr].modifiable = true
  local cur_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local target = req.url or ""
  if #cur_lines ~= 1 or cur_lines[1] ~= target then
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { target })
  end
  syncing = false
  M.render_decorations()
end

return M
