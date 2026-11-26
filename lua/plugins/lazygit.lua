-- =============================================================================
-- lazygit.lua · Originating-instance-aware LazyGit RPC integration
-- =============================================================================

return {
  "kdheepak/lazygit.nvim",
  dependencies = { "nvim-lua/plenary.nvim" },
  cmd = {
    "LazyGit",
    "LazyGitCurrentFile",
    "LazyGitFilter",
    "LazyGitFilterCurrentFile",
    "LazyGitConfig",
  },
  keys = {
    { "<leader>lg", "<Cmd>LazyGit<CR>", desc = "Open [L]azy[G]it UI" },
  },
  init = function()
    -- Ensure this Neovim instance owns a unique RPC socket and expose it so
    -- any LazyGit process spawned from this instance (floating or :terminal)
    -- routes `o` / `e` back to this exact Neovim PID and socket.
    if vim.v.servername == "" then
      pcall(vim.fn.serverstart)
    end
    vim.env.LAZYGIT_ORIGIN_NVIM = vim.v.servername
    vim.env.LAZYGIT_ORIGIN_PID = tostring(vim.fn.getpid())

    local augroup = vim.api.nvim_create_augroup("CoreLazyGitOrigin", { clear = true })
    vim.api.nvim_create_autocmd("WinLeave", {
      group = augroup,
      callback = function()
        local win = vim.api.nvim_get_current_win()
        local cfg = vim.api.nvim_win_get_config(win)
        if cfg.relative == "" and vim.bo.buftype == "" and vim.bo.filetype ~= "NvimTree" then
          _G.__lazygit_origin_win = win
        end
      end,
    })

    ---@param b64_path string Base64-encoded absolute file path
    ---@param line? integer 1-based line number (0 or nil to skip jump)
    function _G.__lazygit_rpc_open(b64_path, line)
      local ok, path = pcall(vim.base64.decode, b64_path)
      if not ok or not path or path == "" then
        return "ERR:invalid_path"
      end

      local function is_usable_editor_win(w)
        if not w or not vim.api.nvim_win_is_valid(w) then
          return false
        end
        local cfg = vim.api.nvim_win_get_config(w)
        if cfg.relative ~= "" then
          return false
        end
        local buf = vim.api.nvim_win_get_buf(w)
        return vim.bo[buf].buftype == "" and vim.bo[buf].filetype ~= "NvimTree"
      end

      local function open_in_origin(preferred_win)
        if is_usable_editor_win(preferred_win) then
          vim.api.nvim_set_current_win(preferred_win)
        elseif not is_usable_editor_win(vim.api.nvim_get_current_win()) then
          local found
          for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
            if is_usable_editor_win(w) then
              found = w
              break
            end
          end
          if found then
            vim.api.nvim_set_current_win(found)
          else
            vim.cmd("tabnew")
          end
        end

        vim.cmd.edit(vim.fn.fnameescape(path))
        if type(line) == "number" and line > 0 then
          pcall(vim.api.nvim_win_set_cursor, 0, { line, 0 })
          vim.cmd("normal! zz")
        end
        return "OK:" .. tostring(vim.fn.getpid()) .. ":" .. tostring(vim.api.nvim_get_current_win())
      end

      -- Inside lazygit.nvim floating terminal: hook on_exit so the float
      -- closes and restores the originating window before editing the target file.
      if vim.bo.filetype == "lazygit" then
        local lg_buf = vim.api.nvim_get_current_buf()
        local chan = vim.bo.channel
        local origin_win = _G.__lazygit_origin_win
        local prev_cb = vim.g.lazygit_on_exit_callback
        vim.g.lazygit_on_exit_callback = function()
          vim.g.lazygit_on_exit_callback = prev_cb
          if type(prev_cb) == "function" then
            pcall(prev_cb)
          end
          vim.schedule(function()
            open_in_origin(origin_win)
          end)
        end
        -- Defer slightly so the LazyGit customCommand/editor subprocess exits
        -- and LazyGit restores its TUI stdin loop before receiving 'q'.
        vim.defer_fn(function()
          if vim.api.nvim_buf_is_valid(lg_buf) and chan and chan > 0 then
            pcall(vim.api.nvim_chan_send, chan, "q")
          end
        end, 80)
        return "DEFERRED:" .. tostring(vim.fn.getpid())
      end

      return open_in_origin(_G.__lazygit_origin_win)
    end
  end,
}
