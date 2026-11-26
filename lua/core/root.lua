-- =============================================================================
-- core/root.lua · Centralized Project Root, Tool Discovery & BigFile Detection
-- =============================================================================

local M = {}

---Single source of truth for project root markers across LSP, Telescope, and DAP.
M.markers = {
  ".git",
  "pyproject.toml",
  "setup.cfg",
  "package.json",
  "Cargo.toml",
  "go.mod",
  "pom.xml",
  "build.gradle",
  "gradlew",
  "mvnw",
  "Makefile",
  "sites",
  "Procfile",
}

M.bigfile = {
  max_bytes = 1.5 * 1024 * 1024, -- 1.5 MB
  max_lines = 20000,
  max_line_len = 5000,
}

---Resolve the project root for a buffer (or path) using vim.fs.root,
---falling back to the current working directory.
---@param target? integer|string
---@return string
function M.project_root(target)
  local source = target
  if source == nil or source == 0 then
    local buf_name = vim.api.nvim_buf_get_name(0)
    source = buf_name ~= "" and buf_name or 0
  end
  return vim.fs.root(source, M.markers) or vim.fn.getcwd()
end

---Return the Mason packages base directory or a specific package path.
---@param pkg? string
---@return string
function M.mason_pkg(pkg)
  local base = vim.fn.stdpath("data") .. "/mason/packages"
  if pkg and pkg ~= "" then
    return base .. "/" .. pkg
  end
  return base
end

---Check whether an executable exists on PATH (or as an explicit path).
---@param bin string
---@return boolean
function M.executable(bin)
  return type(bin) == "string" and bin ~= "" and vim.fn.executable(bin) == 1
end

---Discover the best Python executable for a workspace:
---active virtualenv/conda -> local venv directories -> system python3.
---@param start_dir? string
---@return string python_bin, string|nil venv_root
function M.find_python(start_dir)
  local active_venv = vim.env.VIRTUAL_ENV or vim.env.CONDA_PREFIX
  if active_venv and active_venv ~= "" then
    for _, rel in ipairs({ "/bin/python", "/Scripts/python.exe" }) do
      local candidate = active_venv .. rel
      if M.executable(candidate) then
        return candidate, active_venv
      end
    end
  end

  local dir = start_dir or M.project_root(0)
  local venv_names = { ".venv", "venv", "env", ".env" }
  for _ = 1, 15 do
    if not dir or dir == "" then
      break
    end
    for _, name in ipairs(venv_names) do
      for _, rel in ipairs({ "/bin/python", "/Scripts/python.exe" }) do
        local candidate = dir .. "/" .. name .. rel
        if M.executable(candidate) then
          return candidate, dir
        end
      end
    end
    local parent = vim.fs.dirname(dir)
    if not parent or parent == dir then
      break
    end
    dir = parent
  end

  local sys_py = vim.fn.exepath("python3")
  return (sys_py ~= "" and sys_py or "python3"), nil
end

---Discover multi-app bench root (e.g. Frappe bench) if present.
---@param start_dir? string
---@return string|nil
function M.find_bench_root(start_dir)
  local dir = start_dir or M.project_root(0)
  for _ = 1, 15 do
    if not dir or dir == "" then
      break
    end
    local has_apps = vim.fn.isdirectory(dir .. "/apps") == 1
    local has_sites = vim.fn.isdirectory(dir .. "/sites") == 1
    local has_procfile = vim.fn.filereadable(dir .. "/Procfile") == 1
    if has_apps and (has_sites or has_procfile) then
      return dir
    end
    local parent = vim.fs.dirname(dir)
    if not parent or parent == dir then
      break
    end
    dir = parent
  end
  return nil
end

---Determine whether a buffer should be treated as a large file.
---@param bufnr? integer
---@return boolean
function M.is_bigfile(bufnr)
  bufnr = (bufnr and bufnr ~= 0) and bufnr or vim.api.nvim_get_current_buf()
  if vim.b[bufnr].is_bigfile ~= nil then
    return vim.b[bufnr].is_bigfile
  end

  local name = vim.api.nvim_buf_get_name(bufnr)
  if name ~= "" then
    local stat = vim.uv.fs_stat(name)
    if stat and stat.size > M.bigfile.max_bytes then
      vim.b[bufnr].is_bigfile = true
      return true
    end
  end

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if line_count > M.bigfile.max_lines then
    vim.b[bufnr].is_bigfile = true
    return true
  end

  local first_line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
  if first_line and #first_line > M.bigfile.max_line_len then
    vim.b[bufnr].is_bigfile = true
    return true
  end

  return false
end

return M
