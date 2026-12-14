# Changelog

All notable changes to the native Neovim API Client (`lua/postman/`) and supporting configuration are documented in this file.

---

## [P0 + P1 Upgrade] — 2026-12-13

### Minimum Runtime & Breaking Changes

- **Neovim `v0.13.0` Minimum Supported Version**: Upgraded `lua/postman/` to target **Neovim `v0.13.0+`** (`NVIM v0.13.0-dev-67+g164dfa1d5f` minimum). Removed legacy `< v0.13.0` compatibility shims and standardized on `vim.system`, `vim.uv`, `vim.fs`, `vim.json`, `vim.base64`, `vim.validate`, and `{ buf = ... }` buffer-local APIs.
- **TLS Verification Enabled by Default (`tls.insecure = false`)**: `lua/plugins/postman.lua` and `lua/postman/config.lua` no longer disable TLS certificate verification by default. Passing `-k` to `curl` now requires explicit opt-in (`tls.insecure = true`, per-request `insecure = true`, or `setup({ insecure = true })` legacy alias). When active, `[TLS INSECURE]` warnings appear in notifications, Studio, and Response Viewer winbars.
- **Zero Mandatory Plugin Dependencies**: Removed `plenary.nvim` and `telescope.nvim` as mandatory `dependencies` in `lua/plugins/postman.lua`. Both `telescope.nvim` and `which-key.nvim` are optional integrations detected via `pcall(require, ...)` with full native fallbacks.
- **Removed `python3 -m json.tool` Subprocess Formatting**: Replaced external Python JSON formatting with a pure-Lua iterative JSON formatter (`lua/postman/utils/json.lua`), eliminating blocking subprocess spawns.
- **Centralized Collision-Safe Keymaps**: Removed duplicate `keys` from `lua/plugins/postman.lua` and hardcoded `<leader>p*` child entries from `lua/plugins/whichkey.lua`. All normal-mode bindings are now registered through `lua/postman/keymaps.lua`, which skips conflicting mappings instead of overwriting existing user keybindings.

### Added (P0 Core)

- **Strict Level 0–9 Acyclic Module Architecture**: Organized `lua/postman/` into cohesive, non-circular modules (`config`, `utils/validate`, `utils/redact`, `utils/json`, `utils/treesitter`, `auth`, `env`, `history`, `parser`, `collection`, `runner`, `ui/layout`, `ui/request_builder`, `ui/response_viewer`, `ui/browser`, `ui`, `keymaps`, `health`, `init`).
- **7 HTTP Methods & Non-Blocking Async Runner (`runner.lua`)**: Supports `GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, and `OPTIONS` via `vim.system` + `curl`, writing response bodies (`-o`) and headers (`-D`) to exclusive `0600` temp files and reading structured timing metrics via `--write-out`.
- **Adaptive Workspace & 6-Tab Response Viewer (`ui/layout.lua`, `ui/response_viewer.lua`)**:
  - Clean buffer lifecycle (`buftype = "nofile"`, `bufhidden = "wipe"`, `swapfile = false`, unique `E95`-safe naming, zero orphaned windows/buffers).
  - 6 tabs rendered in `winbar` (`[1] Body`, `[2] Headers`, `[3] Cookies`, `[4] Request`, `[5] Timeline`, `[6] Raw`) so the Body buffer stays pure syntax for Treesitter.
  - Binary / NUL-byte detection with safe hex preview and `512 KB` large-response truncation (`large_response_bytes`).
- **Interactive Request Studio (`ui/request_builder.lua`)**: Editable HTTP-style buffer with live JSON diagnostics via `vim.diagnostic.set` (tolerating unquoted `{{var}}` templates).
- **Security & Input Validation (`utils/validate.lua`, `utils/redact.lua`, `history.lua`)**:
  - Strict URL scheme whitelist (`http://`, `https://`, `--proto =http,https`, `--proto-redir =http,https`), CRLF/NUL header validation, and `safe_path` traversal protection.
  - `0600` atomic file persistence (`vim.uv.fs_open` + temp file + `vim.uv.fs_rename`) for history, environments, and collections.
  - Boundary-aware secret redaction (`>= 6` chars), URL userinfo/query redaction, sensitive header/cookie/JSON redaction, and secret masking in notifications and pickers.
- **Healthcheck (`:checkhealth postman`)**: Verifies Neovim `>= 0.13.0`, `curl`, TLS posture, optional plugins, Treesitter parser availability, and keymap conflicts.

### Added (P1 Advanced)

- **Configurable Workspace Layouts**: Added `auto`, `split-vertical`, `split-horizontal`, `float`, and `compact` modes with `:PostmanWorkspace`, `ui.switch_layout()`, `ui.cycle_layout()`, and `gl` layout cycling inside panels.
- **Collection, Folder & Request CRUD + Lossless Postman v2.1 Round-Trip (`collection.lua`, `parser.lua`)**:
  - Added `:PostmanNewCollection`, `:PostmanSaveCollection`, `:PostmanImportCollection`, `:PostmanExportCollection`, and in-memory CRUD (`create_folder`, `rename_folder`, `delete_folder`, `create_request`, `update_request`, `duplicate_request`, `delete_request`) with immediate `tree <-> requests` synchronization.
  - Preserves Postman v2.1 metadata (`raw`, `raw_item`, disabled items, `options.raw.language = "json"`, and `event` scripts as passive non-executable metadata) and `.http` export (`:PostmanExportHttp`).
- **Recursive Auth Inheritance (`auth.lua`)**: Resolves `Request -> Folder (nearest first) -> Collection` with explicit `noauth` termination and `{{variable}}` interpolation across Bearer, Basic, and API Key (header & query).
- **Multipart Form-Data & Ordered URL-Encoded Bodies**:
  - `formdata` uses `--form-string` for text parts (preventing `@`/`<` curl file-read injection) and validated `safe_path` for `file:` parts.
  - `urlencoded` preserves key order and duplicate keys via RFC-3986 component encoding.
- **Variable Scopes, Masking, Secret Persistence Guard & Variable Manager (`env.lua`, `ui/browser.lua`)**:
  - Deterministic `runtime > environment > collection` precedence with 5-pass cycle-guarded `{{var}}` interpolation.
  - Interactive `[Postman Variables]` manager (`:PostmanVariables` / `<leader>p?`) with scope cycling (`<Tab>`), per-row/all secret reveal (`r`/`R`), CRUD, secret toggle (`s`), and `0600` save (`S`).
  - `env.apply_extractions` enforces `confirm_persist` before writing secret values (including bracket-quoted paths such as `data['token']`) to environment disk files.
- **Single-Link Request Chaining & Cancellation**:
  - `# @extract` and `# @next <request_id>` Studio directives with cycle/hop guards (`runner.execute_chain`).
  - Request cancellation via `X`, `:PostmanCancel`, and `runner.cancel(id?)` (`sys_obj:kill("sigterm")` + `sys_obj:close()` + temp file cleanup).
- **Response Search & JSONPath Inspector**:
  - `/` searches both the displayed buffer preview and full `raw_body` (even when truncated or pretty-printed).
  - `J` opens the JSONPath Inspector with secret masking and scope-aware saving.
- **History Filtering & Redacted Replay Guard**:
  - Filter by HTTP method, status class (`2xx`–`5xx`), and query string; delete individual entries or clear all; prevents silent replay of redacted snapshots by opening them in Studio.

### Verification Summary (`P1-QA`)

- `check_syntax.lua`: `20/20` files passed (`loadfile` + `luajit -bl`).
- `check_load.lua`: `19/19` modules loaded cleanly; `0` DAG violations, `0` deprecations, `0` `_G` leaks.
- `run_tests.lua`: `9/9` steps / `59/59` test cases passed (unit, local mock HTTP/HTTPS integration, async non-blocking, UI lifecycle, keymap collision, and security regressions).
- `bench_postman.lua`: 2 MB JSON preview rendered in `67.27 ms` (`< 100 ms` target); 50 consecutive HTTP requests completed in `519.53 ms` (`10.39 ms` avg, `12.45 ms` p95, `0` leaked temp files).
