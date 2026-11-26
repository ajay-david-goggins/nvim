# Neovim Configuration (Neovim 0.13+)

Modular, lazy-loaded Neovim configuration engineered for fast startup, standards-based LSP/DAP/formatting protocols, dynamic project/environment discovery, and zero keybinding collisions.

## Architecture

- `init.lua`: Leader setup (`<Space>` / `\`), Mason/local bin PATH wiring, `lazy.nvim` bootstrap (`rocks.enabled = false`).
- `lua/core/`:
  - `root.lua`: Centralized project-root discovery (`vim.fs.root`), Mason paths (`stdpath("data")`), Python virtualenv/conda detection, and big-file thresholds.
  - `options.lua`: Neovim 0.13 options (`winborder = "rounded"`, Treesitter folding, CRLF EditorConfig preservation).
  - `autocmds.lua`: BigFile protection, safe auto-save (`InsertLeave`, `FocusLost`), git CRLF normalization, yank highlight, external `checktime`.
  - `keymaps.lua`: Collision-free core editor, window, folding, transparency, and formatting keymaps.
  - `diagnostics.lua`: Native inline & session-level diagnostic suppression engine (`:ToggleAnyDiagnostics`).
  - `lsp.lua`: Native `vim.lsp.config` / `vim.lsp.enable` orchestration with executable guards and Neovim 0.13 `vim.diagnostic.jump`.
- `lsp/*.lua`: Per-server `vim.lsp.Config` overrides (`lua_ls`, `ts_ls`, `pyright`, `ruff`, `gopls`, `clangd`, `eslint`, `html`, `cssls`, `tailwindcss`, `angularls`, `emmet_ls`).
- `lua/plugins/*.lua`: Strictly lazy-loaded plugin specs (`blink.cmp`, `conform.nvim`, `nvim-treesitter`, `telescope.nvim`, `nvim-tree.lua`, `gitsigns.nvim`, `vim-fugitive`, `diffview.nvim`, `lazygit.nvim`, `nvim-dap`, `nvim-dap-ui`, `vim-dadbod-ui`, `vimwiki`, `nvim-jupyter` + `molten-nvim`, `nvim-postman`, `which-key.nvim`, `lualine.nvim`).

## Keybinding Namespaces (Collision-Free)

Leader: `<Space>`

| Prefix | Domain | Key Highlights |
| :--- | :--- | :--- |
| `<leader>q*` | Quit | `<leader>qq` quit window, `<leader>qa` quit all |
| `<leader>w*` | Window / Wiki | `<leader>wv` / `wh` splits; `<leader>ww` / `wt` / `ws` / `wi` / `wn` / `wg*` wiki |
| `<leader>z*` | Zoom | `<leader>zi` zoom in, `<leader>zo` equalize |
| `<leader>f*` | Find (cwd/buffer) | `ff`, `fg`, `fc`, `fb`, `fr`, `fs`, `fd`, `f.`, `fO`, `ft`, `fT` |
| `<leader>s*` | Search (project) | `sf`, `sg`, `sw`, `sb`, `ss`, `sd`, `sc`, `st` (todos) |
| `<leader>c*` | Code & LSP | `cf` format (`n`/`v`), `ch`, `cd`, `cD`, `ci`, `cI`, `ct`, `cr`, `cR`, `ca`, `cH`; Go: `cgo/f/t/i`; Java: `cjo/v/c/m` |
| `<leader>d*` | Diagnostics & DAP | Diagnostics: `do/p/n/Q/A/i/I/C/a/v/B/g`; DAP: `db/c/r/l/q/x/u/e/E/w/S/f/R/C`, `dso/i/O`, `dt/T` |
| `<leader>B*` | Database (`dadbod`) | Global: `Bu`, `Bc`, `Bf`, `Br`, `Bq`; SQL buffers: `Be`, `Bs`, `Bp` |
| `<leader>g*` / `h*` | Git & Diffview | `gB`, `gib`, `gdi`, `gdl`, `gds`, `gdo`, `gdc`, `gfl`, `ghl`, `gci`, `gS`, `gaa`, `gac`, `gaP`, `gcm`, `gp`, `gP`, `glg`, `gbl`, `gcb`, `gco`, `gmb`, `gsf`, `grc`, `grs`; Hunks: `]h`/`[h`, `hp/s/u/r/R/S` |
| `<leader>lg` | LazyGit | Open LazyGit (`o` / `e` opens files in active Neovim or standalone fallback) |
| `<leader>j*` | Jupyter / Molten | `jc`, `jn`, `jl`, `jr`, `ji`, `jo`, `jh`, `jd`, `ja`, `jb`, `jt`, `jk`, `]j`, `[j` |
| `<leader>p*` | Postman | `pr`, `pc`, `pe`, `pE`, `pm`, `pw`, `ph`, `pv`, `px`, `p?` |
| `<leader>t*` | Toggles | `tb` transparency, `tc` sticky context, `tt` split terminal |

## Rollback

A pre-rewrite snapshot tag and system backups were created before modifying files:
- Repo snapshot: `git checkout backup/pre-rewrite-20261126`
- System backups (`~/.bashrc`, LazyGit config, legacy pack dir): `~/.local/state/nvim-rewrite-backup/`
