-- Lua syntax & bytecode compilation check for lua/postman/ and lua/plugins/postman.lua.
-- Usage: nvim --headless -u NONE -l tests/postman/check_syntax.lua

local function resolve_root()
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then
    local abs = vim.fs.normalize(vim.fn.fnamemodify(src:sub(2), ":p"))
    return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(abs)))
  end
  return vim.fn.getcwd()
end

local root = resolve_root()

local function collect_lua_files(dir, out)
  if vim.fn.isdirectory(dir) ~= 1 then
    return
  end
  for name, kind in vim.fs.dir(dir) do
    local full = dir .. "/" .. name
    if kind == "directory" then
      collect_lua_files(full, out)
    elseif kind == "file" and name:sub(-4) == ".lua" then
      table.insert(out, full)
    end
  end
end

local files = {}
collect_lua_files(root .. "/lua/postman", files)
table.sort(files)

local plugin_spec = root .. "/lua/plugins/postman.lua"
if vim.uv.fs_stat(plugin_spec) then
  table.insert(files, plugin_spec)
else
  io.stderr:write("[FAIL] Missing expected file: " .. plugin_spec .. "\n")
  os.exit(1)
end

if #files == 0 then
  io.stderr:write("[FAIL] No .lua files found under " .. root .. "/lua/postman\n")
  os.exit(1)
end

local has_luajit = vim.fn.executable("luajit") == 1
local has_luac = vim.fn.executable("luac") == 1
local compiler_name = has_luajit and "luajit -bl" or (has_luac and "luac -p" or "none")

if not has_luajit and not has_luac then
  io.stderr:write("[FAIL] Neither luajit nor luac found in PATH\n")
  os.exit(1)
end

local failed = 0
for _, path in ipairs(files) do
  local rel = path
  if path:sub(1, #root + 1) == root .. "/" then
    rel = path:sub(#root + 2)
  end

  local chunk, load_err = loadfile(path)
  if not chunk then
    failed = failed + 1
    print(string.format("[FAIL] %s (loadfile): %s", rel, tostring(load_err)))
  else
    local cmd = has_luajit and { "luajit", "-bl", path, "/dev/null" } or { "luac", "-p", path }
    local res = vim.system(cmd, { text = true }):wait()
    if res.code ~= 0 then
      failed = failed + 1
      local msg = vim.trim((res.stderr or "") .. "\n" .. (res.stdout or ""))
      print(string.format("[FAIL] %s (%s): %s", rel, compiler_name, msg))
    else
      print(string.format("[PASS] %s (loadfile + %s)", rel, compiler_name))
    end
  end
end

print(string.format("\nSyntax check: %d/%d passed (%s)", #files - failed, #files, compiler_name))
os.exit(failed == 0 and 0 or 1)
