-- Module load, zero global leaks, deprecation hook, and strict acyclic DAG check.
-- Usage: nvim --headless -u NONE -l tests/postman/check_load.lua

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

-- Canonical DAG levels from SPEC.md §4 (Levels 0-9)
local DAG_LEVELS = {
  ["postman.config"] = 0,
  ["postman.utils.validate"] = 0,

  ["postman.utils.redact"] = 1,
  ["postman.utils.json"] = 1,
  ["postman.utils.treesitter"] = 1,

  ["postman.auth"] = 2,
  ["postman.env"] = 2,
  ["postman.history"] = 2,

  ["postman.parser"] = 3,

  ["postman.collection"] = 4,
  ["postman.runner"] = 4,

  ["postman.ui.layout"] = 5,

  ["postman.ui.request_builder"] = 6,
  ["postman.ui.response_viewer"] = 6,
  ["postman.ui.browser"] = 6,

  ["postman.ui"] = 7,

  ["postman.keymaps"] = 8,
  ["postman.health"] = 8,

  ["postman"] = 9,
}

local function canonical_mod(name)
  if name == "postman.init" then
    return "postman"
  end
  return name
end

local function is_postman_mod(name)
  return name == "postman" or name:sub(1, 8) == "postman."
end

local function file_to_mod(path)
  local rel = path:sub(#(root .. "/lua/") + 1)
  local no_ext = rel:sub(1, -5) -- strip .lua
  local dotted = no_ext:gsub("/", ".")
  return canonical_mod(dotted)
end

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

-- Strip Lua comments while preserving strings so comments referencing require("postman") don't false-positive.
local function strip_lua_comments(src)
  local out = {}
  local i = 1
  local n = #src
  while i <= n do
    local c = src:sub(i, i)
    if c == '"' or c == "'" then
      local q = c
      local j = i + 1
      while j <= n do
        local cj = src:sub(j, j)
        if cj == "\\" then
          j = j + 2
        elseif cj == q then
          j = j + 1
          break
        else
          j = j + 1
        end
      end
      table.insert(out, src:sub(i, j - 1))
      i = j
    elseif src:sub(i, i + 1) == "--" then
      local eqs = src:match("^%-%-%[(=*)%[", i)
      if eqs ~= nil then
        local close_pat = "]" .. eqs .. "]"
        local s_end = src:find(close_pat, i + 4 + #eqs, true)
        if s_end then
          i = s_end + #close_pat
        else
          i = n + 1
        end
      else
        local nl = src:find("\n", i + 2, true)
        if nl then
          table.insert(out, "\n")
          i = nl + 1
        else
          i = n + 1
        end
      end
    elseif c == "[" then
      local eqs = src:match("^%[(=*)%[", i)
      if eqs ~= nil then
        local close_pat = "]" .. eqs .. "]"
        local s_end = src:find(close_pat, i + 2 + #eqs, true)
        if s_end then
          table.insert(out, src:sub(i, s_end + #close_pat - 1))
          i = s_end + #close_pat
        else
          table.insert(out, src:sub(i))
          i = n + 1
        end
      else
        table.insert(out, c)
        i = i + 1
      end
    else
      table.insert(out, c)
      i = i + 1
    end
  end
  return table.concat(out)
end

local function unload_postman_modules()
  for mod in pairs(package.loaded) do
    if is_postman_mod(mod) then
      package.loaded[mod] = nil
    end
  end
end

local files = {}
collect_lua_files(root .. "/lua/postman", files)
table.sort(files)

if #files == 0 then
  io.stderr:write("[FAIL] No .lua files found under lua/postman/\n")
  ctx.cleanup()
  os.exit(1)
end

local modules = {}
local mod_to_file = {}
for _, f in ipairs(files) do
  local mod = file_to_mod(f)
  table.insert(modules, mod)
  mod_to_file[mod] = f
end

-- Sort modules by DAG level ascending, then name, for deterministic reporting.
table.sort(modules, function(a, b)
  local la = DAG_LEVELS[a] or 999
  local lb = DAG_LEVELS[b] or 999
  if la ~= lb then
    return la < lb
  end
  return a < b
end)

local errors = {}
local deprecations = {}
local dag_violations = {}
local seen_violation = {}

local function record_dag_violation(msg)
  if not seen_violation[msg] then
    seen_violation[msg] = true
    table.insert(dag_violations, msg)
  end
end

local function check_edge(caller, dep, kind)
  local c = canonical_mod(caller)
  local d = canonical_mod(dep)
  local lc = DAG_LEVELS[c]
  local ld = DAG_LEVELS[d]

  if lc == nil then
    record_dag_violation(string.format("%s (%s): module %q is not registered in DAG_LEVELS", c, kind, c))
    return
  end
  if ld == nil then
    record_dag_violation(string.format("%s (%s): required unregistered postman module %q", c, kind, d))
    return
  end
  if d == "postman" then
    record_dag_violation(
      string.format(
        "%s (Level %d, %s) requires %q — postman.init must NEVER be required by submodules",
        c,
        lc,
        kind,
        d
      )
    )
    return
  end
  if lc == 6 and ld == 6 and c ~= d then
    record_dag_violation(string.format("%s (Level 6 UI panel, %s) requires sibling Level 6 panel %q", c, kind, d))
    return
  end
  if lc == 6 and ld == 7 then
    record_dag_violation(string.format("%s (Level 6 UI panel, %s) requires %q (Level 7)", c, kind, d))
    return
  end
  if ld >= lc then
    record_dag_violation(
      string.format(
        "%s (Level %d, %s) requires %q (Level %d) — violates strict DAG (dep level must be < caller level)",
        c,
        lc,
        kind,
        d,
        ld
      )
    )
  end
end

-- 1. Check DAG registration + static requires (catches lazy requires inside functions)
for _, mod in ipairs(modules) do
  if DAG_LEVELS[mod] == nil then
    record_dag_violation(string.format("Unregistered module in lua/postman/: %q (missing from SPEC.md §4 DAG)", mod))
  end
  local path = mod_to_file[mod]
  local fh = io.open(path, "r")
  if fh then
    local content = fh:read("*a")
    fh:close()
    local stripped = strip_lua_comments(content)
    for dep in stripped:gmatch("require%s*%(?%s*[\"'](postman[^\"']*)[\"']%s*%)?") do
      check_edge(mod, dep, "static")
    end
  end
end

-- 2. Hook vim.deprecate and _G.require for runtime load + DAG + package.loaded verification
local orig_deprecate = vim.deprecate
local orig_require = _G.require
local require_stack = {}
local stack_set = {}

vim.deprecate = function(name, alternative, version, plugin, backtrace)
  table.insert(deprecations, {
    name = tostring(name),
    alternative = tostring(alternative),
    version = tostring(version),
    plugin = tostring(plugin),
    trace = debug.traceback("", 2),
  })
end

_G.require = function(modname)
  local canon = canonical_mod(modname)
  local postman_target = is_postman_mod(canon)
  local caller = require_stack[#require_stack]

  if postman_target and caller then
    check_edge(caller, canon, "runtime")
    if stack_set[canon] then
      record_dag_violation(
        string.format(
          "Circular dependency detected: %s -> %s (stack: %s)",
          caller,
          canon,
          table.concat(require_stack, " -> ")
        )
      )
    end
  end

  if postman_target then
    table.insert(require_stack, canon)
    stack_set[canon] = (stack_set[canon] or 0) + 1
  end

  local ok, res = pcall(orig_require, modname)

  if postman_target then
    stack_set[canon] = stack_set[canon] - 1
    if stack_set[canon] <= 0 then
      stack_set[canon] = nil
    end
    table.remove(require_stack)
  end

  if not ok then
    error(res, 2)
  end
  return res
end

-- Test each module standalone (cleared package.loaded) so missing requires or order issues surface.
for _, mod in ipairs(modules) do
  unload_postman_modules()
  -- Re-ensure history redirection if config gets reloaded
  local ok, res = pcall(_G.require, mod)
  if not ok then
    table.insert(errors, string.format("[FAIL] require(%q): %s", mod, tostring(res)))
    print(string.format("[FAIL] %s -> %s", mod, tostring(res)))
  elseif package.loaded[mod] == nil then
    table.insert(errors, string.format("[FAIL] require(%q) returned nil / package.loaded empty", mod))
    print(string.format("[FAIL] %s -> package.loaded empty", mod))
  elseif type(res) ~= "table" then
    table.insert(errors, string.format("[FAIL] require(%q) returned %s (expected table)", mod, type(res)))
    print(string.format("[FAIL] %s -> expected table, got %s", mod, type(res)))
  else
    print(string.format("[PASS] %s (Level %s)", mod, tostring(DAG_LEVELS[mod] or "?")))
  end
end

-- Restore hooks BEFORE checking _G global leaks
_G.require = orig_require
vim.deprecate = orig_deprecate

local leaked_globals = ctx.check_globals()

print("")
print(
  string.format(
    "Modules checked: %d, Load errors: %d, DAG violations: %d, Deprecations: %d, Global leaks: %d",
    #modules,
    #errors,
    #dag_violations,
    #deprecations,
    #leaked_globals
  )
)

if #dag_violations > 0 then
  print("\nDAG Violations:")
  for _, v in ipairs(dag_violations) do
    print("  - " .. v)
  end
end

if #deprecations > 0 then
  print("\nDeprecated Neovim API calls:")
  for _, d in ipairs(deprecations) do
    print(string.format("  - %s (use %s, since %s)%s", d.name, d.alternative, d.version, d.trace))
  end
end

if #leaked_globals > 0 then
  print("\nGlobal _G leaks:")
  for _, g in ipairs(leaked_globals) do
    print("  - _G." .. g)
  end
end

ctx.cleanup()

local all_ok = (#errors == 0 and #dag_violations == 0 and #deprecations == 0 and #leaked_globals == 0)
os.exit(all_ok and 0 or 1)
