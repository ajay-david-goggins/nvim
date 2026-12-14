-- =============================================================================
-- lua/posting/ui/highlights.lua
-- Posting TUI highlight groups harmonized with Dracula / active colorscheme
-- =============================================================================

local M = {}

local function hl(name, opts)
  vim.api.nvim_set_hl(0, name, opts)
end

--- Register all Posting highlight groups (safe to re-run on ColorScheme change)
function M.setup()
  -- Base surfaces (Dracula-inspired dark TUI palette)
  hl("PostingNormal", { fg = "#f8f8f2", bg = "#1e1f29" })
  hl("PostingSidebar", { fg = "#f8f8f2", bg = "#191a21" })
  hl("PostingHeader", { fg = "#f8f8f2", bg = "#282a36", bold = true })
  hl("PostingHeaderEnv", { fg = "#1e1f29", bg = "#bd93f9", bold = true })
  hl("PostingHeaderHost", { fg = "#6272a4", bg = "#282a36" })
  hl("PostingFooter", { fg = "#6272a4", bg = "#191a21" })
  hl("PostingFooterKey", { fg = "#8be9fd", bg = "#282a36", bold = true })
  hl("PostingFooterDesc", { fg = "#f8f8f2", bg = "#191a21" })

  -- Borders & Focus indicators (Posting uses crisp accent borders on focused pane)
  hl("PostingBorder", { fg = "#44475a", bg = "#1e1f29" })
  hl("PostingBorderFocus", { fg = "#bd93f9", bg = "#1e1f29", bold = true })
  hl("PostingTitle", { fg = "#6272a4", bg = "#1e1f29", bold = true })
  hl("PostingTitleFocus", { fg = "#bd93f9", bg = "#1e1f29", bold = true })

  -- Tabs (Request tabs & Panel sub-tabs)
  hl("PostingTabActive", { fg = "#f8f8f2", bg = "#44475a", bold = true })
  hl("PostingTabInactive", { fg = "#6272a4", bg = "#1e1f29" })
  hl("PostingTabAccent", { fg = "#bd93f9", bg = "#44475a", bold = true })
  hl("PostingTabDirty", { fg = "#ffb86c", bg = "#44475a", bold = true })
  hl("PostingSubTabActive", { fg = "#8be9fd", bg = "#282a36", bold = true, underline = true })
  hl("PostingSubTabInactive", { fg = "#6272a4", bg = "#1e1f29" })

  -- HTTP Methods (Posting signature colors)
  hl("PostingMethodGET", { fg = "#50fa7b", bold = true })
  hl("PostingMethodPOST", { fg = "#8be9fd", bold = true })
  hl("PostingMethodPUT", { fg = "#ffb86c", bold = true })
  hl("PostingMethodPATCH", { fg = "#ff79c6", bold = true })
  hl("PostingMethodDELETE", { fg = "#ff5555", bold = true })
  hl("PostingMethodHEAD", { fg = "#bd93f9", bold = true })
  hl("PostingMethodOPTIONS", { fg = "#f1fa8c", bold = true })

  -- URL Bar & Variables
  hl("PostingUrl", { fg = "#f8f8f2", bg = "#1e1f29" })
  hl("PostingVariable", { fg = "#ffb86c", bold = true })
  hl("PostingSendBtn", { fg = "#1e1f29", bg = "#50fa7b", bold = true })

  -- Status codes
  hl("PostingStatus2xx", { fg = "#1e1f29", bg = "#50fa7b", bold = true })
  hl("PostingStatus3xx", { fg = "#1e1f29", bg = "#8be9fd", bold = true })
  hl("PostingStatus4xx", { fg = "#1e1f29", bg = "#ffb86c", bold = true })
  hl("PostingStatus5xx", { fg = "#f8f8f2", bg = "#ff5555", bold = true })
  hl("PostingStatusErr", { fg = "#f8f8f2", bg = "#ff5555", bold = true })
  hl("PostingMeta", { fg = "#6272a4" })
  hl("PostingMetaVal", { fg = "#f1fa8c", bold = true })

  -- Sidebar tree & selection
  hl("PostingTreeFolder", { fg = "#bd93f9", bold = true })
  hl("PostingTreeSelected", { fg = "#f8f8f2", bg = "#44475a", bold = true })
  hl("PostingMuted", { fg = "#6272a4", italic = true })
  hl("PostingDisabled", { fg = "#6272a4", strikethrough = true })

  -- Key-Value tables
  hl("PostingTableKey", { fg = "#8be9fd" })
  hl("PostingTableVal", { fg = "#f8f8f2" })
  hl("PostingTableCheck", { fg = "#50fa7b", bold = true })
  hl("PostingTableUncheck", { fg = "#6272a4" })

  -- Jump Mode & Command Palette
  hl("PostingJumpLabel", { fg = "#1e1f29", bg = "#ff79c6", bold = true })
  hl("PostingPaletteBorder", { fg = "#8be9fd", bg = "#282a36", bold = true })
  hl("PostingPaletteMatch", { fg = "#50fa7b", bold = true })
  hl("PostingPaletteKey", { fg = "#bd93f9", bold = true })
end

---@param method string
---@return string
function M.method_hl(method)
  local m = tostring(method or "GET"):upper()
  local known = {
    GET = "PostingMethodGET",
    POST = "PostingMethodPOST",
    PUT = "PostingMethodPUT",
    PATCH = "PostingMethodPATCH",
    DELETE = "PostingMethodDELETE",
    HEAD = "PostingMethodHEAD",
    OPTIONS = "PostingMethodOPTIONS",
  }
  return known[m] or "PostingMethodGET"
end

---@param status integer|nil
---@return string
function M.status_hl(status)
  local s = tonumber(status)
  if not s or s <= 0 then
    return "PostingStatusErr"
  elseif s < 300 then
    return "PostingStatus2xx"
  elseif s < 400 then
    return "PostingStatus3xx"
  elseif s < 500 then
    return "PostingStatus4xx"
  end
  return "PostingStatus5xx"
end

return M
