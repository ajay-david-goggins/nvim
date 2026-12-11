-- =============================================================================
-- git.lua · gitsigns.nvim + vim-fugitive + diffview.nvim
-- Zero keymap/prefix collisions across all Git tools and language-local maps.
-- =============================================================================

local function get_commit_hash_at_line()
  local file = vim.api.nvim_buf_get_name(0)
  local line = vim.fn.line(".")
  if file == "" or vim.bo.buftype ~= "" then
    return nil
  end
  local res = vim.system({ "git", "blame", "-L", line .. "," .. line, "--porcelain", "--", file }, { text = true }):wait()
  if res.code ~= 0 or not res.stdout then
    return nil
  end
  local hash = res.stdout:match("^(%x+)")
  if not hash or hash:match("^0+$") then
    return nil
  end
  return hash
end

return {
  {
    "lewis6991/gitsigns.nvim",
    event = { "BufReadPre", "BufNewFile" },
    config = function()
      -- Transparent smudge hook for git-crypt encrypted repositories
      local ok_repo, git_repo = pcall(require, "gitsigns.git.repo")
      if ok_repo and git_repo and git_repo.get_show_text then
        local orig_get_show_text = git_repo.get_show_text
        git_repo.get_show_text = function(self, object, encoding)
          local stdout, stderr = orig_get_show_text(self, object, encoding)
          if stdout and stdout[1] and stdout[1]:find("GITCRYPT") and vim.fn.executable("git-crypt") == 1 then
            local raw = table.concat(stdout, "\n")
            local res = vim.system({ "git-crypt", "smudge" }, { stdin = raw, cwd = self.toplevel }):wait()
            if res.code == 0 and res.stdout then
              stdout = vim.split(res.stdout, "\n", { plain = true })
              if #stdout > 0 and stdout[#stdout] == "" then
                stdout[#stdout] = nil
              end
            end
          end
          return stdout, stderr
        end
      end

      require("gitsigns").setup({
        signs = {
          add = { text = "+" },
          change = { text = "~" },
          delete = { text = "-" },
          topdelete = { text = "^" },
          changedelete = { text = "/" },
          untracked = { text = "$" },
        },
        max_file_length = 20000,
        signcolumn = true,
        word_diff = false,
        current_line_blame = true,
        current_line_blame_opts = {
          virt_text = true,
          virt_text_pos = "eol",
          delay = 300,
          ignore_whitespace = true,
        },
        current_line_blame_formatter = "<abbrev_sha> · <author> · <author_time:%d %b %Y> · <summary>",
        diff_opts = {
          algorithm = "myers",
          internal = true,
          indent_heuristic = true,
          ignore_whitespace_change_at_eol = true,
        },
        on_attach = function(bufnr)
          if require("core.root").is_bigfile(bufnr) then
            return false
          end

          local gs = package.loaded.gitsigns
          local map = function(mode, lhs, rhs, desc)
            vim.keymap.set(mode, lhs, rhs, { buffer = bufnr, desc = desc, silent = true })
          end

          map("n", "]h", gs.next_hunk, "[G]it Next [H]unk")
          map("n", "[h", gs.prev_hunk, "[G]it Prev [H]unk")
          map("n", "<leader>hp", gs.preview_hunk, "[H]unk [P]review")
          map("n", "<leader>hs", gs.stage_hunk, "[H]unk [S]tage")
          map("v", "<leader>hs", function()
            gs.stage_hunk({ vim.fn.line("."), vim.fn.line("v") })
          end, "[H]unk [S]tage (visual)")
          map("n", "<leader>hu", gs.undo_stage_hunk, "[H]unk [U]ndo stage")
          map("n", "<leader>hr", gs.reset_hunk, "[H]unk [R]eset")
          map("n", "<leader>hR", gs.reset_buffer, "[H]unk [R]eset buffer")
          map("n", "<leader>hS", gs.stage_buffer, "[H]unk [S]tage buffer")

          map("n", "<leader>gB", function()
            gs.blame_line({ full = true })
          end, "[G]it [B]lame line popup")
          map("n", "<leader>gib", gs.toggle_current_line_blame, "[G]it [I]nline [B]lame toggle")
          map("n", "<leader>gdi", gs.diffthis, "[G]it [D]iff [I]ndex")
          map("n", "<leader>gdl", function()
            gs.diffthis("~")
          end, "[G]it [D]iff [L]ast commit")

          map("n", "<leader>gyc", function()
            local hash = get_commit_hash_at_line()
            if not hash then
              vim.notify("No commit for this line (uncommitted or new line)", vim.log.levels.WARN)
              return
            end
            vim.fn.setreg("+", hash)
            vim.notify("Copied commit " .. hash:sub(1, 8) .. " to clipboard", vim.log.levels.INFO)
          end, "[G]it [Y]ank [C]ommit hash")
        end,
      })
    end,
  },

  {
    "tpope/vim-fugitive",
    cmd = { "Git", "G", "Gdiffsplit", "Gvdiffsplit", "Gedit" },
    keys = {
      { "<leader>gS", "<Cmd>Git<CR>", desc = "[G]it [S]tatus" },
      { "<leader>gds", "<Cmd>Gvdiffsplit<CR>", desc = "[G]it [D]iff [S]plit" },
      { "<leader>gaa", "<Cmd>Git add .<CR>", desc = "[G]it [A]dd [A]ll" },
      { "<leader>gac", "<Cmd>Git add %<CR>", desc = "[G]it [A]dd [C]urrent" },
      { "<leader>gcm", "<Cmd>Git commit<CR>", desc = "[G]it [C]o[M]mit" },
      { "<leader>gp", "<Cmd>Git push<CR>", desc = "[G]it [P]ush" },
      { "<leader>gP", "<Cmd>Git pull<CR>", desc = "[G]it [P]ull" },
      {
        "<leader>gaP",
        function()
          local branch_res = vim.system({ "git", "rev-parse", "--abbrev-ref", "HEAD" }, { text = true }):wait()
          local branch = vim.trim(branch_res.stdout or "main")
          local msg = branch .. " - published"
          vim.cmd("Git add .")
          vim.cmd("Git commit -m " .. vim.fn.shellescape(msg))
          vim.cmd("Git push -u origin HEAD")
          vim.notify("Pushed: " .. msg, vim.log.levels.INFO)
        end,
        desc = "[G]it [A]dd+Commit+[P]ush (auto)",
      },
      { "<leader>gbl", "<Cmd>Git blame<CR>", desc = "[G]it [B]lame file" },
      { "<leader>gcb", ":Git checkout -b ", desc = "[G]it [C]reate [B]ranch" },
      { "<leader>gco", ":Git checkout ", desc = "[G]it [C]heck[O]ut" },
      { "<leader>gmb", ":Git merge ", desc = "[G]it [M]erge [B]ranch" },
      { "<leader>gsf", "<Cmd>Git pull upstream main --rebase<CR>", desc = "[G]it [S]ync [F]ork" },
      {
        "<leader>grc",
        function()
          vim.ui.input({ prompt = "Revert commit hash: " }, function(hash)
            if hash and hash ~= "" then
              vim.cmd("Git revert " .. hash)
            end
          end)
        end,
        desc = "[G]it [R]evert [C]ommit",
      },
      {
        "<leader>grs",
        function()
          vim.ui.input({ prompt = "Reset to hash: " }, function(hash)
            if not hash or hash == "" then
              return
            end
            vim.ui.select({ "soft", "mixed", "hard" }, { prompt = "Reset mode:" }, function(mode)
              if mode then
                vim.cmd("Git reset --" .. mode .. " " .. hash)
              end
            end)
          end)
        end,
        desc = "[G]it [R]e[S]et to commit",
      },
    },
    config = function()
      vim.api.nvim_create_autocmd("FileType", {
        group = vim.api.nvim_create_augroup("CoreFugitiveUI", { clear = true }),
        pattern = { "fugitive", "git" },
        callback = function()
          vim.opt_local.wrap = false
          vim.opt_local.linebreak = false
        end,
      })
    end,
  },

  {
    "sindrets/diffview.nvim",
    dependencies = { "nvim-lua/plenary.nvim", "nvim-tree/nvim-web-devicons" },
    cmd = {
      "DiffviewOpen",
      "DiffviewClose",
      "DiffviewToggleFiles",
      "DiffviewFocusFiles",
      "DiffviewFileHistory",
      "DiffviewRefresh",
    },
    keys = {
      { "<leader>gdo", "<Cmd>DiffviewOpen<CR>", desc = "[G]it [D]iffview [O]pen" },
      { "<leader>gdc", "<Cmd>DiffviewClose<CR>", desc = "[G]it [D]iffview [C]lose" },
      {
        "<leader>gfl",
        function()
          local file = vim.api.nvim_buf_get_name(0)
          if file == "" or vim.bo.buftype ~= "" then
            vim.notify("No file in current buffer", vim.log.levels.WARN)
            return
          end
          vim.cmd("DiffviewFileHistory %")
        end,
        desc = "[G]it [F]ile [L]og (history & diff in new tab)",
      },
      { "<leader>glg", "<Cmd>DiffviewFileHistory<CR>", desc = "[G]it [L]o[G] (repo history in new tab)" },
      { "<leader>ghl", "<Cmd>DiffviewFileHistory<CR>", desc = "[G]it [H]istory [L]og (repo history in new tab)" },
      {
        "<leader>gci",
        function()
          local line_hash = get_commit_hash_at_line()
          local prompt_text = (line_hash and line_hash ~= "")
              and string.format("Inspect commit hash [%s]: ", line_hash:sub(1, 8))
            or "Inspect commit hash (default HEAD): "
          vim.ui.input({ prompt = prompt_text }, function(hash)
            if hash == nil then
              return
            end
            if hash == "" then
              hash = (line_hash and line_hash ~= "") and line_hash or "HEAD"
            end
            vim.cmd(string.format("DiffviewOpen %s^!", hash))
          end)
        end,
        desc = "[G]it [C]ommit [I]nspect",
      },
    },
    config = function()
      local actions = require("diffview.actions")
      require("diffview").setup({
        diff_opts = { mode = "stage" },
        enhanced_diff_hl = true,
        use_icons = true,
        icons = { folder_closed = "", folder_open = "" },
        signs = { fold_closed = "", fold_open = "", done = "✓" },
        view = {
          default = { layout = "diff2_horizontal", winbar_info = true },
          merge_tool = { layout = "diff3_horizontal", disable_diagnostics = true, winbar_info = true },
          file_history = { layout = "diff2_horizontal", winbar_info = true },
        },
        file_panel = {
          listing_style = "tree",
          tree_options = { flatten_dirs = true, folder_statuses = "only_folded" },
          win_config = { position = "left", width = 40 },
        },
        file_history_panel = {
          log_options = {
            git = {
              single_file = { diff_merges = "first-parent", follow = true },
              multi_file = { diff_merges = "first-parent" },
            },
          },
          win_config = { position = "bottom", height = 16 },
        },
        commit_log_panel = {
          win_config = {},
        },
        hooks = {
          diff_buf_read = function(bufnr)
            vim.keymap.set("n", "<leader>qq", "<Cmd>DiffviewClose<CR>", { buffer = bufnr, silent = true, desc = "Close Diffview" })
            vim.keymap.set("n", "q", "<Cmd>DiffviewClose<CR>", { buffer = bufnr, silent = true, desc = "Close Diffview" })
          end,
        },
        keymaps = {
          disable_defaults = false,
          view = {
            { "n", "q", "<Cmd>DiffviewClose<CR>", { desc = "Close Diffview" } },
            { "n", "<leader>qq", "<Cmd>DiffviewClose<CR>", { desc = "Close Diffview" } },
            { "n", "<tab>", actions.select_next_entry, { desc = "Open next file diff" } },
            { "n", "<s-tab>", actions.select_prev_entry, { desc = "Open previous file diff" } },
            { "n", "gf", actions.goto_file_edit, { desc = "Jump to file in previous window" } },
            { "n", "L", actions.open_commit_log, { desc = "Show commit details (author, email, date, msg)" } },
          },
          file_panel = {
            { "n", "q", "<Cmd>DiffviewClose<CR>", { desc = "Close Diffview" } },
            { "n", "<leader>qq", "<Cmd>DiffviewClose<CR>", { desc = "Close Diffview" } },
            { "n", "j", actions.next_entry, { desc = "Next file" } },
            { "n", "k", actions.prev_entry, { desc = "Previous file" } },
            { "n", "<cr>", actions.select_entry, { desc = "Open diff for file" } },
            { "n", "o", actions.select_entry, { desc = "Open diff for file" } },
            { "n", "R", actions.refresh_files, { desc = "Refresh files" } },
            { "n", "<tab>", actions.select_next_entry, { desc = "Next file diff" } },
            { "n", "<s-tab>", actions.select_prev_entry, { desc = "Previous file diff" } },
            { "n", "gf", actions.goto_file_edit, { desc = "Open file in editor" } },
          },
          file_history_panel = {
            { "n", "q", "<Cmd>DiffviewClose<CR>", { desc = "Close Diffview" } },
            { "n", "<leader>qq", "<Cmd>DiffviewClose<CR>", { desc = "Close Diffview" } },
            { "n", "j", actions.next_entry, { desc = "Next commit / file" } },
            { "n", "k", actions.prev_entry, { desc = "Previous commit / file" } },
            { "n", "<cr>", actions.select_entry, { desc = "Open side-by-side diff" } },
            { "n", "o", actions.select_entry, { desc = "Open side-by-side diff" } },
            { "n", "<space>", actions.toggle_fold, { desc = "Toggle commit files" } },
            { "n", "za", actions.toggle_fold, { desc = "Toggle commit files" } },
            { "n", "zo", actions.open_fold, { desc = "Expand commit files" } },
            { "n", "zc", actions.close_fold, { desc = "Collapse commit files" } },
            { "n", "zR", actions.open_all_folds, { desc = "Expand all folds" } },
            { "n", "zM", actions.close_all_folds, { desc = "Collapse all folds" } },
            { "n", "y", actions.copy_hash, { desc = "Copy commit hash" } },
            { "n", "L", actions.open_commit_log, { desc = "Show full commit details (author, email, date, msg)" } },
            { "n", "c", actions.open_commit_log, { desc = "Show full commit details (author, email, date, msg)" } },
            { "n", "O", actions.open_in_diffview, { desc = "Open all affected files" } },
            { "n", "<C-d>", actions.open_in_diffview, { desc = "Open all affected files" } },
            { "n", "gf", actions.goto_file_edit, { desc = "Open file in editor" } },
            { "n", "g!", actions.options, { desc = "Open options panel" } },
          },
        },
      })
    end,
  },
}
