-- Isolated test harness and zero-dependency assertion library for lua/postman/.
-- Usage:
--   local h = dofile("tests/postman/harness.lua")
--   local ctx = h.setup_isolation()
--   h.describe("suite", function()
--     h.it("works", function() h.assert_eq(1, 1) end)
--   end)
--   local ok = h.summary()
--   ctx.cleanup()
--   os.exit(ok and 0 or 1)

local M = {}

local state = {
  passed = 0,
  failed = 0,
  suite_stack = {},
  before_each_stack = {},
  after_each_stack = {},
  failures = {},
}

local function format_val(v, depth)
  depth = depth or 0
  local t = type(v)
  if t == "string" then
    return string.format("%q", v)
  elseif t ~= "table" or depth > 3 then
    return tostring(v)
  end
  local keys = {}
  for k in pairs(v) do
    table.insert(keys, k)
  end
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  local parts = {}
  for i = 1, math.min(#keys, 20) do
    local k = keys[i]
    table.insert(parts, tostring(k) .. "=" .. format_val(v[k], depth + 1))
  end
  if #keys > 20 then
    table.insert(parts, "...")
  end
  return "{" .. table.concat(parts, ", ") .. "}"
end

local function deep_eq(a, b, seen)
  if a == b then
    return true
  end
  if type(a) ~= type(b) or type(a) ~= "table" then
    return false
  end
  seen = seen or {}
  if seen[a] and seen[a][b] then
    return true
  end
  seen[a] = seen[a] or {}
  seen[a][b] = true

  for k, v in pairs(a) do
    if not deep_eq(v, b[k], seen) then
      return false
    end
  end
  for k in pairs(b) do
    if a[k] == nil then
      return false
    end
  end
  return true
end

local function fail_assert(default_msg, user_msg)
  local full = user_msg and (user_msg .. ": " .. default_msg) or default_msg
  error(full, 3)
end

function M.assert_eq(actual, expected, msg)
  if not deep_eq(actual, expected) then
    fail_assert(string.format("expected %s, got %s", format_val(expected), format_val(actual)), msg)
  end
end

function M.assert_ne(actual, unexpected, msg)
  if deep_eq(actual, unexpected) then
    fail_assert(string.format("expected value not equal to %s", format_val(unexpected)), msg)
  end
end

function M.assert_true(val, msg)
  if not val then
    fail_assert(string.format("expected truthy value, got %s", format_val(val)), msg)
  end
end

function M.assert_false(val, msg)
  if val then
    fail_assert(string.format("expected falsy value, got %s", format_val(val)), msg)
  end
end

function M.assert_nil(val, msg)
  if val ~= nil then
    fail_assert(string.format("expected nil, got %s", format_val(val)), msg)
  end
end

function M.assert_not_nil(val, msg)
  if val == nil then
    fail_assert("expected non-nil value, got nil", msg)
  end
end

function M.assert_match(str, pattern, msg)
  if type(str) ~= "string" then
    fail_assert(string.format("expected string matching %q, got %s", tostring(pattern), type(str)), msg)
  end
  if not string.match(str, pattern) then
    fail_assert(string.format("string %q did not match pattern %q", str, pattern), msg)
  end
end

function M.assert_not_match(str, pattern, msg)
  if type(str) == "string" and string.match(str, pattern) then
    fail_assert(string.format("string %q unexpectedly matched pattern %q", str, pattern), msg)
  end
end

function M.assert_contains(haystack, needle, msg)
  if type(haystack) == "string" then
    if not string.find(haystack, tostring(needle), 1, true) then
      fail_assert(string.format("expected %q to contain %q", haystack, tostring(needle)), msg)
    end
    return
  elseif type(haystack) == "table" then
    for _, v in ipairs(haystack) do
      if deep_eq(v, needle) then
        return
      end
    end
    fail_assert(string.format("expected table %s to contain %s", format_val(haystack), format_val(needle)), msg)
  end
  fail_assert(string.format("assert_contains unsupported type %s", type(haystack)), msg)
end

function M.assert_throws(fn, pattern, msg)
  if type(fn) ~= "function" then
    fail_assert("assert_throws expects a function", msg)
  end
  local ok, err = pcall(fn)
  if ok then
    fail_assert("expected function to throw an error, but it succeeded", msg)
  end
  if pattern and pattern ~= "" then
    local err_str = tostring(err)
    if not string.match(err_str, pattern) and not string.find(err_str, pattern, 1, true) then
      fail_assert(string.format("error %q did not match %q", err_str, pattern), msg)
    end
  end
  return err
end

function M.before_each(fn)
  local depth = #state.suite_stack
  state.before_each_stack[depth] = state.before_each_stack[depth] or {}
  table.insert(state.before_each_stack[depth], fn)
end

function M.after_each(fn)
  local depth = #state.suite_stack
  state.after_each_stack[depth] = state.after_each_stack[depth] or {}
  table.insert(state.after_each_stack[depth], fn)
end

function M.describe(name, fn)
  table.insert(state.suite_stack, name)
  local depth = #state.suite_stack
  local indent = string.rep("  ", depth - 1)
  print(string.format("%s[SUITE] %s", indent, name))
  local ok, err = xpcall(fn, debug.traceback)
  state.before_each_stack[depth] = nil
  state.after_each_stack[depth] = nil
  table.remove(state.suite_stack)
  if not ok then
    state.failed = state.failed + 1
    local full_name = table.concat(state.suite_stack, " > ")
    if full_name ~= "" then
      full_name = full_name .. " > " .. name
    else
      full_name = name
    end
    table.insert(state.failures, { name = full_name .. " (suite setup error)", err = err })
    print(string.format("%s  [FAIL] suite body error: %s", indent, err))
  end
end

function M.it(name, fn)
  local prefix_parts = {}
  for _, s in ipairs(state.suite_stack) do
    table.insert(prefix_parts, s)
  end
  table.insert(prefix_parts, name)
  local full_name = table.concat(prefix_parts, " > ")
  local indent = string.rep("  ", #state.suite_stack)

  local function run_case()
    for d = 0, #state.suite_stack do
      local hooks = state.before_each_stack[d]
      if hooks then
        for _, hook in ipairs(hooks) do
          hook()
        end
      end
    end
    local ok, err = xpcall(fn, debug.traceback)
    for d = #state.suite_stack, 0, -1 do
      local hooks = state.after_each_stack[d]
      if hooks then
        for _, hook in ipairs(hooks) do
          pcall(hook)
        end
      end
    end
    return ok, err
  end

  local ok, err = run_case()
  if ok then
    state.passed = state.passed + 1
    print(string.format("%s[PASS] %s", indent, name))
  else
    state.failed = state.failed + 1
    table.insert(state.failures, { name = full_name, err = err })
    print(
      string.format("%s[FAIL] %s\n%s%s", indent, name, indent .. "  ", tostring(err):gsub("\n", "\n" .. indent .. "  "))
    )
  end
end

function M.reset()
  state.passed = 0
  state.failed = 0
  state.suite_stack = {}
  state.before_each_stack = {}
  state.after_each_stack = {}
  state.failures = {}
end

function M.stats()
  return {
    passed = state.passed,
    failed = state.failed,
    total = state.passed + state.failed,
    failures = state.failures,
  }
end

function M.summary()
  local total = state.passed + state.failed
  print(string.format("\nSummary: %d passed, %d failed, %d total", state.passed, state.failed, total))
  if state.failed > 0 then
    print("Failures:")
    for i, f in ipairs(state.failures) do
      print(string.format("  %d) %s", i, f.name))
    end
  end
  return state.failed == 0
end

-- Determine repository root from this file's location (tests/postman/harness.lua -> ../..)
function M.repo_root()
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then
    local abs = vim.fs.normalize(vim.fn.fnamemodify(src:sub(2), ":p"))
    local postman_dir = vim.fs.dirname(abs)
    local tests_dir = vim.fs.dirname(postman_dir)
    local root = vim.fs.dirname(tests_dir)
    if root and root ~= "" then
      return root
    end
  end
  return "/home/david/.config/nvim"
end

function M.snapshot_globals()
  local snap = {}
  for k in pairs(_G) do
    snap[k] = true
  end
  return snap
end

function M.check_globals(before_snap, ignore)
  ignore = ignore or {}
  local leaked = {}
  for k in pairs(_G) do
    if not before_snap[k] and not ignore[k] then
      table.insert(leaked, tostring(k))
    end
  end
  table.sort(leaked)
  return leaked
end

local function prepend_package_path(entry)
  local esc = entry:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
  if not package.path:match("^" .. esc .. ";") and not package.path:match(";" .. esc .. ";") then
    package.path = entry .. ";" .. package.path
  end
end

function M.redirect_history(state_dir)
  local hist_file = state_dir .. "/postman_history.json"
  local ok_cfg, cfg = pcall(require, "postman.config")
  if ok_cfg and type(cfg) == "table" then
    if type(cfg.setup) == "function" then
      pcall(cfg.setup, { history = { file = hist_file } })
    end
    if type(cfg.get) == "function" then
      local cur = cfg.get()
      if type(cur) == "table" and type(cur.history) == "table" then
        cur.history.file = hist_file
      end
    end
  end
  return hist_file
end

function M.setup_isolation(opts)
  opts = opts or {}
  local root = opts.root_dir or M.repo_root()

  -- Prepend repo root to runtimepath
  local rtp_list = vim.opt.rtp:get()
  local has_root = false
  for _, p in ipairs(rtp_list) do
    if vim.fs.normalize(p) == vim.fs.normalize(root) then
      has_root = true
      break
    end
  end
  if not has_root then
    vim.opt.rtp:prepend(root)
  end

  -- Prepend lua/ paths to package.path
  prepend_package_path(root .. "/lua/?/init.lua")
  prepend_package_path(root .. "/lua/?.lua")

  -- Create unique temp state directory (0700)
  local state_dir = vim.fn.tempname()
  local ok_mkdir = vim.uv.fs_mkdir(state_dir, 448) -- 0700
  if not ok_mkdir then
    local tmp_base = os.getenv("TMPDIR") or "/tmp"
    state_dir = string.format("%s/postman_test_%d_%d", tmp_base, vim.uv.getpid(), math.random(100000, 999999))
    vim.fn.mkdir(state_dir, "p", 448)
  end

  local prev_xdg_state = vim.env.XDG_STATE_HOME
  vim.env.XDG_STATE_HOME = state_dir

  local globals_before = M.snapshot_globals()
  local cleaned = false

  local function cleanup()
    if cleaned then
      return
    end
    cleaned = true
    if prev_xdg_state ~= nil then
      vim.env.XDG_STATE_HOME = prev_xdg_state
    else
      vim.env.XDG_STATE_HOME = nil
    end
    if state_dir and state_dir ~= "" and state_dir ~= "/" then
      pcall(vim.fs.rm, state_dir, { recursive = true, force = true })
    end
  end

  -- Ensure cleanup runs if Neovim exits normally via :qa
  pcall(vim.api.nvim_create_autocmd, "VimLeavePre", {
    callback = cleanup,
  })

  local ctx = {
    root_dir = root,
    state_dir = state_dir,
    history_file = state_dir .. "/postman_history.json",
    globals_before = globals_before,
    cleanup = cleanup,
    redirect_history = function()
      return M.redirect_history(state_dir)
    end,
    check_globals = function(ignore)
      return M.check_globals(globals_before, ignore)
    end,
    assert_no_globals = function(msg, ignore)
      local leaked = M.check_globals(globals_before, ignore)
      if #leaked > 0 then
        fail_assert("unexpected _G globals leaked: " .. table.concat(leaked, ", "), msg)
      end
    end,
  }

  if opts.redirect_history then
    ctx.redirect_history()
  end

  return ctx
end

function M.teardown_isolation(ctx)
  if ctx and type(ctx.cleanup) == "function" then
    ctx.cleanup()
  end
end

-- Spawn local Python mock HTTP/HTTPS server for integration tests.
function M.start_mock_server(opts)
  opts = opts or {}
  local root = opts.root_dir or M.repo_root()
  local script = root .. "/tests/postman/mock_server.py"
  local python = opts.python or (vim.fn.executable("python3") == 1 and "python3" or "python")

  local cmd = { python, "-u", script }
  if opts.no_https then
    table.insert(cmd, "--no-https")
  end

  local ready_line = nil
  local stderr_chunks = {}
  local exited = false
  local exit_code = nil

  local handle = vim.system(cmd, {
    cwd = root,
    text = true,
    stdout = function(err, data)
      if err or not data then
        return
      end
      for line in data:gmatch("[^\r\n]+") do
        if line:match("^READY ") and not ready_line then
          ready_line = line
        end
      end
    end,
    stderr = function(_, data)
      if data then
        table.insert(stderr_chunks, data)
      end
    end,
  }, function(res)
    exited = true
    exit_code = res.code
  end)

  local timeout_ms = opts.timeout_ms or 5000
  local ok_wait = vim.wait(timeout_ms, function()
    return ready_line ~= nil or exited
  end, 10)

  if not ok_wait or not ready_line then
    pcall(function()
      handle:kill("sigterm")
    end)
    error(
      string.format(
        "mock_server.py failed to start (exited=%s, code=%s, stderr=%s)",
        tostring(exited),
        tostring(exit_code),
        table.concat(stderr_chunks, "")
      )
    )
  end

  local http_port = tonumber(ready_line:match("http=(%d+)"))
  local https_port = tonumber(ready_line:match("https=(%d+)"))
  local cert_path = ready_line:match("cert=(%S+)")
  if cert_path == "" or cert_path == "none" then
    cert_path = nil
  end

  local stopped = false
  local server = {
    handle = handle,
    http_port = http_port,
    https_port = (https_port and https_port > 0) and https_port or nil,
    http_url = "http://127.0.0.1:" .. tostring(http_port),
    https_url = (https_port and https_port > 0) and ("https://127.0.0.1:" .. tostring(https_port)) or nil,
    cert_path = cert_path,
  }

  function server.stop()
    if stopped then
      return
    end
    stopped = true
    if not exited then
      pcall(function()
        handle:kill("sigterm")
      end)
      vim.wait(3000, function()
        return exited
      end, 10)
      if not exited then
        pcall(function()
          handle:kill("sigkill")
        end)
        vim.wait(1000, function()
          return exited
        end, 10)
      end
    end
  end

  return server
end

function M.stop_mock_server(server)
  if server and type(server.stop) == "function" then
    server.stop()
  end
end

return M
