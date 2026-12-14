-- =============================================================================
-- lua/postman/utils/validate.lua
-- Input, URL, Header, Path, Form-Encoding & Secure File Persistence (Level 0)
-- =============================================================================

local M = {}

M.ALLOWED_METHODS = {
  GET = true,
  POST = true,
  PUT = true,
  PATCH = true,
  DELETE = true,
  HEAD = true,
  OPTIONS = true,
}

M.SECURE_FILE_MODE = 384 -- 0600 octal

--- Validate and normalize an HTTP method against the strict whitelist
---@param method any
---@return string|nil, string|nil
function M.method(method)
  if type(method) ~= "string" then
    return nil, "HTTP method must be a string"
  end
  local upper = vim.trim(method):upper()
  if upper == "" or not M.ALLOWED_METHODS[upper] then
    return nil, "Unsupported HTTP method: " .. tostring(method)
  end
  return upper, nil
end

--- Validate and normalize an HTTP/HTTPS URL
--- Rejects empty strings, whitespace/control chars, and non-http(s) schemes.
--- Auto-prefixes "http://" when no scheme is present.
---@param url any
---@return string|nil, string|nil
function M.url(url)
  if type(url) ~= "string" or url == "" or url:match("^%s*$") then
    return nil, "URL cannot be empty"
  end

  -- Reject NUL, ASCII control characters (0x00-0x1f, 0x7f), and whitespace
  if url:find("[%z\1-\31\127%s]") then
    return nil, "URL contains whitespace or control characters"
  end

  local scheme = url:match("^([%a][%w%+%-%.]*)://")
  if scheme then
    local lower_scheme = scheme:lower()
    if lower_scheme ~= "http" and lower_scheme ~= "https" then
      return nil, "Unsupported URL scheme '" .. scheme .. "' (only http and https are allowed)"
    end
    local rest = url:sub(#scheme + 4)
    if rest == "" or rest:match("^/") or rest:match("^[%?%#]") then
      return nil, "URL is missing a host"
    end
    return lower_scheme .. "://" .. rest, nil
  end

  -- Reject scheme:/path or scheme:payload without // (e.g. file:/etc/passwd, javascript:...)
  -- while allowing host:port (digits after colon)
  local colon_scheme, after_colon = url:match("^([%a][%w%+%-%.]*):(.*)$")
  if colon_scheme and not after_colon:match("^%d+") then
    return nil, "Unsupported URL scheme '" .. colon_scheme .. "' (only http and https are allowed)"
  end

  if url:sub(1, 1) == "-" then
    return nil, "URL cannot start with '-'"
  end

  return "http://" .. url, nil
end

--- Validate an HTTP header name and value against CRLF/NUL/control injection
---@param name any
---@param val any
---@return boolean, string|nil
function M.header(name, val)
  if type(name) ~= "string" or name == "" then
    return false, "Header name cannot be empty"
  end
  if name:find("[%z\1-\31\127]") then
    return false, "Header name contains control characters"
  end
  if name:match("[^%w%-_%.]") then
    return false, "Invalid header name: " .. name
  end

  if val == nil then
    val = ""
  end
  if type(val) ~= "string" then
    return false, "Header value must be a string"
  end
  -- Allow horizontal tab (0x09) in header values, reject NUL, CR, LF, and other control chars
  if val:find("[%z\1-\8\10-\31\127]") then
    return false, "Header value contains invalid control characters or CRLF"
  end

  return true, nil
end

--- Check if a file exists and is readable
---@param path string
---@return boolean, string|nil
function M.is_readable_file(path)
  if type(path) ~= "string" or path == "" then
    return false, "Path cannot be empty"
  end
  local st = vim.uv.fs_stat(path)
  if not st then
    return false, "File does not exist: " .. path
  end
  if st.type ~= "file" then
    return false, "Path is not a regular file: " .. path
  end
  if not vim.uv.fs_access(path, "R") then
    return false, "File is not readable: " .. path
  end
  return true, nil
end

--- Check if a path's parent directory exists and is writable
---@param path string
---@return boolean, string|nil
function M.is_writable_parent(path)
  if type(path) ~= "string" or path == "" then
    return false, "Path cannot be empty"
  end
  local parent = vim.fs.dirname(path)
  if not parent or parent == "" then
    return false, "Cannot determine parent directory for: " .. path
  end
  local st = vim.uv.fs_stat(parent)
  if not st or st.type ~= "directory" then
    return false, "Parent directory does not exist: " .. parent
  end
  if not vim.uv.fs_access(parent, "W") then
    return false, "Parent directory is not writable: " .. parent
  end
  return true, nil
end

--- Check whether writing to path would overwrite an existing file
---@param path string
---@param force? boolean
---@return boolean, string|nil
function M.check_overwrite(path, force)
  if force then
    return true, nil
  end
  if vim.uv.fs_stat(path) ~= nil then
    return false, "File already exists: " .. path
  end
  return true, nil
end

--- Normalize and validate a filesystem path with optional traversal and permission checks
---@param path any
---@param opts? { base_dir?: string, must_exist?: boolean, check_readable?: boolean, check_writable_parent?: boolean, allow_overwrite?: boolean, no_overwrite?: boolean, force?: boolean }
---@return string|nil, string|nil
function M.safe_path(path, opts)
  opts = opts or {}
  if type(path) ~= "string" or path == "" or path:match("^%s*$") then
    return nil, "Path cannot be empty"
  end
  if path:find("[%z\1-\31\127]") then
    return nil, "Path contains NUL or control characters"
  end

  local target
  if opts.base_dir and opts.base_dir ~= "" then
    if opts.base_dir:find("[%z\1-\31\127]") then
      return nil, "base_dir contains NUL or control characters"
    end
    local norm_base = vim.fs.abspath(vim.fs.normalize(opts.base_dir))
    if #norm_base > 1 and norm_base:sub(-1) == "/" then
      norm_base = norm_base:sub(1, -2)
    end

    if path:sub(1, 1) ~= "/" and path:sub(1, 1) ~= "~" then
      target = vim.fs.abspath(vim.fs.normalize(vim.fs.joinpath(norm_base, path)))
    else
      target = vim.fs.abspath(vim.fs.normalize(path))
    end

    local prefix = (norm_base == "/") and "/" or (norm_base .. "/")
    if target ~= norm_base and target:sub(1, #prefix) ~= prefix then
      return nil, "Path escapes allowed base directory: " .. path
    end
  else
    target = vim.fs.abspath(vim.fs.normalize(path))
  end

  if opts.must_exist and not vim.uv.fs_stat(target) then
    return nil, "Path does not exist: " .. target
  end

  if opts.check_readable then
    local ok, err = M.is_readable_file(target)
    if not ok then
      return nil, err
    end
  end

  if opts.check_writable_parent then
    local ok, err = M.is_writable_parent(target)
    if not ok then
      return nil, err
    end
  end

  if (opts.allow_overwrite == false or opts.no_overwrite == true) and not opts.force then
    local ok, err = M.check_overwrite(target, false)
    if not ok then
      return nil, err
    end
  end

  return target, nil
end

--- RFC-3986 percent-encode a single form/query component (encodes &, =, +, spaces, etc.)
---@param str any
---@return string
function M.encode_form_component(str)
  if str == nil then
    return ""
  end
  local s = tostring(str)
  return (s:gsub("([^%w%-_%.~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

--- Encode an ordered list of { key, value, enabled?, disabled? } pairs as x-www-form-urlencoded
--- Preserves key order and duplicate keys.
---@param pairs_list table[]|nil
---@return string
function M.encode_urlencoded_pairs(pairs_list)
  if type(pairs_list) ~= "table" then
    return ""
  end
  local parts = {}
  for _, item in ipairs(pairs_list) do
    if type(item) == "table" and item.key ~= nil then
      local is_enabled = (item.enabled == nil or item.enabled == true) and not item.disabled
      if is_enabled then
        local k = M.encode_form_component(item.key)
        local v = M.encode_form_component(item.value or "")
        table.insert(parts, k .. "=" .. v)
      end
    end
  end
  return table.concat(parts, "&")
end

---@param fd integer
---@param data string
---@return boolean, string|nil
local function write_all(fd, data)
  local offset = 0
  local total = #data
  while offset < total do
    local chunk = offset == 0 and data or data:sub(offset + 1)
    local written, werr = vim.uv.fs_write(fd, chunk, -1)
    if not written then
      return false, tostring(werr or "write failed")
    end
    offset = offset + written
  end
  return true, nil
end

--- Create an exclusive 0600 temporary file and return its path
---@param prefix? string
---@return string|nil, string|nil
function M.create_secure_temp_file(prefix)
  local base = vim.fn.tempname()
  local dir = vim.fs.dirname(base)
  local tag = prefix or "postman"
  for attempt = 1, 8 do
    local candidate = string.format("%s/%s_%d_%d_%d", dir, tag, vim.uv.getpid(), vim.uv.hrtime() % 1000000, attempt)
    local fd, err = vim.uv.fs_open(candidate, "wx", M.SECURE_FILE_MODE)
    if fd then
      pcall(vim.uv.fs_chmod, candidate, M.SECURE_FILE_MODE)
      vim.uv.fs_close(fd)
      return candidate, nil
    end
    if attempt == 8 then
      return nil, "Failed to create secure temp file: " .. tostring(err)
    end
  end
  return nil, "Failed to create secure temp file"
end

--- Atomically write content to a file with 0600 (384 octal) permissions
---@param path string
---@param content string
---@param opts? { mode?: integer, atomic?: boolean, base_dir?: string, allow_overwrite?: boolean, no_overwrite?: boolean, force?: boolean }
---@return boolean, string|nil
function M.write_secure_file(path, content, opts)
  opts = opts or {}
  local mode = opts.mode or M.SECURE_FILE_MODE
  local norm, err = M.safe_path(path, {
    base_dir = opts.base_dir,
    check_writable_parent = true,
    allow_overwrite = opts.allow_overwrite,
    no_overwrite = opts.no_overwrite,
    force = opts.force,
  })
  if not norm then
    return false, err
  end

  local data = tostring(content or "")
  if opts.atomic == false then
    local fd, oerr = vim.uv.fs_open(norm, "w", mode)
    if not fd then
      return false, "Failed to open file: " .. tostring(oerr)
    end
    local wok, werr = write_all(fd, data)
    vim.uv.fs_close(fd)
    if not wok then
      return false, "Failed to write file: " .. tostring(werr)
    end
    pcall(vim.uv.fs_chmod, norm, mode)
    return true, nil
  end

  local dir = vim.fs.dirname(norm)
  local tmp = nil
  local fd = nil
  for attempt = 1, 8 do
    local candidate =
      string.format("%s/.postman_tmp_%d_%d_%d", dir, vim.uv.getpid(), vim.uv.hrtime() % 1000000, attempt)
    local opened, oerr = vim.uv.fs_open(candidate, "wx", mode)
    if opened then
      fd = opened
      tmp = candidate
      break
    end
    if attempt == 8 then
      return false, "Failed to create temp file for atomic write: " .. tostring(oerr)
    end
  end

  local wok, werr = write_all(fd, data)
  vim.uv.fs_close(fd)
  if not wok then
    pcall(vim.uv.fs_unlink, tmp)
    return false, "Failed to write temp file: " .. tostring(werr)
  end

  pcall(vim.uv.fs_chmod, tmp, mode)
  local rok, rerr = vim.uv.fs_rename(tmp, norm)
  if not rok then
    pcall(vim.uv.fs_unlink, tmp)
    return false, "Failed to rename temp file: " .. tostring(rerr)
  end

  pcall(vim.uv.fs_chmod, norm, mode)
  return true, nil
end

return M
