-- =============================================================================
-- lua/posting/core/collections.lua
-- Collection tree scanning and filesystem CRUD for folders and .posting.yaml
-- =============================================================================

local state = require("posting.state")
local storage = require("posting.core.storage")

local M = {}

local POSTING_EXT = ".posting.yaml"

---@class PostingTreeNode
---@field type "folder"|"request"
---@field name string
---@field path string
---@field depth integer
---@field expanded boolean
---@field method? string
---@field children? PostingTreeNode[]

--- Sanitize a display name into a safe filename slug
---@param name string
---@return string
local function slugify(name)
  local s = vim.trim(tostring(name or ""))
  s = s:gsub("%.posting%.yaml$", "")
  s = s:gsub("[^%w%-%_%.]+", "_")
  s = s:gsub("^_+", ""):gsub("_+$", "")
  if s == "" or s == "." or s == ".." then
    return "untitled"
  end
  return s:lower()
end

--- Validate a single path component (no slashes or traversal)
---@param name any
---@return boolean, string|nil
local function validate_segment(name)
  if type(name) ~= "string" or vim.trim(name) == "" then
    return false, "Name cannot be empty"
  end
  if name:find("[/\\]") or name == "." or name == ".." then
    return false, "Invalid name: must not contain path separators"
  end
  return true, nil
end

--- Quickly extract `name` and `method` from a `.posting.yaml` file without full parsing overhead
---@param path string
---@return string, string
local function peek_request_meta(path)
  local fallback_name = vim.fs.basename(path):gsub("%.posting%.yaml$", "")
  local req = storage.load_request_file(path)
  if req then
    return req.name or fallback_name, (req.method or "GET"):upper()
  end
  return fallback_name, "GET"
end

---@param dir string
---@param expanded_map? table<string, boolean>
---@param depth integer
---@return PostingTreeNode[]
local function scan_dir_recursive(dir, expanded_map, depth)
  local nodes = {}
  local handle = vim.uv.fs_scandir(dir)
  if not handle then
    return nodes
  end

  local folders = {}
  local requests = {}

  while true do
    local name, ftype = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    -- Skip hidden files/dirs (.git, .env, etc.)
    if name:sub(1, 1) ~= "." then
      local full_path = vim.fs.joinpath(dir, name)
      if not ftype then
        local st = vim.uv.fs_stat(full_path)
        ftype = st and st.type or nil
      end
      if ftype == "directory" then
        table.insert(folders, { name = name, path = full_path })
      elseif ftype == "file" and name:sub(-#POSTING_EXT) == POSTING_EXT then
        table.insert(requests, { name = name, path = full_path })
      end
    end
  end

  table.sort(folders, function(a, b)
    return a.name:lower() < b.name:lower()
  end)
  table.sort(requests, function(a, b)
    return a.name:lower() < b.name:lower()
  end)

  for _, f in ipairs(folders) do
    local is_expanded = expanded_map ~= nil and expanded_map[f.path] == true
    table.insert(nodes, {
      type = "folder",
      name = f.name,
      path = f.path,
      depth = depth,
      expanded = is_expanded,
      children = scan_dir_recursive(f.path, expanded_map, depth + 1),
    })
  end

  for _, r in ipairs(requests) do
    local display_name, method = peek_request_meta(r.path)
    table.insert(nodes, {
      type = "request",
      name = display_name,
      path = r.path,
      depth = depth,
      expanded = false,
      method = method,
    })
  end

  return nodes
end

--- Scan a collection directory into a hierarchical list of folder and request nodes.
---@param dir string
---@param expanded_map? table<string, boolean>
---@return PostingTreeNode[]
function M.scan_tree(dir, expanded_map)
  if type(dir) ~= "string" or dir == "" then
    return {}
  end
  if vim.fn.isdirectory(dir) ~= 1 then
    return {}
  end
  return scan_dir_recursive(dir, expanded_map, 0)
end

--- Create a new `.posting.yaml` request file in `dir` with the given display name.
---@param dir string
---@param name string
---@return table|nil, string|nil
function M.create_request(dir, name)
  if type(dir) ~= "string" or dir == "" then
    return nil, "Invalid directory"
  end
  if type(name) ~= "string" or vim.trim(name) == "" then
    return nil, "Request name cannot be empty"
  end

  vim.fn.mkdir(dir, "p")
  local base_slug = slugify(name)
  local candidate = vim.fs.joinpath(dir, base_slug .. POSTING_EXT)
  local idx = 1
  while vim.uv.fs_stat(candidate) do
    candidate = vim.fs.joinpath(dir, string.format("%s_%d%s", base_slug, idx, POSTING_EXT))
    idx = idx + 1
  end

  local req = state.new_request({
    name = vim.trim(name),
    file_path = candidate,
    dirty = false,
  })
  local ok, path_or_err = storage.save_request_file(req, candidate)
  if not ok then
    return nil, path_or_err
  end
  return req, nil
end

--- Create a new folder inside `dir`.
---@param dir string
---@param name string
---@return boolean, string|nil
function M.create_folder(dir, name)
  if type(dir) ~= "string" or dir == "" then
    return false, "Invalid directory"
  end
  local ok_seg, seg_err = validate_segment(name)
  if not ok_seg then
    return false, seg_err
  end

  local target = vim.fs.joinpath(dir, vim.trim(name))
  if vim.uv.fs_stat(target) then
    return false, "Folder already exists: " .. target
  end

  local res = vim.fn.mkdir(target, "p")
  if res ~= 1 then
    return false, "Failed to create folder: " .. target
  end
  return true, nil
end

--- Rename a folder or `.posting.yaml` request file.
---@param old_path string
---@param new_name string
---@return boolean, string
function M.rename_item(old_path, new_name)
  if type(old_path) ~= "string" or old_path == "" or not vim.uv.fs_stat(old_path) then
    return false, "Source path does not exist"
  end
  local ok_seg, seg_err = validate_segment(new_name)
  if not ok_seg then
    return false, seg_err or "Invalid name"
  end

  local parent = vim.fs.dirname(old_path)
  local trimmed = vim.trim(new_name)
  local is_request = old_path:sub(-#POSTING_EXT) == POSTING_EXT
  local target_filename = trimmed

  if is_request and target_filename:sub(-#POSTING_EXT) ~= POSTING_EXT then
    target_filename = slugify(trimmed) .. POSTING_EXT
  end

  local new_path = vim.fs.joinpath(parent, target_filename)
  if new_path == old_path then
    return true, new_path
  end
  if vim.uv.fs_stat(new_path) then
    return false, "Target already exists: " .. new_path
  end

  local ok_ren, rerr = vim.uv.fs_rename(old_path, new_path)
  if not ok_ren then
    return false, "Rename failed: " .. tostring(rerr)
  end

  if is_request then
    local req = storage.load_request_file(new_path)
    if req then
      req.name = trimmed:gsub("%.posting%.yaml$", "")
      storage.save_request_file(req, new_path)
    end
  end

  return true, new_path
end

--- Delete a request file or folder (recursively).
---@param path string
---@return boolean, string|nil
function M.delete_item(path)
  if type(path) ~= "string" or path == "" then
    return false, "Invalid path"
  end
  local st = vim.uv.fs_stat(path)
  if not st then
    return false, "Path does not exist"
  end

  if st.type == "directory" then
    local res = vim.fn.delete(path, "rf")
    if res ~= 0 then
      return false, "Failed to delete directory: " .. path
    end
    return true, nil
  end

  local ok_rm, rerr = vim.uv.fs_unlink(path)
  if not ok_rm then
    return false, "Failed to delete file: " .. tostring(rerr)
  end
  return true, nil
end

--- Duplicate a `.posting.yaml` request file in the same directory.
---@param path string
---@return string|nil, string|nil
function M.duplicate_request(path)
  local req, err = storage.load_request_file(path)
  if not req then
    return nil, err
  end

  local dir = vim.fs.dirname(path)
  local base = vim.fs.basename(path):gsub("%.posting%.yaml$", "")
  local candidate = vim.fs.joinpath(dir, base .. "_copy" .. POSTING_EXT)
  local idx = 2
  while vim.uv.fs_stat(candidate) do
    candidate = vim.fs.joinpath(dir, string.format("%s_copy_%d%s", base, idx, POSTING_EXT))
    idx = idx + 1
  end

  req.name = (req.name or base) .. " (Copy)"
  req.file_path = candidate
  local ok, path_or_err = storage.save_request_file(req, candidate)
  if not ok then
    return nil, path_or_err
  end
  return path_or_err, nil
end

--- Move a file or folder into `dest_dir`.
---@param src_path string
---@param dest_dir string
---@return boolean, string
function M.move_item(src_path, dest_dir)
  if type(src_path) ~= "string" or src_path == "" or not vim.uv.fs_stat(src_path) then
    return false, "Source path does not exist"
  end
  if type(dest_dir) ~= "string" or dest_dir == "" or vim.fn.isdirectory(dest_dir) ~= 1 then
    return false, "Destination directory does not exist"
  end

  local base = vim.fs.basename(src_path)
  local new_path = vim.fs.joinpath(dest_dir, base)
  if new_path == src_path then
    return true, new_path
  end
  if vim.uv.fs_stat(new_path) then
    return false, "Destination already contains: " .. base
  end

  local ok_mv, merr = vim.uv.fs_rename(src_path, new_path)
  if not ok_mv then
    return false, "Move failed: " .. tostring(merr)
  end
  return true, new_path
end

return M
