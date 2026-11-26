# Final Acceptance Report — Neovim 0.13 Rewrite & Tooling Integration

- **Branch:** `arch_linux/iteration_01`
- **Neovim:** `NVIM v0.13.0-dev-67+g164dfa1d5f` (`LuaJIT 2.1.1774896198`)
- **LazyGit:** `v0.64.1`
- **Rollback Snapshot:** Git tag `backup/pre-rewrite-20261126` (`e226f3f`) + `~/.local/state/nvim-rewrite-backup/`

---

## 1. Completed Integration Tests

1. **Multi-Instance Originating-Aware LazyGit RPC Integration (PTY)**
   - Launched 3 simultaneous PTY Neovim instances (`A`, `B`, `C`) with independent `--listen` sockets and PIDs, including a split window in `B` (`win=1001`) and a filename containing spaces (`file beta with spaces.lua`).
   - Invoked `:LazyGit` in all 3 simultaneously, pressed `o` in `A` and `B`, and `e` in `C`.
   - Verified each file opened **only** in its originating Neovim PID, socket, and window, with zero extra `nvim` processes spawned (`count=3`).
   - Verified `--line 2` jump with space-containing paths and fail-closed rejection (`exit 1`) on nonexistent sockets and mismatched PIDs.
2. **Go Development (`gopls` + `conform.nvim` + `nvim-dap-go`)**
   - Real Go module project (`/tmp/nvim_go_test` with `go.mod`, `main.go`, `helper/helper.go`).
   - Verified `gopls` attachment, compiler/unused diagnostics, completion (`Greet`), go-to-definition (`helper/helper.go`), references (`2`), `source.organizeImports` code action (`1`), formatting fallback to `gopls` (`goimports`/`gofumpt` absent), Go buffer keymaps (`<leader>cgo/f/t/i`, `<leader>dt/T`), and non-crashing missing-tool notices for `gomodifytags`/`impl`.
3. **Java Development (`jdtls` + Maven + `conform.nvim`)**
   - Real Maven project (`/tmp/nvim_java_test` with `pom.xml`, `Main.java`, `Helper.java`).
   - Verified `jdtls` initialization, dynamic project root (`/tmp/nvim_java_test`) and workspace data path (`~/.local/share/nvim/jdtls/workspace/<project>`), diagnostics, completion (`greet`, `class`), go-to-definition (`Helper.java`), formatting via `jdtls` fallback, and Java keymaps (`<leader>cjo/v/c/m`, `<leader>dt/T`).
4. **Python & Jupyter / Fallback REPL (`pyright` + `ruff` + `conform.nvim` + `nvim-jupyter`)**
   - Verified `pyright` + `ruff` dual attachment, 4 diagnostics (`F841`, `reportUnusedImport`, `reportUnusedVariable`), and `conform` (`ruff_organize_imports`, `ruff_format`).
   - Verified `nvim-jupyter` lazy-loading (`false` before `.ipynb`, `true` on `BufReadCmd *.ipynb`), two-way `jupytext` buffer sync, and multi-line fallback `python3` REPL execution (`x = 40 + 2` / `print('ANS:', x)` -> `ANS: 42`).
5. **Repository & Health Checks**
   - Verified `loadfile()` syntax across all Lua files, `0` `vim.deprecate` calls across all 23 loaded plugins, `:checkhealth lazy which-key`, and keybinding collision audits across `global`, `sql`, `go`, `java`, and `python` buffers.

---

## 2. Actual Test Commands and Observed Results

| Area | Command / Mechanism | Observed Result |
| :--- | :--- | :--- |
| **Lua Syntax** | `nvim --headless -c 'lua for _, f in ipairs(vim.fn.globpath(vim.fn.stdpath("config"), "**/*.lua", false, true)) do assert(loadfile(f)) end' +qa` | Passed (`LUA_SYNTAX_OK`) |
| **Deprecations** | `nvim --headless` hooking `vim.deprecate` while loading 23 plugins | `DEPRECATION_COUNT: 0` |
| **Lazy & Which-Key Health** | `nvim --headless -c 'checkhealth lazy which-key'` | `luarocks disabled` OK; `which-key`: 0 issues, 0 overlaps, 0 duplicates (only informational warnings for existing empty `site/pack/core` and optional `mini.icons`) |
| **Go Integration** | `nvim --headless` opening `main.go` (`gopls` + `conform` + `nvim-dap-go`) | `GO_LSP_CLIENTS: gopls`, `GO_DIAG_COUNT: 2`, `GO_COMPLETION_COUNT: 1 (Greet)`, `GO_DEFINITION_URI: .../helper.go`, `GO_REFERENCES_COUNT: 2`, `GO_ORGANIZE_IMPORTS_ACTIONS: 1`, `GO_FORMAT_OK: true`, graceful missing notices for `impl`/`gomodifytags` |
| **Java Integration** | `nvim --headless` opening Maven `Main.java` (`jdtls` + `conform`) | `JAVA_LSP_CLIENTS: jdtls`, `JAVA_ROOT_DIR: /tmp/nvim_java_test`, `JAVA_WORKSPACE_DATA: ~/.local/share/nvim/jdtls/workspace/nvim_java_test`, `JAVA_DIAG_COUNT: 2`, `JAVA_COMPLETION_COUNT: 2`, `JAVA_DEFINITION_URI: .../Helper.java`, `JAVA_FORMAT_OK: true` |
| **Python + Jupyter** | `nvim --headless` opening `app.py` and `demo.ipynb` | `PY_LSP_CLIENTS: pyright,ruff`, `PY_DIAG_COUNT: 4`, `PY_FORMAT_OK: true`; `demo.ipynb` lazy-loaded `nvim-jupyter`, synced via `jupytext`, `NB_RUN_OK: true`, REPL printed `ANS: 42` |
| **LazyGit 3-Instance PTY** | 3 PTY `nvim --listen` instances (`A`, `B`, `C`) running `:LazyGit` + `o`/`e` | `VERIFY A/B/C`: `pid_ok=True`, `sock_ok=True`, `win_ok=True`, `file_ok=True` (including `file beta with spaces.lua` from split `win=1001`), `LINE_JUMP_B: line=2`, `FAIL_CLOSED_BAD_SOCK: rc=1`, `FAIL_CLOSED_PID_MISMATCH: rc=1`, `ALIVE_NVIM_PIDS count=3` |
| **System Editor (`bash -ic`)** | `which nvim`, `type vim vi`, env vars, `git config --global core.editor` | `/usr/bin/nvim`, `vim`/`vi` aliased to `nvim`, `EDITOR/VISUAL/GIT_EDITOR/SUDO_EDITOR=nvim`, `git core.editor=nvim` |

---

## 3. Issues Discovered During Testing & Fixes Applied

1. **Subdirectory `plugins.lang` not imported by `lazy.nvim`**
   - *Cause:* `lazy.setup("plugins", ...)` only imports top-level `lua/plugins/*.lua`, skipping `lua/plugins/lang/{go,java}.lua` (`nvim-dap-go` and `nvim-jdtls` were never registered).
   - *Fix:* Updated `init.lua` to `{ { import = "plugins" }, { import = "plugins.lang" } }`.
2. **Jupyter `<leader>jr` duplicate keymap in Visual mode**
   - *Cause:* `mode = { "v", "x" }` created both `v` and `x` entries visible together in `nvim_get_keymap("v")`.
   - *Fix:* Changed `<leader>jr` in `lua/plugins/jupyter.lua` to `mode = "x"`.
3. **LazyGit `customCommands` / `nvim-open.sh` PTY timing & `~/` expansion**
   - *Cause:* `~/` inside quotes in `config.yml` was not expanded reliably, and sending `"q"` via `vim.schedule` fired before LazyGit restored its TUI stdin loop after `output: terminal` exited. Additionally, `nvim --server` without `--headless` emitted TUI/DSR probes.
   - *Fix:* Used `$HOME/.config/lazygit/nvim-open.sh` with `promptToReturnFromSubprocess: false`, `--headless --server` on all RPC calls, base64 path transport, and `vim.defer_fn(..., 80)` in `lua/plugins/lazygit.lua` before sending `"q"` to `vim.bo.channel`.
4. **Java `jdtls` noisy `vscode.java.resolveMainClass` error on attach**
   - *Cause:* `nvim-jdtls` called `setup_dap_main_class_configs()` synchronously during `on_attach` even when `java-debug-adapter` bundles were absent and before `jdtls` finished initialization.
   - *Fix:* Guarded `setup_dap` / `setup_dap_main_class_configs` in `lua/plugins/lang/java.lua` behind `#bundles > 0` and deferred `setup_dap_main_class_configs` until after attach.
5. **Molten false-positive detection (`E117: Unknown function: MoltenRunningKernels`) & Python3 REPL multi-line paste**
   - *Cause:* `lua/jupyter/runner.lua` checked `vim.fn.exists(":MoltenInit") == 2`, which matched `lazy.nvim`'s placeholder command even when `molten-nvim` remote Python plugin (`pynvim` / `rplugin.vim`) was absent. Also, plain `python3` REPL rejected multi-line bracketed paste (`SyntaxError`).
   - *Fix:* Updated `has_molten()` to check `vim.fn.exists("*MoltenRunningKernels") == 1` (loading `molten-nvim` first), and updated `send_to_repl()` to use bracketed paste only for IPython and newline-delimited dispatch with a 200ms spawn settle delay for plain `python3`.

---

## 4. Remaining Unverified Areas (`NOT VERIFIED`)

1. **Molten Inline Kernel Execution (`molten-nvim` + `ipykernel`):** **NOT VERIFIED.**
   - *Reason:* `pynvim`, `jupyter_client`, and `ipykernel` are not installed in the active Python environment, and `~/.local/share/nvim/rplugin.vim` contains no Python remote-plugin entries.
   - *Manual Verification Instructions:*
     1. Install `pynvim`, `jupyter_client`, and `ipykernel` in your Neovim Python host/venv (e.g., `pip install pynvim jupyter_client ipykernel`).
     2. Run `nvim -c "UpdateRemotePlugins" +qa`.
     3. Open a `.ipynb` or `# %%` Python file, run `:JupyterInitKernel` (`<leader>ji`), and execute a cell with `<leader>jc`.
2. **Java DAP Runtime Debugging (`java-debug-adapter` / `java-test`):** **NOT VERIFIED.**
   - *Reason:* Mason packages `java-debug-adapter` and `java-test` are not currently installed in `~/.local/share/nvim/mason/packages/`.
   - *Manual Verification Instructions:* Run `:MasonInstall java-debug-adapter java-test`, open a Maven/Gradle Java project, set a breakpoint (`<leader>db`), and launch `<leader>dc` or `<leader>dt`.
3. **Interactive Visual Rendering in Alacritty / `st` / `dwm` & Standalone LazyGit TUI Session:** **NOT VERIFIED visually.**
   - All LazyGit `o`/`e` RPC behavior was verified via real PTY automation (`nvim --listen` + `lazygit`), while human visual inspection of colors, borders, transparency toggle (`<leader>tb`), and interactive terminal scrolling in `st` remains manual.
4. **Go `dlv` / `gomodifytags` / `impl` Live Runtime Execution & `nvim-postman` Live HTTP Requests:** **NOT VERIFIED** end-to-end against live debug targets or HTTP endpoints (`dlv` binary is present; `gomodifytags`, `impl`, `goimports`, `gofumpt` are not installed).

---

## 5. Final Startup Performance Comparison

Measured under identical conditions (`nvim --headless --startuptime ... +qa`, 7 consecutive runs each, comparing detached `git worktree` at `backup/pre-rewrite-20261126` vs current working config, sharing the same `~/.local/share/nvim/lazy` plugins):

| Metric | Original (`backup/pre-rewrite-20261126`) | Rewritten Config | Improvement |
| :--- | :---: | :---: | :---: |
| **Runs (ms)** | `91.22, 94.00, 69.48, 69.04, 71.06, 61.41, 59.42` | `19.02, 16.73, 19.22, 15.28, 18.44, 15.25, 18.27` | — |
| **Minimum** | `59.42 ms` | `15.25 ms` | **-74.3%** |
| **Median** | **`69.47 ms`** | **`18.27 ms`** | **3.80x faster (-73.7%)** |
| **Maximum** | `94.00 ms` | `19.22 ms` | **-79.6%** |
| **Eager Startup Plugins** | `24` | `3` | **-87.5%** |

### On-Demand Plugin Load Times (`require("lazy").load`)

| Plugin | Load Time | Plugin | Load Time |
| :--- | :---: | :--- | :---: |
| `lazygit.nvim` | `0.42 ms` | `lualine.nvim` | `5.14 ms` |
| `conform.nvim` | `0.89 ms` | `blink.cmp` | `7.10 ms` |
| `which-key.nvim` | `0.91 ms` | `nvim-jdtls` | `7.31 ms` |
| `nvim-jupyter` | `0.93 ms` | `nvim-lspconfig` | `7.72 ms` |
| `nvim-postman` | `1.04 ms` | `nvim-dap-ui` | `9.16 ms` |
| `vim-dadbod-ui` | `1.17 ms` | `vimwiki` | `12.75 ms` |
| `gitsigns.nvim` | `1.87 ms` | `telescope.nvim` | `12.87 ms` |
| `nvim-dap-go` | `1.91 ms` | `nvim-dap` | `22.63 ms` |
| `nvim-tree.lua` | `2.32 ms` | | |
| `nvim-treesitter` | `4.38 ms` | | |

---

## 6. Plugin Loading Audit

- **Loaded eagerly at startup (3):** `lazy.nvim`, `dracula.nvim`, `transparent.nvim`.
- **Lazy-loaded on events/commands/keys/filetypes:**
  - `BufReadPre`/`BufNewFile`: `nvim-lspconfig`, `gitsigns.nvim`.
  - `BufReadPost`/`BufNewFile`: `nvim-treesitter`, `nvim-treesitter-context`, `todo-comments.nvim`.
  - `InsertEnter`/`CmdlineEnter`: `blink.cmp`, `nvim-autopairs`.
  - `VeryLazy`: `which-key.nvim`, `lualine.nvim`.
  - `cmd`/`keys`/`ft`/`BufReadCmd`: `mason*`, `conform.nvim`, `telescope.nvim`, `nvim-tree.lua`, `Comment.nvim`, `nvim-hlslens`, `vim-fugitive`, `diffview.nvim`, `lazygit.nvim`, `nvim-dap*`, `vim-dadbod*`, `nvim-jupyter`, `molten-nvim`, `nvim-postman`, `vimwiki`, `nvim-dap-go`, `nvim-jdtls`.

---

## 7. Keybinding Audit

- Audited all `<leader>` mappings across `global`, `sql`, `go`, `java`, and `python` buffers in Normal (`n`) and Visual (`v`) modes: **0 exact duplicates** and **0 prefix collisions** (`KEYMAP AUDIT COMPLETE`).
- `which-key` healthcheck confirmed: `No issues reported`, `No overlapping keymaps found`, `No duplicate mappings found`.
- All mappings in `lua/core/keymaps.lua`, `lua/core/lsp.lua`, and `lua/plugins/*.lua` carry explicit `desc` strings aligned with `lua/plugins/whichkey.lua` and `README.md`.

---

## 8. System Editor and LazyGit Verification

- `bash -ic` confirmed: `which nvim` -> `/usr/bin/nvim`, `vim` -> `alias vim='nvim'`, `vi` -> `alias vi='nvim'`, `EDITOR=nvim`, `VISUAL=nvim`, `GIT_EDITOR=nvim`, `SUDO_EDITOR=nvim`, `git config --global core.editor` -> `nvim`.
- `~/.config/environment.d/10-editor.conf` exports `EDITOR`, `VISUAL`, `GIT_EDITOR`, `SUDO_EDITOR` for systemd/graphical sessions.
- `~/.config/lazygit/config.yml` + `~/.config/lazygit/nvim-open.sh` enforce strict originating-instance RPC routing (`LAZYGIT_ORIGIN_NVIM` + `LAZYGIT_ORIGIN_PID`) with fail-closed behavior and standalone `nvim` fallback when launched outside Neovim.

---

## 9. Git and Backup Integrity

- **Current branch:** `arch_linux/iteration_01` (working tree holds the rewrite changes; clean rollback intact).
- **Git rollback tag:** `backup/pre-rewrite-20261126` verified at pre-rewrite commit `e226f3f`.
- **System backups (`~/.local/state/nvim-rewrite-backup/`):** `bashrc.bak`, `lazygit-config.yml.bak`, and `pack-fancy.bak` verified present.
- **`lazy-lock.json`:** Consistent with installed plugins on disk; includes `nvim-dap-go` and `nvim-jdtls` entries following the `plugins.lang` import fix.
- **No unrelated branches modified**; all rollback backups preserved.

---

## 10. Remaining Risks & Recommended Improvements

1. **Install optional Python/Jupyter runtime packages** (`pynvim`, `jupyter_client`, `ipykernel`) and run `:UpdateRemotePlugins` if you want inline Molten cell rendering rather than the fallback `python3` terminal REPL.
2. **Install optional Go/Java helper tools** (`goimports`, `gofumpt`, `gomodifytags`, `impl`; and `:MasonInstall java-debug-adapter java-test`) to unlock full Go struct/tag helpers and Java DAP debugging.
3. **Clean empty `~/.local/share/nvim/site/pack/core/opt` directory** if you want to silence the remaining informational `lazy` health warning.
4. **Optional `nvr` (`neovim-remote`):** Install `neovim-remote` if you want `editAtLineAndWait` (`--wait` inside an originating Neovim instance) to wait inside the existing Neovim instance rather than failing closed.
5. **Review and commit:** Review `git status` / `git diff` on `arch_linux/iteration_01` and commit once satisfied.
