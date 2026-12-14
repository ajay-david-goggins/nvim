-- =============================================================================
-- lua/postman/init.lua
-- Public Entrypoint for Native Postman Collection & Environment Runner
-- (Level 9 -> config, collection, env, parser, history, runner, ui, keymaps,
--  utils/validate)
-- =============================================================================

local config = require("postman.config")
local collection = require("postman.collection")
local env = require("postman.env")
local parser = require("postman.parser")
local history = require("postman.history")
local runner = require("postman.runner")
local ui = require("postman.ui")
local keymaps = require("postman.keymaps")
local validate = require("postman.utils.validate")

local M = {
  active_collection = nil,
  active_collection_file = nil,
}

local function sync_collection_refs()
  M.active_collection, M.active_collection_file = collection.get_active()
end

---@return table|nil, string|nil
local function resolve_active_collection()
  local col, file = collection.get_active()
  if col then
    M.active_collection = col
    M.active_collection_file = file
    return col, file
  end
  if M.active_collection then
    collection.set_active(M.active_collection, M.active_collection_file)
    sync_collection_refs()
    return M.active_collection, M.active_collection_file
  end
  return nil, nil
end

--- Find all Postman collection files in CWD and home (pruned vim.fs.dir)
---@param opts? table
---@return string[]
function M.find_collections(opts)
  return collection.find_collections(opts)
end

--- Load a Postman Collection JSON file and set it active
---@param filepath string
---@return boolean, string|nil
function M.load_collection(filepath)
  local ok, err = collection.load_collection(filepath)
  if ok then
    sync_collection_refs()
  end
  return ok, err
end

--- Interactive Collection Selector
---@param callback? fun(col: table)
function M.select_collection(callback)
  local files = M.find_collections()

  if #files == 0 then
    vim.ui.input({
      prompt = "No collection files detected in CWD. Enter path to .postman_collection.json: ",
      completion = "file",
    }, function(path)
      if not path or path == "" then
        return
      end
      local ok, err = M.load_collection(path)
      if not ok then
        vim.notify("Failed to load collection: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
      elseif callback and M.active_collection then
        callback(M.active_collection)
      end
    end)
    return
  end

  local items = {}
  for _, f in ipairs(files) do
    local rel = vim.fn.fnamemodify(f, ":.")
    table.insert(items, {
      display = "📦 " .. rel,
      path = f,
    })
  end

  vim.ui.select(items, {
    prompt = "Select Postman Collection: ",
    format_item = function(item)
      return item.display
    end,
  }, function(choice)
    if not choice then
      return
    end
    local ok, err = M.load_collection(choice.path)
    if not ok then
      vim.notify("Failed to load collection: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
    elseif callback and M.active_collection then
      callback(M.active_collection)
    end
  end)
end

--- Run Postman requests via Telescope or native browser fallback
function M.run()
  local col = resolve_active_collection()
  if col then
    ui.open_request_picker(col)
  else
    M.select_collection(function(loaded)
      ui.open_request_picker(loaded)
    end)
  end
end

--- Select Environment
---@param callback? fun(env_name: string)
function M.select_env(callback)
  env.select_env(callback)
end

--- Open an environment file in a split and auto-reload on :w save
---@param filepath string
local function open_env_file_for_editing(filepath)
  local norm, perr = validate.safe_path(filepath, {
    must_exist = true,
    check_readable = true,
  })
  if not norm then
    vim.notify("Cannot open environment file: " .. tostring(perr), vim.log.levels.ERROR, { title = "Postman Env" })
    return
  end

  vim.cmd("split " .. vim.fn.fnameescape(norm))
  local bufnr = vim.api.nvim_get_current_buf()

  local group = vim.api.nvim_create_augroup("PostmanEnvAutoReload_" .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    buf = bufnr,
    callback = function()
      local ok, err = env.load_env_file(norm)
      if not ok then
        vim.notify("Error reloading environment: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Env" })
      end
    end,
  })

  vim.notify(
    "Editing: " .. vim.fn.fnamemodify(norm, ":t") .. " (Auto-reloads on :w)",
    vim.log.levels.INFO,
    { title = "Postman Env" }
  )
end

--- Edit the active environment file or pick one to edit
function M.edit_env()
  local file = env.active_env_file
  if not file or file == "" then
    local files = env.find_env_files()
    if #files == 0 then
      vim.notify("No environment files found to edit", vim.log.levels.WARN, { title = "Postman" })
      return
    end

    vim.ui.select(files, {
      prompt = "Select Environment File to Edit: ",
      format_item = function(item)
        return "󰒋 " .. vim.fn.fnamemodify(item, ":~:.")
      end,
    }, function(choice)
      if not choice then
        return
      end
      open_env_file_for_editing(choice)
    end)
    return
  end

  open_env_file_for_editing(file)
end

--- Interactive variable modifier (masks secret values)
function M.modify_var()
  local all_vars = env.get_all_resolved()
  local items = {
    { display = "➕ [New Variable] Add a new custom variable", key = nil },
  }

  local keys = vim.tbl_keys(all_vars)
  table.sort(keys)
  for _, k in ipairs(keys) do
    local v = all_vars[k]
    local display_val = v.secret and "••••••" or tostring(v.value or "")
    local secret_tag = v.secret and " [secret]" or ""
    table.insert(items, {
      display = string.format("󰒋 {{%s}} = %s  [%s]%s", k, display_val, tostring(v.source or "runtime"), secret_tag),
      key = k,
      val = v.secret and "" or tostring(v.value or ""),
      secret = v.secret == true,
    })
  end

  vim.ui.select(items, {
    prompt = "Select Variable to Modify: ",
    format_item = function(item)
      return item.display
    end,
  }, function(choice)
    if not choice then
      return
    end

    if not choice.key then
      vim.ui.input({ prompt = "Enter variable name: " }, function(new_key)
        if not new_key or new_key == "" then
          return
        end
        vim.ui.input({ prompt = "Enter value for {{" .. new_key .. "}}: " }, function(new_val)
          if new_val == nil then
            return
          end
          env.set_var(new_key, new_val)
        end)
      end)
    else
      vim.ui.input({
        prompt = string.format("Enter new value for {{%s}}: ", choice.key),
        default = choice.secret and "" or (choice.val or ""),
      }, function(new_val)
        if new_val == nil then
          return
        end
        env.set_var(choice.key, new_val)
      end)
    end
  end)
end

--- View or reopen last response
function M.view_response()
  local resp = runner.get_last_response()
  if resp then
    ui.render_response(resp)
  else
    local prefix = (config.get().keymaps and config.get().keymaps.prefix) or "<leader>p"
    vim.notify(
      "No previous Postman response found. Run a request with " .. prefix .. "r first.",
      vim.log.levels.WARN,
      { title = "Postman" }
    )
  end
end

--- Show active variables across scopes (secrets masked by default)
---@param opts? table
---@return integer, integer
function M.show_variables(opts)
  return ui.show_variables(opts)
end

--- Interactive variable manager UI across scopes (secrets masked by default)
---@param opts? table
---@return integer, integer
function M.manage_variables(opts)
  return ui.manage_variables(opts)
end

--- Switch workspace layout (`auto`, `split-vertical`, `split-horizontal`, `float`, `compact`)
---@param layout_name? string
---@param opts? table
---@return boolean|nil, table|string|nil
function M.switch_layout(layout_name, opts)
  if type(layout_name) == "string" and vim.trim(layout_name) ~= "" then
    return ui.switch_layout(vim.trim(layout_name), opts)
  end
  vim.ui.select({ "auto", "split-vertical", "split-horizontal", "float", "compact" }, {
    prompt = "Select Workspace Layout:",
  }, function(choice)
    if choice then
      ui.switch_layout(choice, opts)
    end
  end)
  return nil, nil
end

--- Cycle through workspace layouts
---@param opts? table
---@return string, table
function M.cycle_layout(opts)
  return ui.cycle_layout(opts)
end

--- Duplicate a request by ID inside the active collection (or prompt when ID is omitted)
---@param request_id? string
---@param opts? string|table
---@return table|nil, string|nil
function M.duplicate_request(request_id, opts)
  local col = resolve_active_collection()
  if not col then
    vim.notify("No active collection loaded.", vim.log.levels.WARN, { title = "Postman" })
    return nil, "No active collection"
  end

  if type(request_id) == "string" and request_id ~= "" then
    local dup, err = collection.duplicate_request(request_id, opts)
    if dup then
      sync_collection_refs()
      vim.notify("Duplicated request '" .. tostring(dup.name) .. "'", vim.log.levels.INFO, { title = "Postman" })
    else
      vim.notify("Duplicate failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
    end
    return dup, err
  end

  local requests = col.requests or {}
  if #requests == 0 then
    vim.notify("No requests in active collection to duplicate.", vim.log.levels.WARN, { title = "Postman" })
    return nil, "No requests in active collection"
  end

  vim.ui.select(requests, {
    prompt = "Select Request to Duplicate:",
    format_item = function(item)
      return string.format(
        "[%s] %s (%s)",
        tostring(item.method or "GET"),
        tostring(item.name or ""),
        tostring(item.url or "")
      )
    end,
  }, function(choice)
    if not choice then
      return
    end
    local dup, err = collection.duplicate_request(choice.id, opts)
    if dup then
      sync_collection_refs()
      vim.notify("Duplicated request '" .. tostring(dup.name) .. "'", vim.log.levels.INFO, { title = "Postman" })
    else
      vim.notify("Duplicate failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
    end
  end)
  return nil, nil
end

--- Execute a single-link request chain (`next_request_id`) with `resolve_request = collection.get_request`
---@param req_or_id? table|string
---@param opts? table|fun(resp: table|nil, err: string|nil, responses?: table[])
---@param callback? fun(resp: table|nil, err: string|nil, responses?: table[])
---@return table|nil
function M.run_chain(req_or_id, opts, callback)
  if type(opts) == "function" and callback == nil then
    callback = opts
    opts = {}
  end
  opts = type(opts) == "table" and vim.deepcopy(opts) or {}

  local col = resolve_active_collection()
  local target_req = nil
  local ancestors = opts.ancestors

  if type(req_or_id) == "table" then
    target_req = req_or_id
    if col and type(target_req.id) == "string" and target_req.id ~= "" and not ancestors then
      local _, found_anc = collection.get_request(target_req.id)
      ancestors = found_anc
    end
  elseif type(req_or_id) == "string" and req_or_id ~= "" then
    if col then
      local found, found_anc = collection.get_request(req_or_id)
      target_req = found
      ancestors = ancestors or found_anc
    end
  else
    target_req = runner.last_request
  end

  if type(target_req) ~= "table" then
    vim.notify("No request specified or found to run chain.", vim.log.levels.WARN, { title = "Postman Chain" })
    return nil
  end

  opts.collection = opts.collection or col
  opts.ancestors = ancestors or {}
  opts.resolve_request = opts.resolve_request or collection.get_request

  local cb = callback
    or opts.callback
    or function(resp, err)
      if err then
        vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Postman Chain" })
      elseif resp then
        ui.render_response(resp)
      end
    end

  return runner.execute_chain(target_req, opts, cb)
end

--- Extract variable from current response
function M.extract_variable()
  local resp = runner.get_last_response()
  if not resp then
    vim.notify("No active response to extract from. Run a request first.", vim.log.levels.WARN, { title = "Postman" })
    return
  end
  ui.prompt_extract_variable(resp.raw_body or resp.body)
end

--- Export current Postman collection into standard .http file
---@param output_file? string
---@param opts? table
---@return boolean, string|nil
function M.export_to_http(output_file, opts)
  resolve_active_collection()
  local ok, path_or_err = collection.export_to_http(output_file, opts)
  if not ok and path_or_err and path_or_err ~= "No active collection loaded" then
    vim.notify("Export failed: " .. tostring(path_or_err), vim.log.levels.ERROR, { title = "Postman Export" })
  end
  return ok, path_or_err
end

--- Open History Picker
---@param opts? table
function M.history(opts)
  if #history.list({ limit = 1 }) == 0 then
    vim.notify("No Postman request history recorded yet.", vim.log.levels.WARN, { title = "Postman History" })
    return nil, nil
  end
  return ui.open_history_picker(opts)
end

--- Open Request Studio (Craft/edit request & payload at runtime)
---@param req? table
---@param opts? table
function M.studio(req, opts)
  return ui.open_request_studio(req, opts)
end

--- Open coordinated Studio + Response workspace
---@param req? table
---@param opts? table
---@return table
function M.workspace(req, opts)
  return ui.open_workspace(req, runner.get_last_response(), opts)
end

--- Cancel an active request by ID, or cancel all active requests when ID is omitted
---@param id? string
---@return boolean
function M.cancel(id)
  local cancelled = runner.cancel(id)
  if cancelled then
    vim.notify(
      "Cancelled active Postman request" .. (id and (" #" .. tostring(id)) or "s"),
      vim.log.levels.INFO,
      { title = "Postman" }
    )
  else
    vim.notify("No active Postman request to cancel", vim.log.levels.INFO, { title = "Postman" })
  end
  return cancelled
end

--- Create a new in-memory PostmanCollection and activate it
---@param name? string
---@param filepath? string
---@return table
function M.new_collection(name, filepath)
  local col = collection.new_collection(name, filepath)
  sync_collection_refs()
  vim.notify(
    "Created new Postman collection: '" .. tostring(col.name) .. "'",
    vim.log.levels.INFO,
    { title = "Postman" }
  )
  return col
end

--- Save active collection to disk as Postman v2.1.0 JSON
---@param filepath? string
---@param opts? table
---@return boolean, string|nil
function M.save_collection(filepath, opts)
  resolve_active_collection()
  local ok, res = collection.save_collection(filepath, opts)
  if ok then
    sync_collection_refs()
    vim.notify("Saved Postman collection to " .. tostring(res), vim.log.levels.INFO, { title = "Postman" })
  else
    vim.notify("Failed to save collection: " .. tostring(res), vim.log.levels.ERROR, { title = "Postman" })
  end
  return ok, res
end

--- Import a Postman Collection JSON file (or prompt when path is omitted)
---@param path? string
---@return boolean|nil, string|nil
function M.import_collection(path)
  if type(path) == "string" and vim.trim(path) ~= "" then
    local ok, err = M.load_collection(vim.trim(path))
    if not ok then
      vim.notify("Failed to import collection: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
    end
    return ok, err
  end

  vim.ui.input({
    prompt = "Import Postman Collection JSON path: ",
    completion = "file",
  }, function(input_path)
    if not input_path or vim.trim(input_path) == "" then
      return
    end
    local ok, err = M.load_collection(vim.trim(input_path))
    if not ok then
      vim.notify("Failed to import collection: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
    end
  end)
  return nil, nil
end

--- Export active collection as Postman v2.1.0 JSON (refuses overwrite unless opts.force/overwrite = true)
---@param path? string
---@param opts? { force?: boolean, overwrite?: boolean, base_dir?: string }
---@return boolean|nil, string|nil
function M.export_collection(path, opts)
  opts = opts or {}
  local col, col_file = resolve_active_collection()
  if not col then
    vim.notify("No active collection loaded to export.", vim.log.levels.WARN, { title = "Postman" })
    return false, "No active collection loaded"
  end

  local function write_export(target_path)
    local force = (opts.force == true) or (opts.overwrite == true)
    local norm, perr = validate.safe_path(target_path, {
      base_dir = opts.base_dir,
      check_writable_parent = true,
      allow_overwrite = force,
      no_overwrite = not force,
      force = force,
    })
    if not norm then
      vim.notify("Export failed: " .. tostring(perr), vim.log.levels.ERROR, { title = "Postman Export" })
      return false, perr
    end

    collection.sync(col)
    local v21 = parser.to_postman_v21(col)
    local ok_enc, encoded = pcall(vim.json.encode, v21)
    if not ok_enc or not encoded then
      vim.notify("Failed to encode collection JSON", vim.log.levels.ERROR, { title = "Postman Export" })
      return false, "Failed to encode collection JSON"
    end

    local wok, werr = validate.write_secure_file(norm, encoded, {
      base_dir = opts.base_dir,
      force = force,
      no_overwrite = not force,
    })
    if not wok then
      vim.notify("Export failed: " .. tostring(werr), vim.log.levels.ERROR, { title = "Postman Export" })
      return false, werr
    end

    vim.notify("Exported collection JSON to " .. norm, vim.log.levels.INFO, { title = "Postman Export" })
    return true, norm
  end

  if type(path) == "string" and vim.trim(path) ~= "" then
    return write_export(vim.trim(path))
  end

  local default_name = col_file and (vim.fn.fnamemodify(col_file, ":t:r") .. ".export.json")
    or "collection.postman_collection.json"
  vim.ui.input({
    prompt = "Export Postman Collection JSON path: ",
    default = default_name,
    completion = "file",
  }, function(input_path)
    if not input_path or vim.trim(input_path) == "" then
      return
    end
    write_export(vim.trim(input_path))
  end)
  return nil, nil
end

local function register_commands()
  vim.api.nvim_create_user_command("PostmanRun", function()
    M.run()
  end, { desc = "Run Postman request via picker" })

  vim.api.nvim_create_user_command("PostmanSelectCollection", function()
    M.select_collection()
  end, { desc = "Select Postman collection JSON" })

  vim.api.nvim_create_user_command("PostmanSelectEnv", function()
    M.select_env()
  end, { desc = "Select Postman environment JSON" })

  vim.api.nvim_create_user_command("PostmanEditEnv", function()
    M.edit_env()
  end, { desc = "Edit active Postman environment JSON" })

  vim.api.nvim_create_user_command("PostmanModifyVar", function()
    M.modify_var()
  end, { desc = "Modify or add Postman variable interactively" })

  vim.api.nvim_create_user_command("PostmanResponse", function()
    M.view_response()
  end, { desc = "View last Postman response" })

  vim.api.nvim_create_user_command("PostmanVariables", function()
    M.show_variables()
  end, { desc = "Show active Postman variables" })

  vim.api.nvim_create_user_command("PostmanExtractVar", function()
    M.extract_variable()
  end, { desc = "Extract variable from response" })

  vim.api.nvim_create_user_command("PostmanHistory", function()
    M.history()
  end, { desc = "Browse Postman request history" })

  vim.api.nvim_create_user_command("PostmanStudio", function()
    M.studio()
  end, { desc = "Open Request Studio (edit payload at runtime)" })

  vim.api.nvim_create_user_command("PostmanExportHttp", function(args)
    M.export_to_http(args.args)
  end, { nargs = "?", complete = "file", desc = "Export collection to .http file" })

  vim.api.nvim_create_user_command("PostmanSetVar", function(args)
    local k, v = args.args:match("^(%S+)%s+(.+)$")
    if k and v then
      env.set_var(k, v)
    else
      vim.notify("Usage: :PostmanSetVar <key> <value>", vim.log.levels.ERROR, { title = "Postman" })
    end
  end, { nargs = "+", desc = "Set a Postman runtime variable" })

  vim.api.nvim_create_user_command("PostmanWorkspace", function()
    M.workspace()
  end, { desc = "Open Postman Studio + Response workspace" })

  vim.api.nvim_create_user_command("PostmanCancel", function(args)
    local id = (args.args and args.args ~= "") and args.args or nil
    M.cancel(id)
  end, { nargs = "?", desc = "Cancel active Postman request(s)" })

  vim.api.nvim_create_user_command("PostmanImportCollection", function(args)
    local path = (args.args and args.args ~= "") and args.args or nil
    M.import_collection(path)
  end, { nargs = "?", complete = "file", desc = "Import a Postman Collection JSON file" })

  vim.api.nvim_create_user_command("PostmanExportCollection", function(args)
    local path = (args.args and args.args ~= "") and args.args or nil
    M.export_collection(path)
  end, { nargs = "?", complete = "file", desc = "Export active collection to Postman v2.1 JSON" })

  vim.api.nvim_create_user_command("PostmanNewCollection", function(args)
    local name = (args.args and args.args ~= "") and args.args or nil
    M.new_collection(name)
  end, { nargs = "?", desc = "Create a new Postman collection" })

  vim.api.nvim_create_user_command("PostmanSaveCollection", function(args)
    local path = (args.args and args.args ~= "") and args.args or nil
    M.save_collection(path)
  end, { nargs = "?", complete = "file", desc = "Save active Postman collection to disk" })
end

--- Setup and configure plugin (idempotent)
---@param opts? table
---@return table
function M.setup(opts)
  local cfg = config.setup(opts)
  register_commands()

  local actions = {
    run = function()
      M.run()
    end,
    select_collection = function()
      M.select_collection()
    end,
    select_env = function()
      M.select_env()
    end,
    edit_env = function()
      M.edit_env()
    end,
    modify_var = function()
      M.modify_var()
    end,
    studio = function()
      M.studio()
    end,
    workspace = function()
      M.workspace()
    end,
    history = function()
      M.history()
    end,
    view_response = function()
      M.view_response()
    end,
    extract_var = function()
      M.extract_variable()
    end,
    extract_variable = function()
      M.extract_variable()
    end,
    show_variables = function()
      M.show_variables()
    end,
    manage_variables = function()
      M.manage_variables()
    end,
    cancel = function()
      M.cancel()
    end,
    switch_layout = function()
      M.switch_layout()
    end,
    run_chain = function()
      M.run_chain()
    end,
    duplicate_request = function()
      M.duplicate_request()
    end,
    new_collection = function()
      M.new_collection()
    end,
    save_collection = function()
      M.save_collection()
    end,
    import_collection = function()
      M.import_collection()
    end,
    export_collection = function()
      M.export_collection()
    end,
  }

  keymaps.setup(actions, cfg.keymaps)
  sync_collection_refs()
  return M
end

return M
