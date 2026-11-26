return {
  "nvim-telescope/telescope.nvim",
  version = false,
  cmd = "Telescope",
  dependencies = {
    "nvim-lua/plenary.nvim",
    { "nvim-telescope/telescope-fzf-native.nvim", build = "make" },
    "nvim-telescope/telescope-ui-select.nvim",
  },
  keys = {
    -- Local (cwd / current buffer)
    {
      "<leader>ff",
      function()
        require("telescope.builtin").find_files({ hidden = true })
      end,
      desc = "[F]ind [F]iles (cwd)",
    },
    {
      "<leader>fg",
      function()
        require("telescope.builtin").live_grep({ cwd = vim.fn.getcwd() })
      end,
      desc = "[F]ind [G]rep (cwd)",
    },
    {
      "<leader>fc",
      function()
        local buf_dir = vim.fn.expand("%:p:h")
        require("telescope.builtin").find_files({ hidden = true, cwd = buf_dir, prompt_title = "Files in " .. buf_dir })
      end,
      desc = "[F]ind in [C]urrent buffer dir",
    },
    { "<leader>fb", function() require("telescope.builtin").buffers() end, desc = "[F]ind [B]uffers" },
    { "<leader>fr", function() require("telescope.builtin").resume() end, desc = "[F]inder [R]esume" },
    { "<leader>fs", function() require("telescope.builtin").lsp_document_symbols() end, desc = "[F]ind [S]ymbols (buffer)" },
    { "<leader>fd", function() require("telescope.builtin").diagnostics({ bufnr = 0 }) end, desc = "[F]ind [D]iagnostics (buffer)" },
    {
      "<leader>f.",
      function()
        require("telescope.builtin").oldfiles({
          cwd = require("core.root").project_root(),
          prompt_title = "Recent Files (Project)",
        })
      end,
      desc = "[F]ind Recent [.]files (project)",
    },
    { "<leader>fO", function() require("telescope.builtin").oldfiles() end, desc = "[F]ind [O]ldfiles (all projects)" },
    {
      "<leader>ft",
      function()
        vim.ui.input({ prompt = "File type (extension, e.g. lua/go/tsx): " }, function(ext)
          if not ext or ext == "" then
            return
          end
          ext = ext:gsub("^%.", "")
          require("telescope.builtin").find_files({
            cwd = require("core.root").project_root(),
            hidden = true,
            find_command = { "rg", "--files", "--hidden", "--glob", "!**/.git/*", "--glob", "*." .. ext },
            prompt_title = "Find *." .. ext .. " files",
          })
        end)
      end,
      desc = "[F]ind by file [T]ype",
    },
    {
      "<leader>fT",
      function()
        vim.ui.input({ prompt = "Grep in file type (extension, e.g. lua/go/tsx): " }, function(ext)
          if not ext or ext == "" then
            return
          end
          ext = ext:gsub("^%.", "")
          require("telescope.builtin").live_grep({
            cwd = require("core.root").project_root(),
            type_filter = ext,
            prompt_title = "Grep *." .. ext .. " files",
          })
        end)
      end,
      desc = "[F]ind grep by file [T]ype",
    },

    -- Global / Project Root Search (<leader>s)
    {
      "<leader>sf",
      function()
        local root = require("core.root").project_root()
        local builtin = require("telescope.builtin")
        if vim.fn.isdirectory(root .. "/.git") == 1 then
          builtin.git_files({ cwd = root, show_untracked = true })
        else
          builtin.find_files({ cwd = root, hidden = true })
        end
      end,
      desc = "[S]earch [F]iles (project root)",
    },
    {
      "<leader>sg",
      function()
        require("telescope.builtin").live_grep({ cwd = require("core.root").project_root() })
      end,
      desc = "[S]earch [G]rep (project root)",
    },
    {
      "<leader>sw",
      function()
        require("telescope.builtin").grep_string({ cwd = require("core.root").project_root() })
      end,
      desc = "[S]earch [W]ord under cursor (project)",
    },
    { "<leader>sb", function() require("telescope.builtin").buffers() end, desc = "[S]earch [B]uffers" },
    {
      "<leader>ss",
      function()
        require("telescope.builtin").lsp_workspace_symbols({ cwd = require("core.root").project_root() })
      end,
      desc = "[S]earch [S]ymbols (workspace)",
    },
    { "<leader>sd", function() require("telescope.builtin").diagnostics({}) end, desc = "[S]earch [D]iagnostics (workspace)" },
    {
      "<leader>sc",
      function()
        require("telescope.builtin").git_commits({ cwd = require("core.root").project_root() })
      end,
      desc = "[S]earch [C]ommits (project root)",
    },
  },
  config = function()
    local telescope = require("telescope")
    local actions = require("telescope.actions")

    telescope.setup({
      defaults = {
        vimgrep_arguments = {
          "rg",
          "--color=never",
          "--no-heading",
          "--with-filename",
          "--line-number",
          "--column",
          "--smart-case",
          "--hidden",
          "--glob",
          "!**/.git/*",
        },
        prompt_prefix = "🔍 ",
        selection_caret = "👉 ",
        sorting_strategy = "ascending",
        wrap_results = true,
        layout_config = {
          horizontal = {
            prompt_position = "top",
            preview_width = 0.45,
          },
        },
        mappings = {
          i = {
            ["<C-j>"] = actions.move_selection_next,
            ["<C-k>"] = actions.move_selection_previous,
            ["<C-l>"] = actions.select_default,
            ["<C-q>"] = actions.send_to_qflist + actions.open_qflist,
          },
        },
      },
      extensions = {
        fzf = {
          fuzzy = true,
          override_generic_sorter = true,
          override_file_sorter = true,
          case_mode = "smart_case",
        },
        ["ui-select"] = {
          require("telescope.themes").get_dropdown({}),
        },
      },
    })

    pcall(telescope.load_extension, "fzf")
    pcall(telescope.load_extension, "ui-select")
  end,
}
