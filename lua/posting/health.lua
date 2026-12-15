-- =============================================================================
-- lua/posting/health.lua
-- :checkhealth posting diagnostics
-- =============================================================================

local config = require("posting.config")

local M = {}

function M.check()
  vim.health.start("posting")

  if vim.fn.has("nvim-0.10") == 1 then
    vim.health.ok("Neovim >= 0.10 (" .. tostring(vim.version()) .. ")")
  else
    vim.health.error("Neovim >= 0.10 required for vim.system()")
  end

  if vim.fn.executable("curl") == 1 then
    vim.health.ok("curl found: " .. vim.fn.exepath("curl"))
  else
    vim.health.error("curl not found in PATH (required for HTTP requests)")
  end

  if vim.fn.executable("jq") == 1 then
    vim.health.ok("jq found: " .. vim.fn.exepath("jq") .. " (JSON formatting & / filtering)")
  else
    vim.health.warn("jq not found (optional: JSON pretty-printing & / filtering disabled)")
  end

  local dir = config.resolve_collection_dir()
  vim.health.info("Active collection directory: " .. dir)
end

return M
