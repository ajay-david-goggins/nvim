-- =============================================================================
-- vimwiki.lua · Personal wiki / notes (lazy-loaded on wiki dir, commands, or keys)
-- =============================================================================

local wiki_repo = vim.env.VIMWIKI_REPO_URL or "https://github.com/ajay-david-goggins/vimwiki_notes.git"
local wiki_dir = vim.fn.expand(vim.env.VIMWIKI_DIR or "~/notes/wiki")
local vault_key = vim.fn.expand(vim.env.VIMWIKI_VAULT_KEY or "~/.vimwiki_vault.key")

local function wiki_git_push(commit_msg)
  local msg = (commit_msg and commit_msg ~= "") and commit_msg or ("wiki sync: " .. os.date("%Y-%m-%d %H:%M:%S"))
  vim.notify("Syncing wiki notes...", vim.log.levels.INFO, { title = "VimWiki Git" })

  vim.system({ "git", "-C", wiki_dir, "add", "-A" }, { text = true }, function(add_res)
    if add_res.code ~= 0 then
      vim.schedule(function()
        vim.notify("git add failed: " .. (add_res.stderr or ""), vim.log.levels.ERROR, { title = "VimWiki Git" })
      end)
      return
    end

    vim.system({ "git", "-C", wiki_dir, "status", "--porcelain" }, { text = true }, function(status_res)
      local has_changes = vim.trim(status_res.stdout or "") ~= ""
      local function do_push()
        vim.system({ "git", "-C", wiki_dir, "push", "-u", "origin", "main" }, { text = true }, function(push_res)
          vim.schedule(function()
            if push_res.code == 0 then
              vim.notify("Wiki pushed successfully", vim.log.levels.INFO, { title = "VimWiki Git" })
            else
              vim.notify("git push failed:\n" .. (push_res.stderr or push_res.stdout or ""), vim.log.levels.ERROR, { title = "VimWiki Git" })
            end
          end)
        end)
      end

      if has_changes then
        vim.system({ "git", "-C", wiki_dir, "commit", "-m", msg }, { text = true }, function(commit_res)
          if commit_res.code ~= 0 then
            vim.schedule(function()
              vim.notify("git commit failed: " .. (commit_res.stderr or ""), vim.log.levels.ERROR, { title = "VimWiki Git" })
            end)
            return
          end
          do_push()
        end)
      else
        do_push()
      end
    end)
  end)
end

local function wiki_git_pull()
  vim.notify("Pulling latest wiki notes...", vim.log.levels.INFO, { title = "VimWiki Git" })
  vim.system({ "git", "-C", wiki_dir, "pull", "--rebase", "origin", "main" }, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        vim.notify("Wiki updated:\n" .. vim.trim(res.stdout or "Already up to date"), vim.log.levels.INFO, { title = "VimWiki Git" })
        vim.cmd("checktime")
      else
        vim.notify("git pull failed:\n" .. (res.stderr or res.stdout or ""), vim.log.levels.ERROR, { title = "VimWiki Git" })
      end
    end)
  end)
end

local function wiki_git_unlock()
  if vim.fn.filereadable(vault_key) ~= 1 then
    vim.notify("Master key not found at " .. vault_key, vim.log.levels.ERROR, { title = "VimWiki Git" })
    return
  end
  if vim.fn.executable("git-crypt") ~= 1 then
    vim.notify("git-crypt binary not found on PATH", vim.log.levels.ERROR, { title = "VimWiki Git" })
    return
  end
  vim.notify("Unlocking encrypted notes with git-crypt...", vim.log.levels.INFO, { title = "VimWiki Git" })
  vim.system({ "git-crypt", "unlock", vault_key }, { cwd = wiki_dir, text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        vim.notify("Notes vault unlocked", vim.log.levels.INFO, { title = "VimWiki Git" })
        vim.cmd("checktime")
      else
        vim.notify("Unlock failed:\n" .. (res.stderr or res.stdout or ""), vim.log.levels.ERROR, { title = "VimWiki Git" })
      end
    end)
  end)
end

local function wiki_git_status()
  vim.system({ "git", "-C", wiki_dir, "status", "-sb" }, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        local out = vim.trim(res.stdout or "")
        local is_encrypted = vim.fn.filereadable(wiki_dir .. "/.gitattributes") == 1
        local is_unlocked = vim.fn.isdirectory(wiki_dir .. "/.git/git-crypt/keys") == 1
        local enc_badge = is_encrypted
            and (is_unlocked and "\nE2E Encryption (Unlocked)" or "\nE2E Encryption (Locked - <leader>wgu)")
          or "\nUnencrypted repo"
        vim.notify((out ~= "" and out or "Clean working tree") .. enc_badge, vim.log.levels.INFO, { title = "VimWiki Git Status" })
      else
        vim.notify("git status failed: " .. (res.stderr or ""), vim.log.levels.ERROR, { title = "VimWiki Git" })
      end
    end)
  end)
end

local function wiki_lazygit()
  local ok, lazygit = pcall(require, "lazygit")
  if ok and lazygit.lazygit then
    lazygit.lazygit(wiki_dir)
  else
    vim.cmd("terminal cd " .. vim.fn.fnameescape(wiki_dir) .. " && lazygit")
  end
end

local function toggle_todo_range(start_line, end_line)
  local bufnr = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, end_line, false)
  if #lines == 0 then
    return
  end

  local has_any_checkbox, has_unchecked, has_non_blank = false, false, false
  for _, line in ipairs(lines) do
    if not line:match("^%s*$") then
      has_non_blank = true
      local box = line:match("^%s*[-*+]%s+%[([%s%w_%-%.])%]") or line:match("^%s*%[([%s%w_%-%.])%]")
      if box then
        has_any_checkbox = true
        if not box:match("[xX]") then
          has_unchecked = true
        end
      end
    end
  end
  if not has_non_blank then
    return
  end

  local is_single_line = (start_line == end_line)
  local new_lines = {}

  for _, line in ipairs(lines) do
    if line:match("^%s*$") then
      table.insert(new_lines, line)
    else
      local new_line = line
      if is_single_line then
        local indent, bullet, box, rest = line:match("^(%s*)([-*+]%s+)%[([%s%w_%-%.])%](.*)$")
        if indent then
          new_line = indent .. bullet .. (box:match("[xX]") and "[ ]" or "[x]") .. rest
        else
          local indent2, box2, rest2 = line:match("^(%s*)%[([%s%w_%-%.])%](.*)$")
          if indent2 then
            new_line = indent2 .. (box2:match("[xX]") and "[ ]" or "[x]") .. rest2
          else
            local indent3, bullet3, rest3 = line:match("^(%s*)([-*+]%s+)(.*)$")
            if indent3 then
              new_line = indent3 .. bullet3 .. "[ ] " .. rest3
            else
              local indent4, rest4 = line:match("^(%s*)(.*)$")
              new_line = indent4 .. "- [ ] " .. rest4
            end
          end
        end
      else
        if not has_any_checkbox then
          local indent, bullet, rest = line:match("^(%s*)([-*+]%s+)(.*)$")
          if indent then
            new_line = indent .. bullet .. "[ ] " .. rest
          else
            local indent2, rest2 = line:match("^(%s*)(.*)$")
            new_line = indent2 .. "- [ ] " .. rest2
          end
        else
          local target_box = has_unchecked and "[x]" or "[ ]"
          local target_prefix = has_unchecked and "[x] " or "[ ] "
          local indent, bullet, _, rest = line:match("^(%s*)([-*+]%s+)%[([%s%w_%-%.])%](.*)$")
          if indent then
            new_line = indent .. bullet .. target_box .. rest
          else
            local indent2, _, rest2 = line:match("^(%s*)%[([%s%w_%-%.])%](.*)$")
            if indent2 then
              new_line = indent2 .. target_box .. rest2
            else
              local indent3, bullet3, rest3 = line:match("^(%s*)([-*+]%s+)(.*)$")
              if indent3 then
                new_line = indent3 .. bullet3 .. target_prefix .. rest3
              else
                local indent4, rest4 = line:match("^(%s*)(.*)$")
                new_line = indent4 .. "- " .. target_prefix .. rest4
              end
            end
          end
        end
      end
      table.insert(new_lines, new_line)
    end
  end

  vim.api.nvim_buf_set_lines(bufnr, start_line - 1, end_line, false, new_lines)
end

local function new_todo_item()
  local bufnr = vim.api.nvim_get_current_buf()
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local cur_line = vim.api.nvim_get_current_line()
  local indent = cur_line:match("^(%s*)") or ""
  local bullet = cur_line:match("^%s*([-%*+]%s+)") or "- "
  local new_line = indent .. bullet .. "[ ] "
  vim.api.nvim_buf_set_lines(bufnr, lnum, lnum, false, { new_line })
  vim.api.nvim_win_set_cursor(0, { lnum + 1, #new_line })
  vim.cmd("startinsert!")
end

local binary_exts = {
  pdf = true, png = true, jpg = true, jpeg = true, gif = true, webp = true,
  svg = true, bmp = true, ico = true, mp3 = true, mp4 = true, mkv = true,
  webm = true, wav = true, zip = true, tar = true, gz = true, bz2 = true,
  xz = true, ["7z"] = true, rar = true, docx = true, xlsx = true, pptx = true,
  odt = true, ods = true, odp = true,
}

-- Open file:/local: text links inside the current Neovim session instead of
-- delegating to xdg-open (which otherwise spawns an external editor).
local function handle_vimwiki_link(url)
  if type(url) ~= "string" then
    return 0
  end
  local path = url:match("^file://(.+)$") or url:match("^file:(.+)$") or url:match("^local:(.+)$")
  if not path or path == "" then
    return 0
  end

  path = vim.fn.expand(path)
  if not path:match("^/") then
    local base_dir = vim.fn.expand("%:p:h")
    if base_dir ~= "" then
      path = vim.fs.normalize(base_dir .. "/" .. path)
    end
  else
    path = vim.fs.normalize(path)
  end

  if vim.fn.isdirectory(path) == 1 then
    return 0
  end

  local ext = path:match("%.([^./]+)$")
  if ext and binary_exts[ext:lower()] then
    return 0
  end

  vim.cmd.edit(vim.fn.fnameescape(path))
  return 1
end

return {
  "vimwiki/vimwiki",
  event = {
    "BufReadPre " .. wiki_dir .. "/*.md",
    "BufNewFile " .. wiki_dir .. "/*.md",
  },
  ft = { "vimwiki" },
  cmd = {
    "VimwikiIndex",
    "VimwikiTabIndex",
    "VimwikiUISelect",
    "VimwikiDiaryIndex",
    "VimwikiMakeDiaryNote",
    "VimwikiTabMakeDiaryNote",
    "VimwikiMakeYesterdayDiaryNote",
    "VimwikiMakeTomorrowDiaryNote",
    "VimwikiDiaryGenerateLinks",
  },
  keys = {
    { "<leader>ww", "<Cmd>VimwikiIndex<CR>", desc = "[W]iki index" },
    { "<leader>wt", "<Cmd>VimwikiTabIndex<CR>", desc = "[W]iki index in [T]ab" },
    { "<leader>ws", "<Cmd>VimwikiUISelect<CR>", desc = "[W]iki [S]elect" },
    { "<leader>wi", "<Cmd>VimwikiDiaryIndex<CR>", desc = "[W]iki d[I]ary" },
    { "<leader>w<leader>w", "<Cmd>VimwikiMakeDiaryNote<CR>", desc = "[W]iki new diary note" },
    { "<leader>m", "<Cmd>VimwikiToggleTodo<CR>", mode = "n", silent = true, desc = "Toggle todo [ ] / [x]" },
    { "<leader>m", ":VimwikiToggleTodo<CR>", mode = "v", silent = true, desc = "Toggle todo [ ] / [x] (visual)" },
    { "<leader>wn", "<Cmd>VimwikiNewTodo<CR>", desc = "[W]iki [N]ew todo below" },
    { "<leader>wgp", "<Cmd>VimwikiGitPush<CR>", desc = "[W]iki [G]it [P]ush" },
    { "<leader>wgP", "<Cmd>VimwikiGitPull<CR>", desc = "[W]iki [G]it [P]ull" },
    { "<leader>wgs", "<Cmd>VimwikiGitStatus<CR>", desc = "[W]iki [G]it [S]tatus" },
    { "<leader>wgu", "<Cmd>VimwikiGitUnlock<CR>", desc = "[W]iki [G]it [U]nlock vault" },
    { "<leader>wgl", "<Cmd>VimwikiLazyGit<CR>", desc = "[W]iki [G]it [L]azyGit" },
  },
  init = function()
    vim.g.vimwiki_repo_url = wiki_repo
    vim.g.vimwiki_dir = wiki_dir
    vim.g.vimwiki_list = {
      { path = wiki_dir, syntax = "markdown", ext = ".md" },
    }
    vim.g.vimwiki_global = 0
  end,
  config = function()
    _G.vimwiki_open_file_link = handle_vimwiki_link
    vim.cmd([[
      function! VimwikiLinkHandler(url) abort
        return v:lua.vimwiki_open_file_link(a:url)
      endfunction
    ]])

    vim.api.nvim_create_user_command("VimwikiGitPush", function(o) wiki_git_push(o.args) end, { nargs = "?", desc = "Push VimWiki notes" })
    vim.api.nvim_create_user_command("VimwikiGitPull", wiki_git_pull, { desc = "Pull VimWiki notes" })
    vim.api.nvim_create_user_command("VimwikiGitStatus", wiki_git_status, { desc = "VimWiki git status" })
    vim.api.nvim_create_user_command("VimwikiGitUnlock", wiki_git_unlock, { desc = "Unlock VimWiki git-crypt vault" })
    vim.api.nvim_create_user_command("VimwikiLazyGit", wiki_lazygit, { desc = "Open LazyGit in VimWiki" })
    vim.api.nvim_create_user_command("VimwikiToggleTodo", function(o) toggle_todo_range(o.line1, o.line2) end, { range = true, desc = "Toggle todo checkbox" })
    vim.api.nvim_create_user_command("VimwikiNewTodo", new_todo_item, { desc = "Insert new todo checkbox below" })
  end,
}
