-- =============================================================================
-- lua/postman/ui/browser.lua
-- Collection/Folder/Request CRUD Browser, History Filter/Replay,
-- Variable Manager (Mask/Reveal/Edit/Save) & Extractor (Telescope + Native)
-- (Level 6 -> config, ui/layout, collection, env, history, runner, utils/redact)
-- =============================================================================

local config = require("postman.config")
local layout = require("postman.ui.layout")
local collection = require("postman.collection")
local env = require("postman.env")
local history = require("postman.history")
local runner = require("postman.runner")
local redact = require("postman.utils.redact")

local M = {}

local METHOD_ICONS = {
  GET = "[GET]    ",
  POST = "[POST]   ",
  PUT = "[PUT]    ",
  PATCH = "[PATCH]  ",
  DELETE = "[DELETE] ",
  HEAD = "[HEAD]   ",
  OPTIONS = "[OPTIONS]",
}

local METHODS_LIST = { "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS" }
local STATUS_CLASSES = { "2xx", "3xx", "4xx", "5xx" }
local VAR_SCOPES = {
  { id = "effective", label = "Effective (runtime > environment > collection)" },
  { id = "runtime", label = "Runtime" },
  { id = "environment", label = "Environment" },
  { id = "collection", label = "Collection" },
}

local callbacks = {
  on_open_studio = nil,
  on_render_response = nil,
  on_execute = nil,
  on_execute_chain = nil,
  on_layout_change = nil,
}

--- Inject cross-panel callbacks from `postman.ui`
---@param opts? table
function M.configure(opts)
  if type(opts) ~= "table" then
    return
  end
  local keys = { "on_open_studio", "on_render_response", "on_execute", "on_execute_chain", "on_layout_change" }
  for _, k in ipairs(keys) do
    if type(opts[k]) == "function" then
      callbacks[k] = opts[k]
    end
  end
end

---@param opts? table
---@return boolean, table|nil
local function try_telescope(opts)
  opts = opts or {}
  if opts.native == true or opts.use_telescope == false or opts.manage == true then
    return false, nil
  end
  local cfg = config.get()
  if cfg.ui and cfg.ui.use_telescope == false then
    return false, nil
  end
  local ok, pickers = pcall(require, "telescope.pickers")
  if not ok or type(pickers) ~= "table" then
    return false, nil
  end
  return true, pickers
end

---@param col table|nil
---@param req table
local function execute_collection_request(col, req)
  local ancestors = (col and type(req.id) == "string" and req.id ~= "") and collection.get_ancestors(req.id) or {}
  local exec_opts = {
    collection = col,
    ancestors = ancestors,
    callback = function(resp, err)
      if err then
        vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Postman" })
      elseif type(callbacks.on_render_response) == "function" then
        callbacks.on_render_response(resp)
      end
    end,
  }
  if type(callbacks.on_execute) == "function" then
    callbacks.on_execute(req, exec_opts)
  else
    runner.execute(req, exec_opts)
  end
end

---@param col table|nil
---@param req table
local function execute_collection_chain(col, req)
  local ancestors = (col and type(req.id) == "string" and req.id ~= "") and collection.get_ancestors(req.id) or {}
  local exec_opts = {
    collection = col,
    ancestors = ancestors,
    resolve_request = collection.get_request,
  }
  local cb = function(resp, err, responses)
    if err then
      vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Postman Chain" })
    elseif resp and type(callbacks.on_render_response) == "function" then
      callbacks.on_render_response(resp)
      if type(responses) == "table" and #responses > 1 then
        vim.notify(
          string.format("Completed chain (%d step(s))", #responses),
          vim.log.levels.INFO,
          { title = "Postman Chain" }
        )
      end
    end
  end
  if type(callbacks.on_execute_chain) == "function" then
    callbacks.on_execute_chain(req, exec_opts, cb)
  else
    runner.execute_chain(req, exec_opts, cb)
  end
end

---@param entry table
---@return boolean
local function has_redacted_fields(entry)
  if type(entry) ~= "table" then
    return false
  end
  local marker = redact.REDACTED or "[REDACTED]"
  local function scan(val)
    if type(val) == "string" then
      return val:find(marker, 1, true) ~= nil
    end
    if type(val) ~= "table" then
      return false
    end
    for k, v in pairs(val) do
      if scan(k) or scan(v) then
        return true
      end
    end
    return false
  end
  local req = entry.request
  if type(req) == "table" and scan(req) then
    return true
  end
  return type(entry.url) == "string" and entry.url:find(marker, 1, true) ~= nil
end

--- Replay a history entry (executes when unredacted, or opens in Studio if secrets were redacted)
---@param entry table
function M.replay_history_entry(entry)
  local replay_req = history.to_replay_request(entry)
  if not replay_req then
    return
  end
  if entry.redacted and has_redacted_fields(entry) then
    vim.notify(
      "History entry contains redacted secrets; opening in Studio so credentials can be re-entered.",
      vim.log.levels.WARN,
      { title = "Postman History" }
    )
    if type(callbacks.on_open_studio) == "function" then
      callbacks.on_open_studio(replay_req)
    end
    return
  end

  local exec_opts = {
    callback = function(resp, err)
      if err then
        vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Postman" })
      elseif type(callbacks.on_render_response) == "function" then
        callbacks.on_render_response(resp)
      end
    end,
  }
  if type(callbacks.on_execute) == "function" then
    callbacks.on_execute(replay_req, exec_opts)
  else
    runner.execute(replay_req, exec_opts)
  end
end

---@param nodes table[]
---@param needle string
---@return boolean
local function folder_matches_filter(nodes, needle)
  if needle == "" then
    return true
  end
  for _, node in ipairs(nodes or {}) do
    if type(node) == "table" then
      if type(node.items) == "table" then
        if tostring(node.name or ""):lower():find(needle, 1, true) or folder_matches_filter(node.items, needle) then
          return true
        end
      else
        local hay = (tostring(node.method or "GET") .. " " .. tostring(node.name or "") .. " " .. tostring(
          node.url or ""
        )):lower()
        if hay:find(needle, 1, true) then
          return true
        end
      end
    end
  end
  return false
end

---@param col table
---@param opts? table
local function open_native_request_picker(col, opts)
  opts = opts or {}
  local active_col = col
  local filter_text = type(opts.filter) == "string" and opts.filter or ""
  local collapsed = {} -- folder_id -> boolean

  local function render_list()
    local cur_col = select(1, collection.get_active()) or active_col
    active_col = cur_col
    local req_count = type(cur_col.requests) == "table" and #cur_col.requests or 0
    local dirty_tag = cur_col.dirty and " *" or ""

    local bufnr, winid = layout.open_panel("browser", {
      layout = opts.layout or "float",
      title = string.format(
        " Postman: %s%s (%s) ",
        tostring(cur_col.name or "Collection"),
        dirty_tag,
        tostring(env.active_env_name or "None")
      ),
      name = "[Postman Browser]",
      filetype = "text",
      modifiable = true,
      cursorline = true,
      wrap = false,
      width_ratio = 0.82,
      height_ratio = 0.76,
    })

    local needle = filter_text:lower()
    local lines = {
      string.format(
        "Collection: %s%s  |  Requests: %d  |  Env: %s",
        tostring(cur_col.name or ""),
        dirty_tag,
        req_count,
        tostring(env.active_env_name or "None")
      ),
      string.format(
        "Filter: %s  |  <CR> Run/Fold  e Edit  a AddReq  F AddFolder  R Rename  D Dup  X Del",
        filter_text ~= "" and filter_text or "(none)"
      ),
      "Collection Ops: N New  S Save(v2.1)  I Import  E Export  / Filter  c Clear  q Close",
      string.rep("-", 78),
    }

    local line_to_item = {}

    local function walk_tree(nodes, depth, parent_folder_id)
      for _, node in ipairs(nodes or {}) do
        if type(node) == "table" then
          local indent = string.rep("  ", depth)
          if type(node.items) == "table" then
            if
              needle == ""
              or tostring(node.name or ""):lower():find(needle, 1, true)
              or folder_matches_filter(node.items, needle)
            then
              local is_collapsed = collapsed[node.id] == true and needle == ""
              local marker = is_collapsed and "▸ " or "▾ "
              table.insert(
                lines,
                string.format("%s%s[Folder] %s (%d)", indent, marker, tostring(node.name or "Folder"), #node.items)
              )
              line_to_item[#lines] = {
                kind = "folder",
                node = node,
                folder_id = node.id,
                parent_folder_id = parent_folder_id,
              }
              if not is_collapsed then
                walk_tree(node.items, depth + 1, node.id)
              end
            end
          else
            local method = tostring(node.method or "GET"):upper()
            local hay = (
              method
              .. " "
              .. tostring(node.folder or "")
              .. " "
              .. tostring(node.name or "")
              .. " "
              .. tostring(node.url or "")
            ):lower()
            if needle == "" or hay:find(needle, 1, true) then
              local icon = METHOD_ICONS[method] or string.format("[%-7s]", method)
              local display = string.format(
                "%s%s  %s  (%s)",
                indent,
                icon,
                tostring(node.name or "Untitled"),
                tostring(node.url or "")
              )
              table.insert(lines, display)
              line_to_item[#lines] = {
                kind = "request",
                node = node,
                folder_id = parent_folder_id,
              }
            end
          end
        end
      end
    end

    walk_tree(cur_col.tree or {}, 0, nil)

    if next(line_to_item) == nil then
      if req_count == 0 and filter_text == "" then
        table.insert(lines, "  (Empty collection — press 'a' to add a request or 'F' to create a folder)")
      else
        table.insert(lines, "  (No matching items)")
      end
    end

    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.bo[bufnr].modifiable = false
    vim.bo[bufnr].modified = false

    local first_item_line = next(line_to_item) ~= nil and 5 or 1
    pcall(vim.api.nvim_win_set_cursor, winid, { math.min(first_item_line, #lines), 0 })

    local function current_item()
      if not layout.is_valid_win(winid) then
        return nil
      end
      local row = vim.api.nvim_win_get_cursor(winid)[1]
      return line_to_item[row]
    end

    local function current_target_folder_id()
      local item = current_item()
      if not item then
        return nil
      end
      return item.folder_id
    end

    layout.set_keymaps(bufnr, {
      {
        "n",
        "<CR>",
        function()
          local item = current_item()
          if not item then
            return
          end
          if item.kind == "folder" then
            collapsed[item.node.id] = not collapsed[item.node.id]
            render_list()
          elseif item.kind == "request" then
            layout.close_panel("browser")
            execute_collection_request(cur_col, item.node)
          end
        end,
        "Run request or toggle folder",
      },
      {
        "n",
        "gC",
        function()
          local item = current_item()
          if not item or item.kind ~= "request" then
            return
          end
          layout.close_panel("browser")
          execute_collection_chain(cur_col, item.node)
        end,
        "Run request chain (@next)",
      },
      {
        "n",
        "e",
        function()
          local item = current_item()
          if not item then
            return
          end
          if item.kind == "request" then
            layout.close_panel("browser")
            if type(callbacks.on_open_studio) == "function" then
              callbacks.on_open_studio(item.node)
            end
          elseif item.kind == "folder" then
            vim.ui.input({ prompt = "Rename folder: ", default = item.node.name }, function(new_name)
              if not new_name or vim.trim(new_name) == "" then
                return
              end
              local ok, err = collection.rename_folder(item.node.id, vim.trim(new_name))
              if not ok then
                vim.notify("Rename failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
              else
                render_list()
              end
            end)
          end
        end,
        "Edit request in Studio or rename folder",
      },
      {
        "n",
        "<C-e>",
        function()
          local item = current_item()
          if not item or item.kind ~= "request" then
            return
          end
          layout.close_panel("browser")
          if type(callbacks.on_open_studio) == "function" then
            callbacks.on_open_studio(item.node)
          end
        end,
        "Edit selected request in Studio",
      },
      {
        "n",
        "a",
        function()
          local target_folder = current_target_folder_id()
          vim.ui.input({ prompt = "New request name: ", default = "New Request" }, function(rname)
            if not rname or vim.trim(rname) == "" then
              return
            end
            vim.ui.select(METHODS_LIST, { prompt = "HTTP Method:" }, function(rmethod)
              if not rmethod then
                return
              end
              vim.ui.input({ prompt = "Request URL: ", default = "https://example.com/api" }, function(rurl)
                if rurl == nil then
                  return
                end
                local created, err = collection.create_request({
                  name = vim.trim(rname),
                  method = rmethod,
                  url = vim.trim(rurl),
                  body_mode = (rmethod == "POST" or rmethod == "PUT" or rmethod == "PATCH") and "json" or "none",
                }, target_folder)
                if not created then
                  vim.notify("Create request failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
                else
                  vim.notify("Created request '" .. created.name .. "'", vim.log.levels.INFO, { title = "Postman" })
                  render_list()
                end
              end)
            end)
          end)
        end,
        "Add new request",
      },
      {
        "n",
        "F",
        function()
          local target_folder = current_target_folder_id()
          vim.ui.input({ prompt = "New folder name: " }, function(fname)
            if not fname or vim.trim(fname) == "" then
              return
            end
            local folder, err = collection.create_folder(vim.trim(fname), target_folder)
            if not folder then
              vim.notify("Create folder failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
            else
              vim.notify("Created folder '" .. folder.name .. "'", vim.log.levels.INFO, { title = "Postman" })
              render_list()
            end
          end)
        end,
        "Create new folder",
      },
      {
        "n",
        "R",
        function()
          local item = current_item()
          if not item then
            return
          end
          if item.kind == "folder" then
            vim.ui.input({ prompt = "Rename folder: ", default = item.node.name }, function(new_name)
              if not new_name or vim.trim(new_name) == "" then
                return
              end
              local ok, err = collection.rename_folder(item.node.id, vim.trim(new_name))
              if not ok then
                vim.notify("Rename failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
              else
                render_list()
              end
            end)
          elseif item.kind == "request" then
            vim.ui.input({ prompt = "Rename request: ", default = item.node.name }, function(new_name)
              if not new_name or vim.trim(new_name) == "" then
                return
              end
              local updated, err = collection.update_request(item.node.id, { name = vim.trim(new_name) })
              if not updated then
                vim.notify("Rename failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
              else
                render_list()
              end
            end)
          end
        end,
        "Rename selected folder or request",
      },
      {
        "n",
        "D",
        function()
          local item = current_item()
          if not item or item.kind ~= "request" then
            return
          end
          local dup, err = collection.duplicate_request(item.node.id)
          if not dup then
            vim.notify("Duplicate failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
          else
            vim.notify("Duplicated '" .. dup.name .. "'", vim.log.levels.INFO, { title = "Postman" })
            render_list()
          end
        end,
        "Duplicate selected request",
      },
      {
        "n",
        "X",
        function()
          local item = current_item()
          if not item then
            return
          end
          local label = item.kind == "folder" and ("folder '" .. tostring(item.node.name) .. "'")
            or ("request '" .. tostring(item.node.name) .. "'")
          vim.ui.select({ "Cancel", "Yes, delete " .. label }, { prompt = "Confirm delete?" }, function(choice)
            if not choice or choice:sub(1, 3) ~= "Yes" then
              return
            end
            local ok, err
            if item.kind == "folder" then
              ok, err = collection.delete_folder(item.node.id)
            else
              ok, err = collection.delete_request(item.node.id)
            end
            if not ok then
              vim.notify("Delete failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
            else
              render_list()
            end
          end)
        end,
        "Delete selected folder or request",
      },
      {
        "n",
        "N",
        function()
          vim.ui.input({ prompt = "New collection name: ", default = "New Collection" }, function(cname)
            if not cname or vim.trim(cname) == "" then
              return
            end
            active_col = collection.new_collection(vim.trim(cname))
            render_list()
          end)
        end,
        "Create new collection",
      },
      {
        "n",
        "S",
        function()
          local target = cur_col.filepath or collection.active_collection_file
          if target and target ~= "" then
            local ok, res = collection.save_collection(target, { force = true })
            if ok then
              vim.notify("Saved collection to " .. tostring(res), vim.log.levels.INFO, { title = "Postman" })
              render_list()
            else
              vim.notify("Save failed: " .. tostring(res), vim.log.levels.ERROR, { title = "Postman" })
            end
            return
          end
          vim.ui.input({
            prompt = "Save collection v2.1 JSON path: ",
            default = "collection.postman_collection.json",
            completion = "file",
          }, function(path)
            if not path or vim.trim(path) == "" then
              return
            end
            local ok, res = collection.save_collection(vim.trim(path), { force = true })
            if ok then
              vim.notify("Saved collection to " .. tostring(res), vim.log.levels.INFO, { title = "Postman" })
              render_list()
            else
              vim.notify("Save failed: " .. tostring(res), vim.log.levels.ERROR, { title = "Postman" })
            end
          end)
        end,
        "Save collection (v2.1 atomic)",
      },
      {
        "n",
        "I",
        function()
          vim.ui.input({ prompt = "Import Postman v2.1 JSON path: ", completion = "file" }, function(path)
            if not path or vim.trim(path) == "" then
              return
            end
            local ok, err = collection.import_collection(vim.trim(path))
            if not ok then
              vim.notify("Import failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman" })
            else
              active_col = select(1, collection.get_active()) or active_col
              render_list()
            end
          end)
        end,
        "Import collection JSON",
      },
      {
        "n",
        "E",
        function()
          vim.ui.input({
            prompt = "Export collection v2.1 JSON path: ",
            default = "export.postman_collection.json",
            completion = "file",
          }, function(path)
            if not path or vim.trim(path) == "" then
              return
            end
            local trimmed = vim.trim(path)
            local ok, res = collection.export_collection(trimmed, { force = false })
            if not ok and tostring(res):find("already exists", 1, true) then
              vim.ui.select({ "Cancel", "Overwrite existing file" }, { prompt = "File exists. Overwrite?" }, function(c)
                if c and c:sub(1, 9) == "Overwrite" then
                  local ok2, res2 = collection.export_collection(trimmed, { force = true })
                  if ok2 then
                    vim.notify("Exported collection to " .. tostring(res2), vim.log.levels.INFO, { title = "Postman" })
                  else
                    vim.notify("Export failed: " .. tostring(res2), vim.log.levels.ERROR, { title = "Postman" })
                  end
                end
              end)
            elseif ok then
              vim.notify("Exported collection to " .. tostring(res), vim.log.levels.INFO, { title = "Postman" })
            else
              vim.notify("Export failed: " .. tostring(res), vim.log.levels.ERROR, { title = "Postman" })
            end
          end)
        end,
        "Export collection v2.1 JSON",
      },
      {
        "n",
        "/",
        function()
          vim.ui.input({ prompt = "Filter requests/folders: ", default = filter_text }, function(val)
            if val == nil then
              return
            end
            filter_text = val
            render_list()
          end)
        end,
        "Filter requests",
      },
      {
        "n",
        "c",
        function()
          filter_text = ""
          render_list()
        end,
        "Clear request filter",
      },
      {
        "n",
        "q",
        function()
          layout.close_panel("browser")
        end,
        "Close browser",
      },
      {
        "n",
        "<Esc>",
        function()
          layout.close_panel("browser")
        end,
        "Close browser",
      },
    })

    return bufnr, winid
  end

  return render_list()
end

--- Open Collection/Folder/Request Browser (Telescope when available & enabled, else native CRUD panel)
---@param col? table
---@param opts? table
function M.open_request_picker(col, opts)
  opts = opts or {}
  local target_col = col or select(1, collection.get_active())
  if type(target_col) ~= "table" then
    vim.notify("No active Postman collection loaded", vim.log.levels.WARN, { title = "Postman" })
    return nil, nil
  end

  local items = target_col.requests or {}
  local use_tel, pickers = try_telescope(opts)
  if not use_tel or not pickers or #items == 0 then
    return open_native_request_picker(target_col, opts)
  end

  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local previewers = require("telescope.previewers")

  pickers
    .new({}, {
      prompt_title = string.format("Postman: %s (%s)", tostring(target_col.name or "Collection"), env.active_env_name),
      finder = finders.new_table({
        results = items,
        entry_maker = function(entry)
          local method = tostring(entry.method or "GET"):upper()
          local icon = METHOD_ICONS[method] or string.format("[%s]", method)
          local folder_prefix = (type(entry.folder) == "string" and entry.folder ~= "") and (entry.folder .. " > ")
            or ""
          return {
            value = entry,
            display = string.format("%s %s%s", icon, folder_prefix, tostring(entry.name or "Untitled")),
            ordinal = method .. " " .. folder_prefix .. tostring(entry.name or "") .. " " .. tostring(entry.url or ""),
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      previewer = previewers.new_buffer_previewer({
        title = "Request Details",
        define_preview = function(self, entry)
          local req = entry.value
          local secrets = env.get_secret_values()
          local resolved_url = redact.redact_url(env.interpolate(req.url or ""), secrets)

          local lines = {
            "METHOD: " .. tostring(req.method or "GET"),
            "NAME:   " .. tostring(req.name or ""),
            "FOLDER: " .. ((type(req.folder) == "string" and req.folder ~= "") and req.folder or "(Root)"),
            "URL:    " .. resolved_url,
            "",
            "--- HEADERS ---",
          }

          local safe_headers = redact.redact_headers(req.headers or {}, secrets)
          local hkeys = vim.tbl_keys(safe_headers)
          table.sort(hkeys)
          for _, hk in ipairs(hkeys) do
            local rv = redact.redact_secret_values(env.interpolate(tostring(safe_headers[hk] or "")), secrets)
            table.insert(lines, string.format("%s: %s", hk, rv))
          end

          table.insert(lines, "")
          table.insert(lines, "--- BODY (" .. string.upper(req.body_mode or "none") .. ") ---")
          if type(req.body) == "string" and req.body ~= "" then
            local resolved_body = redact.redact_body(env.interpolate(req.body), req.body_mode, secrets) or ""
            for _, l in ipairs(vim.split(resolved_body:gsub("\r\n", "\n"), "\n", { plain = true })) do
              table.insert(lines, l)
            end
          else
            table.insert(lines, "(No body)")
          end

          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
          vim.bo[self.state.bufnr].filetype = "markdown"
        end,
      }),
      attach_mappings = function(prompt_bufnr, map)
        actions.select_default:replace(function()
          actions.close(prompt_bufnr)
          local selection = action_state.get_selected_entry()
          if selection and selection.value then
            execute_collection_request(target_col, selection.value)
          end
        end)

        local function open_studio()
          actions.close(prompt_bufnr)
          local selection = action_state.get_selected_entry()
          if selection and selection.value and type(callbacks.on_open_studio) == "function" then
            callbacks.on_open_studio(selection.value)
          end
        end

        local function open_native_crud()
          actions.close(prompt_bufnr)
          open_native_request_picker(target_col, vim.tbl_extend("force", opts, { use_telescope = false }))
        end

        map("i", "<C-e>", open_studio)
        map("n", "<C-e>", open_studio)
        map("n", "e", open_studio)
        map("i", "<C-f>", open_native_crud)
        map("n", "<C-f>", open_native_crud)
        return true
      end,
    })
    :find()
end

---@param opts? table
---@return integer, integer
local function open_native_history_picker(opts)
  opts = opts or {}
  local init_filter = opts.filter
  local method_filter = nil
  local status_filter = nil
  local query_filter = ""

  if type(init_filter) == "string" then
    query_filter = init_filter
  elseif type(init_filter) == "table" then
    method_filter = type(init_filter.method) == "string" and init_filter.method ~= "" and init_filter.method:upper()
      or nil
    status_filter = init_filter.status_class or init_filter.status
    query_filter = tostring(init_filter.query or init_filter.search or "")
  end

  local function render_list()
    local filtered_items = history.list({
      method = method_filter,
      status_class = type(status_filter) == "string" and status_filter:match("^%dxx$") and status_filter or nil,
      status = (type(status_filter) == "number" or (type(status_filter) == "string" and tonumber(status_filter)))
          and status_filter
        or nil,
      query = query_filter ~= "" and query_filter or nil,
    })

    local bufnr, winid = layout.open_panel("browser", {
      layout = opts.layout or "float",
      title = string.format(" Postman Request History (%d matching) ", #filtered_items),
      name = "[Postman History]",
      filetype = "text",
      modifiable = true,
      cursorline = true,
      wrap = false,
      width_ratio = 0.84,
      height_ratio = 0.74,
    })

    local lines = {
      string.format(
        "Matches: %d  |  Method: %s  |  Status: %s  |  Query: %s",
        #filtered_items,
        method_filter or "All",
        tostring(status_filter or "All"),
        query_filter ~= "" and query_filter or "(none)"
      ),
      "Keys: <CR> Replay  v View Response  r Re-run  e Edit  / Query  m Method  s Status  d Delete  C Clear All  c Reset  q Close",
      string.rep("-", 78),
    }

    local line_to_entry = {}
    for _, item in ipairs(filtered_items) do
      local code = tonumber(item.status_code) or 0
      local display = string.format(
        "[%3d] %s  %-7s  %s  (%s)",
        code,
        tostring(item.timestamp or "00:00:00"),
        tostring(item.method or "GET"),
        tostring(item.name or item.url or ""),
        tostring(item.time or "0ms")
      )
      table.insert(lines, display)
      line_to_entry[#lines] = item
    end

    if next(line_to_entry) == nil then
      table.insert(lines, "(No matching history entries)")
    end

    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.bo[bufnr].modifiable = false
    vim.bo[bufnr].modified = false

    local first_line = next(line_to_entry) ~= nil and 4 or 1
    pcall(vim.api.nvim_win_set_cursor, winid, { math.min(first_line, #lines), 0 })

    local function current_entry()
      if not layout.is_valid_win(winid) then
        return nil
      end
      local row = vim.api.nvim_win_get_cursor(winid)[1]
      return line_to_entry[row]
    end

    layout.set_keymaps(bufnr, {
      {
        "n",
        "<CR>",
        function()
          local entry = current_entry()
          if not entry then
            return
          end
          layout.close_panel("browser")
          M.replay_history_entry(entry)
        end,
        "Replay selected history entry",
      },
      {
        "n",
        "v",
        function()
          local entry = current_entry()
          if not entry or not entry.response then
            return
          end
          layout.close_panel("browser")
          if type(callbacks.on_render_response) == "function" then
            callbacks.on_render_response(entry.response)
          end
        end,
        "View recorded response",
      },
      {
        "n",
        "e",
        function()
          local entry = current_entry()
          if not entry then
            return
          end
          layout.close_panel("browser")
          if type(callbacks.on_open_studio) == "function" then
            callbacks.on_open_studio(history.to_replay_request(entry))
          end
        end,
        "Edit replay request in Studio",
      },
      {
        "n",
        "<C-e>",
        function()
          local entry = current_entry()
          if not entry then
            return
          end
          layout.close_panel("browser")
          if type(callbacks.on_open_studio) == "function" then
            callbacks.on_open_studio(history.to_replay_request(entry))
          end
        end,
        "Edit replay request in Studio",
      },
      {
        "n",
        "r",
        function()
          local entry = current_entry()
          if not entry then
            return
          end
          layout.close_panel("browser")
          M.replay_history_entry(entry)
        end,
        "Re-run history request",
      },
      {
        "n",
        "/",
        function()
          vim.ui.input({ prompt = "Filter history query: ", default = query_filter }, function(val)
            if val == nil then
              return
            end
            query_filter = val
            render_list()
          end)
        end,
        "Filter history by query",
      },
      {
        "n",
        "m",
        function()
          local choices = vim.list_extend({ "All" }, METHODS_LIST)
          vim.ui.select(choices, { prompt = "Filter by HTTP Method:" }, function(choice)
            if not choice then
              return
            end
            method_filter = (choice == "All") and nil or choice
            render_list()
          end)
        end,
        "Filter history by method",
      },
      {
        "n",
        "s",
        function()
          local choices = vim.list_extend({ "All" }, STATUS_CLASSES)
          vim.ui.select(choices, { prompt = "Filter by Status Class:" }, function(choice)
            if not choice then
              return
            end
            status_filter = (choice == "All") and nil or choice
            render_list()
          end)
        end,
        "Filter history by status class",
      },
      {
        "n",
        "d",
        function()
          local entry = current_entry()
          if not entry or not entry.id then
            return
          end
          local ok, err = history.delete(entry.id)
          if not ok then
            vim.notify("Delete failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman History" })
          else
            render_list()
          end
        end,
        "Delete selected history entry",
      },
      {
        "n",
        "C",
        function()
          vim.ui.select({ "Cancel", "Yes, clear all history" }, { prompt = "Clear all Postman history?" }, function(c)
            if c and c:sub(1, 3) == "Yes" then
              history.clear()
              render_list()
            end
          end)
        end,
        "Clear all history entries",
      },
      {
        "n",
        "c",
        function()
          method_filter = nil
          status_filter = nil
          query_filter = ""
          render_list()
        end,
        "Reset history filters",
      },
      {
        "n",
        "q",
        function()
          layout.close_panel("browser")
        end,
        "Close history",
      },
      {
        "n",
        "<Esc>",
        function()
          layout.close_panel("browser")
        end,
        "Close history",
      },
    })

    return bufnr, winid
  end

  return render_list()
end

--- Open Request History Browser (Telescope when available & enabled, else native panel)
---@param opts? table
function M.open_history_picker(opts)
  opts = opts or {}
  local history_items = history.list(type(opts.filter) == "table" and opts.filter or nil)
  if #history_items == 0 and #history.list({ limit = 1 }) == 0 then
    vim.notify("No Postman request history recorded yet.", vim.log.levels.WARN, { title = "Postman History" })
    return nil, nil
  end

  local use_tel, pickers = try_telescope(opts)
  if not use_tel or not pickers then
    return open_native_history_picker(opts)
  end

  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")
  local previewers = require("telescope.previewers")

  pickers
    .new({}, {
      prompt_title = string.format("Postman Request History (%d entries)", #history_items),
      finder = finders.new_table({
        results = history_items,
        entry_maker = function(entry)
          local code = tonumber(entry.status_code) or 0
          local display_str = string.format(
            "[%3d] %s  [%s]  %s  (%s)",
            code,
            tostring(entry.timestamp or "00:00:00"),
            tostring(entry.method or "GET"),
            tostring(entry.name or entry.url or ""),
            tostring(entry.time or "0ms")
          )
          return {
            value = entry,
            display = display_str,
            ordinal = tostring(entry.name or "") .. " " .. tostring(entry.url or "") .. " " .. tostring(code),
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      previewer = previewers.new_buffer_previewer({
        title = "Request & Response History",
        define_preview = function(self, entry)
          local item = entry.value
          local req = item.request or {}
          local res = item.response or {}
          local lines = {
            "TIME:   " .. tostring(item.timestamp or "") .. " (" .. tostring(item.date or "") .. ")",
            "METHOD: " .. tostring(item.method or "GET"),
            "URL:    " .. tostring(item.url or ""),
            "",
            "--- REQUEST HEADERS ---",
          }
          for hk, hv in pairs(req.headers or {}) do
            table.insert(lines, string.format("%s: %s", tostring(hk), tostring(hv)))
          end
          table.insert(lines, "")
          table.insert(
            lines,
            string.format(
              "STATUS: %s  |  TIME: %s  |  SIZE: %s",
              tostring(res.status_code or 0),
              tostring(res.time_duration or item.time or ""),
              tostring(res.size_formatted or "")
            )
          )
          table.insert(lines, "--- RESPONSE BODY ---")
          local res_b = tostring(res.body or "(Empty Response)"):gsub("\r\n", "\n")
          for _, l in ipairs(vim.split(res_b, "\n", { plain = true })) do
            table.insert(lines, l)
          end
          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
          vim.bo[self.state.bufnr].filetype = "markdown"
        end,
      }),
      attach_mappings = function(prompt_bufnr, map)
        actions.select_default:replace(function()
          actions.close(prompt_bufnr)
          local selection = action_state.get_selected_entry()
          if selection and selection.value then
            M.replay_history_entry(selection.value)
          end
        end)

        local function view_recorded()
          actions.close(prompt_bufnr)
          local selection = action_state.get_selected_entry()
          if
            selection
            and selection.value
            and selection.value.response
            and type(callbacks.on_render_response) == "function"
          then
            callbacks.on_render_response(selection.value.response)
          end
        end

        local function edit_studio()
          actions.close(prompt_bufnr)
          local selection = action_state.get_selected_entry()
          if selection and selection.value and type(callbacks.on_open_studio) == "function" then
            callbacks.on_open_studio(history.to_replay_request(selection.value))
          end
        end

        local function open_native_filter()
          actions.close(prompt_bufnr)
          open_native_history_picker(opts)
        end

        map("i", "<C-v>", view_recorded)
        map("n", "v", view_recorded)
        map("i", "<C-e>", edit_studio)
        map("n", "<C-e>", edit_studio)
        map("n", "e", edit_studio)
        map("i", "<C-f>", open_native_filter)
        map("n", "<C-f>", open_native_filter)
        return true
      end,
    })
    :find()
end

---@param scope_id string
---@return table[]
local function get_scope_entries(scope_id)
  if scope_id == "runtime" then
    return env.list_variables("runtime")
  elseif scope_id == "environment" then
    return env.list_variables("environment")
  elseif scope_id == "collection" then
    return env.list_variables("collection")
  end
  return env.list_vars()
end

--- Render formatted lines and line->entry map for the Variable Manager (secrets masked by default)
---@param opts? { scope?: string, reveal_all?: boolean, revealed_keys?: table<string, boolean> }
---@return string[], table<integer, table>
function M.build_variable_manager_lines(opts)
  opts = opts or {}
  local scope_id = opts.scope or "effective"
  local reveal_all = opts.reveal_all == true
  local revealed_keys = type(opts.revealed_keys) == "table" and opts.revealed_keys or {}

  local scope_label = VAR_SCOPES[1].label
  for _, s in ipairs(VAR_SCOPES) do
    if s.id == scope_id then
      scope_label = s.label
      break
    end
  end

  local vars = get_scope_entries(scope_id)
  local lines = {
    string.format("Active Environment: %s  |  Scope: %s", tostring(env.active_env_name or "None"), scope_label),
    "Keys: a Add  e Edit  d Delete  s Secret  r RevealRow  R RevealAll  S SaveEnv  <Tab> Scope  q Close",
    string.rep("-", 78),
  }

  local line_to_entry = {}
  if #vars == 0 then
    table.insert(lines, "  (No variables currently set in this scope)")
  else
    for _, entry in ipairs(vars) do
      local scope_tag = tostring(entry.source or (scope_id == "effective" and "runtime" or scope_id))
      local row_id = scope_tag .. ":" .. tostring(entry.key)
      local is_revealed = reveal_all or revealed_keys[row_id] == true or revealed_keys[entry.key] == true
      local display_val
      if entry.secret and not is_revealed then
        display_val = redact.mask_value(entry.value)
      else
        display_val = tostring(entry.value or "")
      end
      local secret_tag = entry.secret and " [secret]" or ""
      local disabled_tag = entry.enabled == false and " [disabled]" or ""
      table.insert(
        lines,
        string.format("  {{%s}} = %s  [%s]%s%s", entry.key, display_val, scope_tag, secret_tag, disabled_tag)
      )
      line_to_entry[#lines] = {
        key = entry.key,
        value = entry.value,
        secret = entry.secret == true,
        enabled = entry.enabled ~= false,
        source = scope_tag,
        row_id = row_id,
      }
    end
  end

  return lines, line_to_entry
end

--- Interactive Variable Manager UI across `collection`, `environment`, and `runtime` scopes.
--- Masks secrets by default (`••••••`) and supports per-variable reveal, add/edit/delete,
--- secret toggle, and `0600` atomic environment save.
---@param opts? table
---@return integer, integer
function M.manage_variables(opts)
  opts = opts or {}
  local reveal_all = false
  local revealed_keys = {}
  local scope_idx = 1
  if type(opts.scope) == "string" then
    for i, s in ipairs(VAR_SCOPES) do
      if s.id == opts.scope then
        scope_idx = i
        break
      end
    end
  end

  local function render_vars()
    local cur_scope = VAR_SCOPES[scope_idx].id
    local lines, line_to_entry = M.build_variable_manager_lines({
      scope = cur_scope,
      reveal_all = reveal_all,
      revealed_keys = revealed_keys,
    })

    local bufnr, winid = layout.open_panel("variables", {
      layout = "float",
      title = " Postman Variable Manager ",
      name = "[Postman Variables]",
      filetype = "text",
      modifiable = true,
      cursorline = true,
      wrap = false,
      width = math.min(vim.o.columns - 4, 96),
      height = math.min(vim.o.lines - 4, math.max(9, #lines + 2)),
      reconfigure_float = true,
    })

    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.bo[bufnr].modifiable = false
    vim.bo[bufnr].modified = false

    local first_line = next(line_to_entry) ~= nil and 4 or 1
    pcall(vim.api.nvim_win_set_cursor, winid, { math.min(first_line, #lines), 0 })

    local function current_var()
      if not layout.is_valid_win(winid) then
        return nil
      end
      local row = vim.api.nvim_win_get_cursor(winid)[1]
      return line_to_entry[row]
    end

    local function sync_var_write(key, value, scope, is_secret)
      if scope == "collection" then
        local col = select(1, collection.get_active())
        if not col then
          vim.notify(
            "No active collection loaded for collection-scoped variable",
            vim.log.levels.WARN,
            { title = "Postman" }
          )
          return false
        end
        local ok, err = collection.set_var(key, value, { type = is_secret and "secret" or "default" })
        if not ok then
          vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Postman" })
          return false
        end
        return true
      end
      env.set_var(key, value, scope, { secret = is_secret, silent = true })
      return true
    end

    layout.set_keymaps(bufnr, {
      {
        "n",
        "<Tab>",
        function()
          scope_idx = (scope_idx % #VAR_SCOPES) + 1
          render_vars()
        end,
        "Cycle variable scope view",
      },
      {
        "n",
        "r",
        function()
          local entry = current_var()
          if not entry then
            return
          end
          revealed_keys[entry.row_id] = not revealed_keys[entry.row_id]
          render_vars()
        end,
        "Toggle reveal for selected variable",
      },
      {
        "n",
        "R",
        function()
          reveal_all = not reveal_all
          render_vars()
        end,
        "Toggle reveal all secret values",
      },
      {
        "n",
        "a",
        function()
          vim.ui.input({ prompt = "New variable key: " }, function(new_key)
            if not new_key or vim.trim(new_key) == "" then
              return
            end
            local k = vim.trim(new_key)
            vim.ui.select({ "runtime", "environment", "collection" }, { prompt = "Variable scope:" }, function(sc)
              if not sc then
                return
              end
              vim.ui.input({ prompt = "Value for {{" .. k .. "}}: " }, function(new_val)
                if new_val == nil then
                  return
                end
                vim.ui.select({ "No", "Yes (mark as secret)" }, { prompt = "Mark as secret?" }, function(sec_choice)
                  if not sec_choice then
                    return
                  end
                  local sec = sec_choice:sub(1, 3) == "Yes" or redact.is_sensitive_key(k)
                  if sync_var_write(k, new_val, sc, sec) then
                    render_vars()
                  end
                end)
              end)
            end)
          end)
        end,
        "Add new variable",
      },
      {
        "n",
        "e",
        function()
          local entry = current_var()
          if not entry then
            return
          end
          vim.ui.input({
            prompt = string.format("Edit {{%s}} [%s]: ", entry.key, entry.source),
            default = entry.secret and "" or tostring(entry.value or ""),
          }, function(new_val)
            if new_val == nil then
              return
            end
            if sync_var_write(entry.key, new_val, entry.source, entry.secret) then
              render_vars()
            end
          end)
        end,
        "Edit selected variable",
      },
      {
        "n",
        "<CR>",
        function()
          local entry = current_var()
          if not entry then
            return
          end
          vim.ui.input({
            prompt = string.format("Edit {{%s}} [%s]: ", entry.key, entry.source),
            default = entry.secret and "" or tostring(entry.value or ""),
          }, function(new_val)
            if new_val == nil then
              return
            end
            if sync_var_write(entry.key, new_val, entry.source, entry.secret) then
              render_vars()
            end
          end)
        end,
        "Edit selected variable",
      },
      {
        "n",
        "d",
        function()
          local entry = current_var()
          if not entry then
            return
          end
          if entry.source == "collection" then
            collection.delete_var(entry.key)
          else
            env.delete_var(entry.key, entry.source)
          end
          render_vars()
        end,
        "Delete selected variable",
      },
      {
        "n",
        "s",
        function()
          local entry = current_var()
          if not entry then
            return
          end
          local next_secret = not entry.secret
          if entry.source == "collection" then
            collection.set_var(entry.key, entry.value, { type = next_secret and "secret" or "default" })
          end
          env.set_secret(entry.key, next_secret, entry.source)
          render_vars()
        end,
        "Toggle secret flag on selected variable",
      },
      {
        "n",
        "S",
        function()
          if env.active_env_file and env.active_env_file ~= "" then
            local ok, err = env.save_env(env.active_env_file, { force = true })
            if ok then
              vim.notify(
                "Saved environment (0600) to " .. env.active_env_file,
                vim.log.levels.INFO,
                { title = "Postman Env" }
              )
            else
              vim.notify("Save environment failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Env" })
            end
            return
          end
          vim.ui.input({
            prompt = "Save environment JSON path: ",
            default = "postman.postman_environment.json",
            completion = "file",
          }, function(path)
            if not path or vim.trim(path) == "" then
              return
            end
            local ok, err = env.save_env(vim.trim(path), { force = true })
            if ok then
              vim.notify(
                "Saved environment (0600) to " .. tostring(env.active_env_file),
                vim.log.levels.INFO,
                { title = "Postman Env" }
              )
              render_vars()
            else
              vim.notify("Save environment failed: " .. tostring(err), vim.log.levels.ERROR, { title = "Postman Env" })
            end
          end)
        end,
        "Save active environment atomically (0600)",
      },
      {
        "n",
        "q",
        function()
          layout.close_panel("variables")
        end,
        "Close variables dialog",
      },
      {
        "n",
        "<Esc>",
        function()
          layout.close_panel("variables")
        end,
        "Close variables dialog",
      },
    })

    return bufnr, winid
  end

  return render_vars()
end

--- Backward-compatible alias for Variable Manager UI
---@param opts? table
---@return integer, integer
function M.show_variables(opts)
  return M.manage_variables(opts)
end

--- Interactive JSONPath variable extraction prompt without leaking secret values in vim.notify
---@param res_or_json table|string
function M.prompt_extract_variable(res_or_json)
  local json_content = type(res_or_json) == "table" and (res_or_json.raw_body or res_or_json.body) or res_or_json
  if type(json_content) ~= "string" or vim.trim(json_content) == "" then
    vim.notify("No response body available to extract from", vim.log.levels.WARN, { title = "Postman" })
    return
  end

  vim.ui.input({
    prompt = "Enter JSONPath to extract (e.g. token, data.token, items[0].id): ",
    default = "token",
  }, function(field_path)
    if not field_path or field_path == "" then
      return
    end

    vim.ui.input({
      prompt = "Enter variable name to save into runtime scope: ",
      default = field_path:match("[^%.%[%]]+$") or "token",
    }, function(var_name)
      if not var_name or var_name == "" then
        return
      end

      local ok, val_or_err = env.extract_from_json(json_content, field_path, var_name)
      if not ok then
        vim.notify("Failed to extract: " .. tostring(val_or_err), vim.log.levels.ERROR, { title = "Postman" })
      end
    end)
  end)
end

return M
