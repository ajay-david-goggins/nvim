-- =============================================================================
-- lua/postman/utils/treesitter.lua
-- Optional Treesitter Attachment & Graceful Fallback Helper (Level 1 -> config)
-- =============================================================================

local config = require("postman.config")

local M = {}

--- Check whether a Treesitter parser for `lang` is available in runtime
---@param lang string
---@return boolean, string|nil
function M.is_available(lang)
  if type(lang) ~= "string" or lang == "" then
    return false, "Language name is empty"
  end
  if not vim.treesitter or not vim.treesitter.language or not vim.treesitter.language.add then
    return false, "Neovim Treesitter API unavailable"
  end
  local ok, added, err = pcall(vim.treesitter.language.add, lang)
  if not ok then
    return false, tostring(added)
  end
  if not added then
    return false, tostring(err or ("Parser unavailable for " .. lang))
  end
  return true, nil
end

--- Safely attach Treesitter highlighting to a buffer if enabled, within size threshold,
--- and parser exists. Falls back gracefully when parser is missing (e.g., xml/http).
---@param bufnr integer
---@param lang string
---@param byte_size? integer
---@return boolean, string|nil
function M.attach(bufnr, lang, byte_size)
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then
    return false, "Invalid buffer"
  end
  if type(lang) ~= "string" or lang == "" then
    return false, "Empty language"
  end

  local cfg = config.get()
  local ts_cfg = (cfg.ui and cfg.ui.treesitter) or {}
  if ts_cfg.enabled == false then
    return false, "Treesitter highlighting disabled in config"
  end

  local max_bytes = ts_cfg.max_bytes or 262144
  if type(byte_size) == "number" and byte_size > max_bytes then
    return false, string.format("Payload size (%d bytes) exceeds treesitter.max_bytes (%d)", byte_size, max_bytes)
  end

  local ok_parser, parser, parser_err = pcall(vim.treesitter.get_parser, bufnr, lang)
  if not ok_parser then
    return false, "Treesitter get_parser error: " .. tostring(parser)
  end
  if parser == nil then
    return false, tostring(parser_err or ("No Treesitter parser for '" .. lang .. "'"))
  end

  local ok_start, start_err = pcall(vim.treesitter.start, bufnr, lang)
  if not ok_start then
    return false, "Treesitter start failed: " .. tostring(start_err)
  end

  return true, nil
end

--- Safely detach Treesitter from a buffer
---@param bufnr integer
function M.detach(bufnr)
  if type(bufnr) == "number" and vim.api.nvim_buf_is_valid(bufnr) then
    pcall(vim.treesitter.stop, bufnr)
  end
end

return M
