-- =============================================================================
-- lua/postman/config.lua
-- Canonical Configuration Schema, Defaults & Validation (Level 0)
-- =============================================================================

local M = {}

local VALID_LAYOUTS = {
  auto = true,
  ["split-vertical"] = true,
  ["split-horizontal"] = true,
  float = true,
  compact = true,
}

---@return table
local function build_defaults()
  return {
    tls = {
      insecure = false,
      ca_cert = nil,
    },
    timeout = 30,
    follow_redirects = true,
    max_redirects = 10,
    keymaps = {
      enabled = true,
      prefix = "<leader>p",
      warn_on_conflict = true,
      bindings = {
        run = "r",
        select_collection = "c",
        select_env = "e",
        edit_env = "E",
        modify_var = "m",
        studio = "w",
        history = "h",
        view_response = "v",
        extract_var = "x",
        show_variables = "?",
        workspace = "W",
        cancel = "C",
      },
    },
    ui = {
      layout = "auto",
      compact_columns = 110,
      border = "rounded",
      use_telescope = true,
      treesitter = {
        enabled = true,
        max_bytes = 262144, -- 256 KB
      },
      large_response_bytes = 524288, -- 512 KB
      max_pretty_bytes = 524288, -- 512 KB
    },
    history = {
      enabled = true,
      max_entries = 50,
      max_body_bytes = 16384, -- 16 KB
      redact_secrets = true,
      file = vim.fs.joinpath(vim.fn.stdpath("state"), "postman_history.json"),
    },
    discovery = {
      max_depth = 4,
      ignore_dirs = { ".git", "node_modules", ".venv", "venv", "dist", "build", "target" },
    },
  }
end

local current = nil

---@param cfg table
local function validate_config(cfg)
  vim.validate("config", cfg, "table")
  vim.validate("config.tls", cfg.tls, "table")
  vim.validate("config.tls.insecure", cfg.tls.insecure, "boolean")
  vim.validate("config.tls.ca_cert", cfg.tls.ca_cert, "string", true)
  vim.validate("config.timeout", cfg.timeout, function(v)
    return type(v) == "number" and v > 0
  end, "positive number")
  vim.validate("config.follow_redirects", cfg.follow_redirects, "boolean")
  vim.validate("config.max_redirects", cfg.max_redirects, function(v)
    return type(v) == "number" and v >= 0
  end, "non-negative number")

  vim.validate("config.keymaps", cfg.keymaps, "table")
  vim.validate("config.keymaps.enabled", cfg.keymaps.enabled, "boolean")
  vim.validate("config.keymaps.prefix", cfg.keymaps.prefix, function(v)
    return type(v) == "string" and v ~= ""
  end, "non-empty string")
  vim.validate("config.keymaps.warn_on_conflict", cfg.keymaps.warn_on_conflict, "boolean")
  vim.validate("config.keymaps.bindings", cfg.keymaps.bindings, "table")

  vim.validate("config.ui", cfg.ui, "table")
  vim.validate("config.ui.layout", cfg.ui.layout, function(v)
    return type(v) == "string" and VALID_LAYOUTS[v] == true
  end, "one of: auto, split-vertical, split-horizontal, float, compact")
  vim.validate("config.ui.compact_columns", cfg.ui.compact_columns, function(v)
    return type(v) == "number" and v > 0
  end, "positive number")
  vim.validate("config.ui.border", cfg.ui.border, function(v)
    return type(v) == "string" or type(v) == "table"
  end, "string or table")
  vim.validate("config.ui.use_telescope", cfg.ui.use_telescope, "boolean")
  vim.validate("config.ui.treesitter", cfg.ui.treesitter, "table")
  vim.validate("config.ui.treesitter.enabled", cfg.ui.treesitter.enabled, "boolean")
  vim.validate("config.ui.treesitter.max_bytes", cfg.ui.treesitter.max_bytes, function(v)
    return type(v) == "number" and v >= 0
  end, "non-negative number")
  vim.validate("config.ui.large_response_bytes", cfg.ui.large_response_bytes, function(v)
    return type(v) == "number" and v > 0
  end, "positive number")
  vim.validate("config.ui.max_pretty_bytes", cfg.ui.max_pretty_bytes, function(v)
    return type(v) == "number" and v > 0
  end, "positive number")

  vim.validate("config.history", cfg.history, "table")
  vim.validate("config.history.enabled", cfg.history.enabled, "boolean")
  vim.validate("config.history.max_entries", cfg.history.max_entries, function(v)
    return type(v) == "number" and v >= 0
  end, "non-negative number")
  vim.validate("config.history.max_body_bytes", cfg.history.max_body_bytes, function(v)
    return type(v) == "number" and v >= 0
  end, "non-negative number")
  vim.validate("config.history.redact_secrets", cfg.history.redact_secrets, "boolean")
  vim.validate("config.history.file", cfg.history.file, function(v)
    return type(v) == "string" and v ~= ""
  end, "non-empty string")

  vim.validate("config.discovery", cfg.discovery, "table")
  vim.validate("config.discovery.max_depth", cfg.discovery.max_depth, function(v)
    return type(v) == "number" and v >= 0
  end, "non-negative number")
  vim.validate("config.discovery.ignore_dirs", cfg.discovery.ignore_dirs, "table")
end

--- Return a fresh copy of canonical defaults
---@return table
function M.defaults()
  return build_defaults()
end

--- Configure Postman settings, accepting both nested config and legacy flat aliases
---@param opts? table
---@return table
function M.setup(opts)
  vim.validate("opts", opts, "table", true)

  local normalized = {}
  if opts then
    normalized = vim.deepcopy(opts)
    -- Map legacy flat opts.insecure -> tls.insecure (without overriding explicit nested tls.insecure)
    if normalized.insecure ~= nil then
      vim.validate("opts.insecure", normalized.insecure, "boolean")
      normalized.tls = normalized.tls or {}
      if normalized.tls.insecure == nil then
        normalized.tls.insecure = normalized.insecure
      end
      normalized.insecure = nil
    end
  end

  local merged = vim.tbl_deep_extend("force", build_defaults(), normalized)
  validate_config(merged)
  current = merged
  return current
end

--- Get active configuration (initializes defaults lazily if setup() has not run)
---@return table
function M.get()
  if not current then
    current = build_defaults()
  end
  return current
end

--- Reset active configuration back to canonical defaults
---@return table
function M.reset()
  current = build_defaults()
  return current
end

return M
