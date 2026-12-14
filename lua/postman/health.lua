-- =============================================================================
-- lua/postman/health.lua
-- :checkhealth postman Integration
-- (Level 8 -> config, utils/treesitter)
-- =============================================================================

local config = require("postman.config")
local treesitter = require("postman.utils.treesitter")

local M = {}

---@param lhs string
---@return table|nil
local function find_existing_keymap(lhs)
  local info = vim.fn.maparg(lhs, "n", false, true)
  if type(info) == "table" and next(info) ~= nil then
    return info
  end
  local term = vim.api.nvim_replace_termcodes(lhs, true, true, true)
  if term ~= lhs then
    info = vim.fn.maparg(term, "n", false, true)
    if type(info) == "table" and next(info) ~= nil then
      return info
    end
  end
  return nil
end

--- Run Neovim health checks for `postman`
function M.check()
  local health = vim.health
  health.start("postman")

  -- 1. Neovim version >= 0.13.0
  local ver = vim.version()
  local ver_str = string.format("%d.%d.%d", ver.major, ver.minor, ver.patch)
  if vim.fn.has("nvim-0.13") == 1 then
    health.ok("Neovim version >= 0.13.0 (detected v" .. ver_str .. ")")
  else
    health.error("Neovim >= 0.13.0 is required (detected v" .. ver_str .. ")")
  end

  -- 2. curl executable & version
  if vim.fn.executable("curl") == 1 then
    local ok_sys, res = pcall(function()
      return vim.system({ "curl", "--version" }, { text = true }):wait()
    end)
    if ok_sys and res and res.code == 0 and type(res.stdout) == "string" then
      local first_line = vim.trim(res.stdout:match("^[^\r\n]+") or "curl")
      health.ok("curl executable found: " .. first_line)
    else
      health.warn("curl executable found in PATH, but failed to query 'curl --version'")
    end
  else
    health.error("curl executable not found in PATH (required for HTTP requests)")
  end

  -- 3. TLS verification configuration
  local cfg = config.get()
  if cfg.tls and cfg.tls.insecure == true then
    health.warn(
      "TLS certificate verification is DISABLED (tls.insecure = true); set tls.insecure = false for secure defaults"
    )
  else
    health.ok("TLS certificate verification is enabled (tls.insecure = false)")
  end

  if cfg.tls and type(cfg.tls.ca_cert) == "string" and cfg.tls.ca_cert ~= "" then
    if vim.uv.fs_access(cfg.tls.ca_cert, "R") then
      health.ok("Custom CA bundle readable: " .. cfg.tls.ca_cert)
    else
      health.warn("Configured tls.ca_cert is not readable: " .. cfg.tls.ca_cert)
    end
  end

  -- 4. Optional plugins (telescope.nvim, which-key.nvim)
  local has_telescope = pcall(require, "telescope.pickers")
  if has_telescope then
    health.ok("telescope.nvim available (enhanced request/history pickers)")
  else
    health.info("telescope.nvim not installed (using native Postman pickers)")
  end

  local has_whichkey = pcall(require, "which-key")
  if has_whichkey then
    health.ok("which-key.nvim available (dynamic keymap hints enabled)")
  else
    health.info("which-key.nvim not loaded/installed (optional keymap hints)")
  end

  -- 5. Treesitter parsers (json, html, http/kulala_http, xml)
  local ts_enabled = not (cfg.ui and cfg.ui.treesitter and cfg.ui.treesitter.enabled == false)
  if not ts_enabled then
    health.info("Treesitter highlighting disabled in config (ui.treesitter.enabled = false)")
  end

  local json_ok, json_err = treesitter.is_available("json")
  if json_ok then
    health.ok("Treesitter parser available: json")
  else
    health.warn("Treesitter parser missing for 'json' (" .. tostring(json_err) .. "); falling back to plain text")
  end

  local html_ok = treesitter.is_available("html")
  if html_ok then
    health.ok("Treesitter parser available: html")
  else
    health.info("Treesitter parser unavailable for 'html' (optional; graceful fallback active)")
  end

  local http_ok = treesitter.is_available("http")
  local kulala_ok = treesitter.is_available("kulala_http")
  if http_ok or kulala_ok then
    local found = {}
    if http_ok then
      table.insert(found, "http")
    end
    if kulala_ok then
      table.insert(found, "kulala_http")
    end
    health.ok("Treesitter parser available: " .. table.concat(found, ", "))
  else
    health.info("Treesitter parser unavailable for 'http'/'kulala_http' (optional; graceful fallback active)")
  end

  local xml_ok = treesitter.is_available("xml")
  if xml_ok then
    health.ok("Treesitter parser available: xml")
  else
    health.info("Treesitter parser unavailable for 'xml' (optional; graceful fallback active)")
  end

  -- 6. Keymap conflict diagnostics (uses package.loaded to preserve strict DAG)
  local km_mod = package.loaded["postman.keymaps"]
  if type(km_mod) == "table" and type(km_mod.get_conflicts) == "function" then
    local km_conflicts = km_mod.get_conflicts()
    local km_registered = type(km_mod.get_registered) == "function" and km_mod.get_registered() or {}
    if cfg.keymaps and cfg.keymaps.enabled == false then
      health.info("Keymaps disabled in config (keymaps.enabled = false)")
    elseif #km_conflicts == 0 then
      health.ok(string.format("Keymaps: %d active bindings registered, 0 conflicts", #km_registered))
    else
      for _, c in ipairs(km_conflicts) do
        local desc = (c.existing_desc and c.existing_desc ~= "") and (" (" .. c.existing_desc .. ")") or ""
        health.warn(
          string.format(
            "Keymap conflict on '%s' for action '%s': occupied by existing mapping%s",
            tostring(c.lhs),
            tostring(c.action),
            desc
          )
        )
      end
    end
  elseif cfg.keymaps and cfg.keymaps.enabled == false then
    health.info("Keymaps disabled in config (keymaps.enabled = false)")
  else
    local prefix = (cfg.keymaps and cfg.keymaps.prefix) or "<leader>p"
    local bindings = (cfg.keymaps and cfg.keymaps.bindings) or {}
    local potential_conflicts = 0
    local keys = vim.tbl_keys(bindings)
    table.sort(keys)
    for _, action in ipairs(keys) do
      local suffix = bindings[action]
      if type(suffix) == "string" and suffix ~= "" then
        local lhs = prefix .. suffix
        local existing = find_existing_keymap(lhs)
        if existing then
          potential_conflicts = potential_conflicts + 1
          local desc = (type(existing.desc) == "string" and existing.desc ~= "") and (" (" .. existing.desc .. ")")
            or ""
          health.warn(
            string.format(
              "Potential keymap conflict on '%s' for '%s': occupied by existing mapping%s",
              lhs,
              action,
              desc
            )
          )
        end
      end
    end
    if potential_conflicts == 0 then
      health.info("Postman keymaps not yet initialized; 0 conflicts detected for prefix '" .. prefix .. "'")
    end
  end
end

return M
