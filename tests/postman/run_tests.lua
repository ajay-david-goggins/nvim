-- Main automated test runner for lua/postman/.
-- Runs check_syntax.lua, check_load.lua, and all discovered tests/postman/test_*.lua suites.
-- Usage: nvim --headless -u NONE -l tests/postman/run_tests.lua [optional-filter]

local function resolve_root()
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then
    local abs = vim.fs.normalize(vim.fn.fnamemodify(src:sub(2), ":p"))
    return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(abs)))
  end
  return vim.fn.getcwd()
end

local root = resolve_root()
local harness = dofile(root .. "/tests/postman/harness.lua")
local ctx = harness.setup_isolation({ root_dir = root })

local filter = _G.arg and _G.arg[1] or nil
local nvim_bin = vim.v.progpath ~= "" and vim.v.progpath or "nvim"

local function run_subtest(label, script_path)
  local suite_state = vim.fn.tempname()
  vim.uv.fs_mkdir(suite_state, 448)

  local t0 = vim.uv.hrtime()
  local res = vim
    .system({
      nvim_bin,
      "--headless",
      "-u",
      "NONE",
      "-l",
      script_path,
    }, {
      cwd = root,
      text = true,
      env = {
        XDG_STATE_HOME = suite_state,
      },
    })
    :wait()
  local elapsed_ms = (vim.uv.hrtime() - t0) / 1e6

  pcall(vim.fs.rm, suite_state, { recursive = true, force = true })

  print(string.format("=== %s (%.1f ms) ===", label, elapsed_ms))
  if res.stdout and res.stdout ~= "" then
    io.write(res.stdout)
    if res.stdout:sub(-1) ~= "\n" then
      io.write("\n")
    end
  end
  if res.stderr and res.stderr ~= "" then
    io.write(res.stderr)
    if res.stderr:sub(-1) ~= "\n" then
      io.write("\n")
    end
  end

  local ok = (res.code == 0)
  print(string.format("[%s] %s (exit=%d)\n", ok and "PASS" or "FAIL", label, res.code or -1))
  return ok
end

local steps = {}
if not filter or filter == "syntax" then
  table.insert(steps, { label = "check_syntax.lua", path = root .. "/tests/postman/check_syntax.lua" })
end
if not filter or filter == "load" then
  table.insert(steps, { label = "check_load.lua", path = root .. "/tests/postman/check_load.lua" })
end

-- Discover tests/postman/test_*.lua
local test_dir = root .. "/tests/postman"
local discovered = {}
if vim.fn.isdirectory(test_dir) == 1 then
  for name, kind in vim.fs.dir(test_dir) do
    if kind == "file" and name:match("^test_.*%.lua$") then
      if not filter or name:find(filter, 1, true) then
        table.insert(discovered, name)
      end
    end
  end
end
table.sort(discovered)

for _, name in ipairs(discovered) do
  table.insert(steps, { label = name, path = test_dir .. "/" .. name })
end

if #discovered == 0 then
  print("Note: No tests/postman/test_*.lua suites discovered" .. (filter and (" matching " .. filter) or "") .. ".\n")
end

local passed = 0
local failed = 0
local failed_names = {}

for _, step in ipairs(steps) do
  if run_subtest(step.label, step.path) then
    passed = passed + 1
  else
    failed = failed + 1
    table.insert(failed_names, step.label)
  end
end

print(string.format("Test Runner Summary: %d passed, %d failed, %d total", passed, failed, passed + failed))
if failed > 0 then
  print("Failed steps: " .. table.concat(failed_names, ", "))
end

ctx.cleanup()
os.exit(failed == 0 and 0 or 1)
