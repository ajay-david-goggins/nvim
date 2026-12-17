-- =============================================================================
-- lua/posting/ui/dialogs.lua
-- Posting Modal Dialogs: Method Picker, Env Selector, Variables, Help (F1)
-- =============================================================================

local layout = require("posting.ui.layout")
local state = require("posting.state")
local palette = require("posting.ui.palette")
local completion = require("posting.completion")
local environments = require("posting.core.environments")

local M = {}

---@param title string
---@param lines string[]
---@param width? integer
---@param height? integer
local function open_modal(title, lines, width, height)
  local W = vim.o.columns
  local H = vim.o.lines
  local mw = math.min(width or 66, W - 4)
  local mh = math.min(height or (#lines + 2), H - 4)
  local row = math.max(1, math.floor((H - mh) / 2))
  local col = math.max(1, math.floor((W - mw) / 2))

  local buf = layout.create_scratch_buf("modal", false)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = mw,
    height = mh,
    style = "minimal",
    border = "rounded",
    title = " " .. title .. " ",
    title_pos = "left",
    zindex = 85,
  })
  vim.wo[win].winhighlight = "Normal:PostingNormal,NormalFloat:PostingNormal,FloatBorder:PostingPaletteBorder,CursorLine:PostingTreeSelected"
  vim.wo[win].cursorline = true

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end

  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set("n", "q", close, { buffer = buf, silent = true, nowait = true })
  return buf, win, close
end

---@param on_select fun(method: string)
function M.select_method(on_select)
  palette.pick({
    title = "HTTP Method (type to filter)",
    width = 42,
    height = 12,
    items = completion.HTTP_METHODS,
    on_select = function(choice)
      if choice and on_select then
        on_select(tostring(choice))
      end
    end,
  })
end

---@param on_select fun(header_name: string)
function M.select_header_key(on_select)
  palette.pick({
    title = "Header Name (type to search or enter custom)",
    width = 56,
    height = 16,
    items = completion.get_header_names(),
    allow_custom = true,
    on_select = function(choice)
      if choice and tostring(choice) ~= "" and on_select then
        local name = tostring(choice)
        completion.record_custom_header(name)
        on_select(name)
      end
    end,
  })
end

---@param header_name string
---@param default_val? string
---@param on_select fun(val: string)
function M.select_header_value(header_name, default_val, on_select)
  local suggestions = completion.get_header_values(header_name)
  if #suggestions == 0 then
    vim.ui.input({ prompt = "Value for " .. header_name .. ": ", default = default_val or "" }, function(v)
      if v ~= nil and on_select then
        on_select(v)
      end
    end)
    return
  end
  palette.pick({
    title = header_name .. " Value (pick or type custom)",
    width = 56,
    height = 14,
    items = suggestions,
    allow_custom = true,
    on_select = function(choice)
      if choice ~= nil and on_select then
        on_select(tostring(choice))
      end
    end,
  })
end

---@param on_change fun()
function M.select_environment(on_change)
  local st = state.get()
  local files = environments.discover_env_files(st.collection_dir)
  local choices = { "default" }
  for _, f in ipairs(files) do
    local name = vim.fn.fnamemodify(f, ":t:r")
    if name ~= "default" and not vim.tbl_contains(choices, name) then
      table.insert(choices, name)
    end
  end
  vim.ui.select(choices, {
    prompt = "Select Environment:",
  }, function(choice)
    if choice then
      st.active_env = choice
      if on_change then
        on_change()
      end
    end
  end)
end

---@param on_change fun()
function M.show_variables(on_change)
  local st = state.get()
  local resolved = environments.resolve_all(st.collection_dir, st.active_env, st.session_vars, false)
  local keys = vim.tbl_keys(resolved)
  table.sort(keys)

  local lines = {
    "  Active Environment: " .. (st.active_env or "default"),
    "  Press 'a' to add/set session var, 'd' to delete, 'r' to reveal/mask, 'q' to close",
    string.rep("─", 62),
  }
  local key_at_line = {}
  local reveal = false

  local function build_lines()
    local out = { lines[1], lines[2], lines[3] }
    key_at_line = {}
    if #keys == 0 then
      table.insert(out, "  (No variables defined)")
    else
      for _, k in ipairs(keys) do
        local info = resolved[k]
        local val = (info.secret and not reveal) and "••••••••" or tostring(info.value or "")
        table.insert(out, string.format("  %-22s │ %-22s [%s]", k, val, info.source or "env"))
        key_at_line[#out] = k
      end
    end
    return out
  end

  local buf, _, close = open_modal("Variables (Ctrl+Shift+V)", build_lines(), 68, 18)

  local function refresh()
    resolved = environments.resolve_all(st.collection_dir, st.active_env, st.session_vars, false)
    keys = vim.tbl_keys(resolved)
    table.sort(keys)
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, build_lines())
    vim.bo[buf].modifiable = false
    if on_change then
      on_change()
    end
  end

  vim.keymap.set("n", "r", function()
    reveal = not reveal
    refresh()
  end, { buffer = buf, silent = true })

  vim.keymap.set("n", "a", function()
    vim.ui.input({ prompt = "Variable name: " }, function(k)
      if not k or k == "" then
        return
      end
      vim.ui.input({ prompt = "Value for ${" .. k .. "}: " }, function(v)
        if v == nil then
          return
        end
        st.session_vars[k] = v
        refresh()
      end)
    end)
  end, { buffer = buf, silent = true })

  vim.keymap.set("n", "d", function()
    local row = vim.api.nvim_win_get_cursor(0)[1]
    local k = key_at_line[row]
    if k and st.session_vars[k] ~= nil then
      st.session_vars[k] = nil
      refresh()
    end
  end, { buffer = buf, silent = true })

  vim.keymap.set("n", "<C-S-v>", close, { buffer = buf, silent = true })
end

function M.show_help()
  local lines = {
    "  POSTING KEYBOARD SHORTCUTS (F1)",
    string.rep("─", 62),
    "  Posting Panel Navigation & Easy Shortcuts",
    "    Ctrl+W h / j / k / l      Spatial move Left / Down / Up / Right",
    "    Ctrl+W w                  Cycle through visible Posting panels",
    "    gs / gh / gu / gr / gp    Jump: Sidebar / History / URL / Req / Resp",
    "    gf / gF / go / ?          Toggle Sidebar / Open Folder / Jump / Help",
    "    :q / :q! / <leader>qq / q Close Posting completely & restore tab",
    "",
    "  Sidebar (Requests & History)",
    "    Tab / H / L / [ / ]       Switch between Requests and History",
    "    Enter / o / l / h         Open or Expand / Collapse folder",
    "    a / A / r / d / c         New Req / Folder / Rename / Delete / Copy",
    "",
    "  Global / Workspace (work in Normal, Insert, & Visual)",
    "    Alt+J / Alt+Enter / F5    Send HTTP request",
    "    Alt+S                     Save active request (.posting.yaml)",
    "    Alt+N / Alt+W             New request tab / Close tab",
    "    gt / gT                   Next / Previous request tab",
    "    Alt+O                     Jump Mode (overlay focus labels)",
    "    Alt+P                     Command Palette (incl. Postman tools)",
    "    Alt+H / Alt+L             Toggle Sidebar / Focus URL Bar",
    "    Alt+T                     Searchable HTTP Method Picker",
    "    Alt+[ / Alt+]             Previous / Next sub-tab (any mode)",
    "    Alt+Z / <leader>zi / zo   Expand / Zoom in / Zoom out panel",
    "    Alt+V                     Variables Manager",
    "    F3 / F4                   Floating Pager / Floating Editor",
    "    Esc / q                   Cancel in-flight / Quit Posting",
    "",
    "  Request & Response Panels (Normal mode)",
    "    [ / ]                     Previous / Next sub-tab",
    "    a / i                     Add row (searchable Headers) / Edit",
    "    e / Enter / K / V         Edit K&V / Key only / Value only",
    "    d / Alt+R                 Delete row / Enable-Disable row",
    "    m / t                     Cycle Body/Auth mode / Content-Type",
    "    / / p / y / x             Filter (jq) / Pretty / Copy / Extract Var",
    "",
    "  Mnemonic <leader>p* Shortcuts (Inside Posting)",
    "    <leader>pq + h/b/p/q/a/i/o  Request: Headers/Body/Path/Query/Auth/Info/Opt",
    "    <leader>ps + b/h/c/t        Response: Body/Headers/Cookies/Trace",
    "    <leader>pu / pm / pr / pw   URL / Method / Run / Write(Save)",
    "    <leader>pn / pc / pe / pv   New / Close / Env / Variables",
    "    <leader>pl / pb / pp / pj   Layout / Sidebar / Palette / Jump",
    "    <leader>px / ph             Extract Var / Help",
  }
  open_modal("Posting Help & Shortcuts", lines, 68, #lines + 2)
end

return M
