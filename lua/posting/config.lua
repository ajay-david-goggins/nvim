-- =============================================================================
-- lua/posting/config.lua
-- Configuration schema, defaults, and Posting keymap definitions
-- =============================================================================

local M = {}

local defaults = {
  -- Directory where .posting.yaml collections are stored (defaults to CWD/.posting or ~/.local/share/posting)
  collection_dir = nil,
  -- Layout mode: "stacked" (default in Posting) or "side_by_side"
  layout = "stacked",
  -- Show collection sidebar on open
  show_sidebar = true,
  sidebar_width = 30,
  -- HTTP defaults
  timeout = 30,
  follow_redirects = true,
  verify_ssl = true,
  proxy = nil,
  -- Response formatting
  response = {
    pretty_json = true,
    wrap = false,
    max_pretty_bytes = 524288,
  },
  -- Environments
  use_host_environment = false,
  -- Global launch keymap (set to false to disable)
  launch_keymap = "<leader>P",
  -- Posting keybindings (Alt-based inside Posting UI; <C-w>hjkl, <C-h> BS, <C-j> CR preserved)
  keymap = {
    send_request = { "<M-j>", "<M-CR>", "<F5>" },
    save_request = "<M-s>",
    new_request = "<M-n>",
    close_tab = "<M-w>",
    next_tab = "gt",
    prev_tab = "gT",
    jump_mode = "<M-o>",
    command_palette = "<M-p>",
    toggle_sidebar = "<M-h>",
    focus_url = "<M-l>",
    focus_method = "<M-t>",
    expand_panel = "<M-z>",
    variables = "<M-v>",
    help = "<F1>",
    open_pager = "<F3>",
    open_editor = "<F4>",
    quit = "q",
  },
}

local current = vim.deepcopy(defaults)

---@param opts? table
---@return table
function M.setup(opts)
  current = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  return current
end

---@return table
function M.get()
  return current
end

--- Resolve default collection directory: CWD if it has .posting.yaml files, else stdpath("data")/posting
---@return string
function M.resolve_collection_dir()
  if current.collection_dir and current.collection_dir ~= "" then
    return vim.fn.expand(current.collection_dir)
  end
  local cwd = vim.fn.getcwd()
  local cwd_posting = vim.fs.joinpath(cwd, ".posting")
  if vim.fn.isdirectory(cwd_posting) == 1 then
    return cwd_posting
  end
  -- Check if CWD itself contains any *.posting.yaml
  local found = vim.fs.find(function(name)
    return name:match("%.posting%.yaml$") ~= nil
  end, { path = cwd, type = "file", limit = 1 })
  if #found > 0 then
    return cwd
  end
  return vim.fs.joinpath(vim.fn.stdpath("data"), "posting", "default")
end

return M
