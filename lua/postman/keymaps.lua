-- =============================================================================
-- lua/postman/keymaps.lua
-- Collision-Safe Keymap Registration, Custom Prefix & Dynamic Which-Key Sync
-- (Level 8 -> config; NEVER requires postman.init)
-- =============================================================================

local config = require("postman.config")

local M = {}

local WHICHKEY_AUGROUP = "PostmanKeymapsWhichKey"

local registered = {}
local conflicts = {}

local ACTION_SPECS = {
  { name = "run", desc = "  [P]ostman [R]un request" },
  { name = "select_collection", desc = "  [P]ostman select [C]ollection" },
  { name = "select_env", desc = "  [P]ostman select [E]nvironment" },
  { name = "edit_env", desc = "  [P]ostman [E]dit environment JSON (split)" },
  { name = "modify_var", desc = "  [P]ostman [M]odify variable interactively" },
  { name = "studio", desc = "  [P]ostman Request Studio (edit payload)" },
  { name = "workspace", desc = "  [P]ostman [W]orkspace (Studio + Response)" },
  { name = "history", desc = "  [P]ostman [H]istory browser" },
  { name = "view_response", desc = "  [P]ostman [V]iew last response" },
  { name = "extract_var", alias = "extract_variable", desc = "  [P]ostman e[X]tract var from response" },
  { name = "show_variables", desc = "  [P]ostman show active variables" },
  { name = "manage_variables", desc = "  [P]ostman manage [V]ariables" },
  { name = "cancel", desc = "  [P]ostman [C]ancel active request" },
  { name = "switch_layout", desc = "  [P]ostman switch workspace [L]ayout" },
  { name = "run_chain", desc = "  [P]ostman [R]un request chain" },
  { name = "duplicate_request", desc = "  [P]ostman [D]uplicate request" },
  { name = "new_collection", desc = "  [P]ostman [N]ew collection" },
  { name = "save_collection", desc = "  [P]ostman [S]ave collection" },
  { name = "import_collection", desc = "  [P]ostman [I]mport collection" },
  { name = "export_collection", desc = "  [P]ostman [E]xport collection" },
}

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

---@param prefix string
---@param active_entries table[]
local function sync_whichkey(prefix, active_entries)
  pcall(vim.api.nvim_del_augroup_by_name, WHICHKEY_AUGROUP)

  if #active_entries == 0 then
    return
  end

  local specs = {
    { prefix, group = "[P]ostman / API Client" },
  }
  for _, entry in ipairs(active_entries) do
    table.insert(specs, {
      entry.lhs,
      desc = entry.desc,
    })
  end

  local function try_register()
    local ok, wk = pcall(require, "which-key")
    if ok and type(wk) == "table" and type(wk.add) == "function" then
      pcall(wk.add, specs)
      return true
    end
    return false
  end

  if vim.v.vim_did_enter == 1 or package.loaded["which-key"] ~= nil then
    try_register()
    return
  end

  -- Defer until VimEnter so lazy-loaded which-key.nvim finishes wk.setup() first
  local group = vim.api.nvim_create_augroup(WHICHKEY_AUGROUP, { clear = true })
  vim.api.nvim_create_autocmd("VimEnter", {
    group = group,
    once = true,
    callback = function()
      vim.schedule(function()
        try_register()
      end)
    end,
  })
end

--- Clear all Postman-registered normal-mode keymaps cleanly without touching user mappings
function M.clear()
  pcall(vim.api.nvim_del_augroup_by_name, WHICHKEY_AUGROUP)

  for _, rec in ipairs(registered) do
    local existing = find_existing_keymap(rec.lhs)
    if existing and (existing.callback == rec.callback or existing.desc == rec.desc) then
      pcall(vim.keymap.del, "n", rec.lhs)
    end
  end

  registered = {}
  conflicts = {}
end

--- Return a copy of active Postman keymaps registered by setup()
---@return table[]
function M.get_registered()
  return vim.deepcopy(registered)
end

--- Return a copy of keymap conflicts detected during the last setup()
---@return table[]
function M.get_conflicts()
  return vim.deepcopy(conflicts)
end

--- Register Postman normal-mode keymaps without overwriting existing mappings
---@param actions table<string, function>
---@param opts? { enabled?: boolean, prefix?: string, warn_on_conflict?: boolean, bindings?: table<string, string|false> }
---@return table[], table[]
function M.setup(actions, opts)
  M.clear()

  actions = type(actions) == "table" and actions or {}

  local cfg_km = vim.deepcopy(config.get().keymaps or {})
  local incoming = opts
  if
    type(incoming) == "table"
    and type(incoming.keymaps) == "table"
    and incoming.enabled == nil
    and incoming.prefix == nil
    and incoming.bindings == nil
  then
    incoming = incoming.keymaps
  end

  local incoming_bindings = (type(incoming) == "table" and type(incoming.bindings) == "table") and incoming.bindings
    or nil
  local merged = vim.tbl_deep_extend("force", cfg_km, type(incoming) == "table" and incoming or {})

  if merged.enabled == false then
    return M.get_registered(), M.get_conflicts()
  end

  local prefix = (type(merged.prefix) == "string" and merged.prefix ~= "") and merged.prefix or "<leader>p"
  local warn_on_conflict = merged.warn_on_conflict ~= false
  local bindings = type(merged.bindings) == "table" and merged.bindings or {}

  local handled_keys = {}

  local function register_binding(action_name, suffix, desc, action_fn)
    if suffix == false or type(suffix) ~= "string" or suffix == "" then
      return
    end
    if type(action_fn) ~= "function" then
      return
    end

    local lhs = prefix .. suffix
    local existing = find_existing_keymap(lhs)
    if existing then
      local conflict = {
        action = action_name,
        lhs = lhs,
        suffix = suffix,
        desc = desc,
        existing_lhs = existing.lhs or lhs,
        existing_desc = type(existing.desc) == "string" and existing.desc or "",
      }
      table.insert(conflicts, conflict)

      if warn_on_conflict then
        local detail = conflict.existing_desc ~= "" and string.format(" (%s)", conflict.existing_desc) or ""
        vim.notify(
          string.format("Postman keymap conflict: '%s' is already mapped%s; skipping '%s'", lhs, detail, action_name),
          vim.log.levels.WARN,
          { title = "Postman Keymaps" }
        )
      end
      return
    end

    local cb = function()
      action_fn()
    end
    vim.keymap.set("n", lhs, cb, {
      silent = true,
      desc = desc,
    })

    table.insert(registered, {
      action = action_name,
      lhs = lhs,
      suffix = suffix,
      desc = desc,
      callback = cb,
    })
  end

  for _, spec in ipairs(ACTION_SPECS) do
    local name = spec.name
    local alias = spec.alias
    handled_keys[name] = true
    if alias then
      handled_keys[alias] = true
    end

    local suffix
    local effective_name = name
    if alias then
      if incoming_bindings and incoming_bindings[alias] ~= nil and incoming_bindings[name] == nil then
        suffix = incoming_bindings[alias]
        effective_name = alias
      elseif
        bindings[alias] ~= nil
        and (not incoming_bindings or incoming_bindings[name] == nil)
        and bindings[name] == nil
      then
        suffix = bindings[alias]
        effective_name = alias
      else
        suffix = bindings[name]
      end
    else
      suffix = bindings[name]
    end

    local fn = actions[name] or (alias and actions[alias]) or nil
    if name == "studio" and not fn and type(actions.workspace) == "function" and bindings.workspace == false then
      fn = actions.workspace
    end

    register_binding(effective_name, suffix, spec.desc, fn)
  end

  -- Support any extra custom action bindings specified by user
  local extra_keys = {}
  for k, _ in pairs(bindings) do
    if not handled_keys[k] then
      table.insert(extra_keys, k)
    end
  end
  table.sort(extra_keys)
  for _, k in ipairs(extra_keys) do
    register_binding(k, bindings[k], "  [P]ostman " .. tostring(k), actions[k])
  end

  sync_whichkey(prefix, registered)

  return M.get_registered(), M.get_conflicts()
end

return M
