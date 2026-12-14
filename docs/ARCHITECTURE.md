# Architecture, Security & Benchmarks (`lua/postman/`)

`lua/postman/` is a native, zero-mandatory-dependency Neovim API client built specifically for **Neovim `v0.13.0+`** (`NVIM v0.13.0-dev-67+g164dfa1d5f` minimum).

---

## 1. Neovim `v0.13.0+` Target & Verified APIs

All modules target Neovim `v0.13.0+` directly with **zero `< v0.13.0` compatibility shims** (no `vim.loop`, no `vim.uri_encode`, no `{ buffer = ... }`, no table-form `vim.validate`). Verified APIs used across the codebase include:

| API | Usage |
| :--- | :--- |
| `vim.system(cmd, { text = false }, on_exit)` | Non-blocking `curl` process spawning, cancellation (`:kill("sigterm")`, `:close()`), and `:checkhealth` version check |
| `vim.uv` | `fs_open` (`"wx"` / `"w"` / `"r"`, mode `384` / `0600`), `fs_read`, `fs_write`, `fs_chmod`, `fs_rename` atomic replacement, `fs_stat`, `fs_access`, `fs_unlink`, `hrtime`, `getpid` |
| `vim.fs` | `dir`, `normalize`, `abspath`, `dirname`, `joinpath` |
| `vim.json` | Native `encode` / `decode` for collections, environments, history, and JSON validation |
| `vim.base64` | `encode` / `decode` for Basic auth and redaction inspection |
| `vim.validate(name, val, spec, optional?, msg?)` | Positional v0.13 config validation in `config.lua` |
| `{ buf = bufnr }` | Buffer-local `vim.keymap.set` and `vim.api.nvim_create_autocmd` |
| `vim.diagnostic.set` / `reset` | Live JSON body diagnostics in Request Studio (`postman_request_builder_json`) |
| `vim.treesitter` | `language.add`, `get_parser`, `start`, `stop` with graceful fallback |
| `vim.health` | `:checkhealth postman` diagnostics (`health.lua`) |

---

## 2. Strict Level 0–9 Acyclic Dependency DAG

Every module in `lua/postman/` returns a local `M` table, leaks zero globals into `_G`, and obeys a strict acyclic DAG where a module at **Level `N`** may only `require` modules at **Level `< N`**:

```text
Level 0 (Leaves — zero internal requires):
  lua/postman/config.lua
  lua/postman/utils/validate.lua

Level 1 (Pure Utilities):
  lua/postman/utils/redact.lua       -> config
  lua/postman/utils/json.lua         -> utils/validate
  lua/postman/utils/treesitter.lua   -> config

Level 2 (Domain Engines):
  lua/postman/auth.lua               -> config, utils/validate
  lua/postman/env.lua                -> config, utils/validate, utils/redact, utils/json
  lua/postman/history.lua            -> config, utils/validate, utils/redact

Level 3 (Collection Parser):
  lua/postman/parser.lua             -> config, utils/validate, auth

Level 4 (Domain State & HTTP Execution):
  lua/postman/collection.lua         -> config, parser, env, utils/validate
  lua/postman/runner.lua             -> config, env, auth, history, utils/validate, utils/redact, utils/json

Level 5 (UI Layout Primitive):
  lua/postman/ui/layout.lua          -> config

Level 6 (Independent UI Panels — NEVER require each other or ui.lua):
  lua/postman/ui/request_builder.lua -> config, ui/layout, utils/treesitter, utils/json, utils/validate, env, collection, auth, runner
  lua/postman/ui/response_viewer.lua -> config, ui/layout, utils/treesitter, utils/json, utils/redact, env, runner
  lua/postman/ui/browser.lua         -> config, ui/layout, collection, env, history, runner, utils/redact

Level 7 (UI Orchestrator & Backward-Compat Facade):
  lua/postman/ui.lua                 -> ui/layout, ui/request_builder, ui/response_viewer, ui/browser, collection, runner

Level 8 (Integration Utilities):
  lua/postman/keymaps.lua            -> config   (receives actions table via setup(actions, opts); never requires init.lua)
  lua/postman/health.lua             -> config, utils/treesitter

Level 9 (Public Entrypoint):
  lua/postman/init.lua               -> config, collection, env, parser, history, runner, ui, keymaps, utils/validate
```

### Callback Injection Pattern (Level 6 ↔ Level 7)
Level 6 panels (`request_builder.lua`, `response_viewer.lua`, `browser.lua`) never `require` sibling panels or `ui.lua`. Instead, `ui.lua` injects cross-panel callbacks via `panel.configure({ ... })` (`on_open_studio`, `on_render_response`, `on_extract_var`, `on_execute`, `on_execute_chain`, `on_cancel`, `on_save_request`, `on_duplicate_request`, `on_layout_change`). Similarly, `init.lua` injects the global `actions` dispatch table into `keymaps.setup(actions, cfg.keymaps)`.

---

## 3. Optional Integrations & Graceful Fallbacks

`lua/plugins/postman.lua` declares **zero mandatory plugin dependencies** (`plenary.nvim` and `telescope.nvim` are not required):

| Integration | Detection | Fallback When Absent or Disabled |
| :--- | :--- | :--- |
| **`telescope.nvim`** | `pcall(require, "telescope.pickers")` (when `ui.use_telescope ~= false`) | Native `[Postman Browser]` CRUD panel and native `[Postman History]` filterable browser in `ui/browser.lua`. |
| **`which-key.nvim`** | `pcall(require, "which-key")` (deferred to `VimEnter` if lazy) | Plugin works identically without hints; keymaps remain registered via `vim.keymap.set`. |
| **Tree-sitter parsers** | `treesitter.is_available(lang)` (`vim.treesitter.language.add`) | Request Studio (`http`) and Response Viewer (`json`, `html`, `xml`) fall back cleanly to plain buffer syntax without errors; missing `xml` or `http` parsers are reported as informational in `:checkhealth postman`. |

---

## 4. Asynchronous Execution, Cancellation Fencing & Temp-File Architecture

1. **Non-Blocking `vim.system` Execution (`runner.lua`)**:
   - `runner.execute(request_item, callback_or_opts)` spawns `curl` asynchronously with `{ text = false }` and returns `{ id = string, cancel = fun(): boolean }`.
   - The Neovim main event loop remains unblocked while requests are in flight.
2. **Temp-File Isolation (`-o`, `-D`) & `--write-out`**:
   - Response headers (`-D`), response body (`-o`), and optional non-multipart request bodies (`--data-binary @file`) are routed through exclusive `0600` temp files (`validate.create_secure_temp_file`).
   - Structured metrics (`time_namelookup`, `time_connect`, `time_appconnect`, `time_pretransfer`, `time_starttransfer`, `time_total`, `size_download`, `num_redirects`, `url_effective`, `ssl_verify_result`, `http_code`, `content_type`) are emitted solely to stdout via `--write-out`, preventing delimiter collisions and avoiding large binary payloads in stdout.
   - Multi-hop redirects (`-L`) split header blocks on `\r\n\r\n` so `headers`, `header_list`, `headers_raw`, and `cookies` reflect the **final hop**, while `timeline.hops` and `raw_http` preserve every hop.
3. **Fast-Context Safety & Cancellation Fencing**:
   - Because `vim.system`'s `on_exit` runs in libuv fast context, all Neovim API calls, state updates, extraction rules, `history.add`, and UI callbacks execute inside `vim.schedule(...)`.
   - `runner.cancel(id?)` sets `state.cancelled = true`, terminates the child (`sys_obj:kill("sigterm")` + `sys_obj:close()`), and immediately unlinks temp files. Inside `vim.schedule`, `if state.cancelled then ... return end` prevents stale responses from mutating `last_response`, persisting history, or running extractions.
   - A `VimLeavePre` autocmd (`PostmanRunnerCleanup`) terminates any in-flight requests and unlinks tracked temp files on editor exit.

---

## 5. Performance & UI Lifecycle Optimizations

- **Pure-Lua Iterative JSON Formatter (`utils/json.lua`)**: Replaced blocking `python3 -m json.tool` subprocesses with a single-pass Lua formatter preserving key order and numeric fidelity, capped by `ui.max_pretty_bytes` (`524288` / `512 KB`).
- **Large-Response & Binary Protection**:
  - `detect_binary()` checks for NUL bytes (`\0`), binary `Content-Type`s, or control bytes before `nvim_buf_set_lines`, rendering a safe 256-byte hex + ASCII summary when binary.
  - Response bodies exceeding `ui.large_response_bytes` (`524288` / `512 KB`) truncate only the displayed preview (with `[Truncated: showing ...]` in `winbar`) while preserving `raw_body` for `/` search and `J` JSONPath inspection.
  - Treesitter highlighting (`ui.treesitter.max_bytes = 262144` / `256 KB`) and line wrapping are automatically disabled on large payloads; Response Viewer tabs live in `winbar` so the `Body` buffer remains pure JSON.
- **Pruned Discovery & Interpolation Caps**: `vim.fs.dir` skips heavy directories (`.git`, `node_modules`, `.venv`, `venv`, `dist`, `build`, `target`) up to `max_depth = 4`; `env.interpolate` caps expansion at `5` passes with cycle detection.
- **`E95`-Safe Buffers & Auto-Save Safety (`ui/layout.lua`)**: All panels set `buftype = "nofile"`, `bufhidden = "wipe"`, `swapfile = false`, assign unique buffer names (`assign_unique_name`), and clean up via `BufWipeout` / `WinClosed` autocmds so global auto-save autocmds never touch disk and reopening leaves zero orphaned windows/buffers.

---

## 6. Security Model & Threat Mitigations

| Threat | Mitigation |
| :--- | :--- |
| **Command Injection** | `vim.system` invoked strictly with an argument array (no shell); `--proto =http,https`, `--proto-redir =http,https`, and `--` before URL; `--form-string` for multipart text fields (neutralizing `@`/`<` file-read injection). |
| **URL / Header Injection** | `validate.method` whitelist (7 HTTP methods); `validate.url` rejects empty/control/whitespace/leading-`-` and non-`http(s)` schemes (`file://`, `ftp://`, `javascript:...`); `validate.header` rejects CR/LF/NUL/control chars. |
| **Insecure TLS Defaults** | `tls.insecure = false` by default; `-k` requires explicit opt-in and surfaces `[TLS INSECURE]` warnings in Studio, Response Viewer, notifications, and `:checkhealth postman`. |
| **Path Traversal & Weak Permissions** | `validate.safe_path` normalizes paths, rejects NUL/control chars, enforces `base_dir` containment when provided, and refuses overwrite unless `force = true`; history, env, collection, and temp files are written atomically with `0600` (`384` octal) permissions. |
| **Untrusted Script Execution** | Imported Postman `event` (`prerequest`, `test`) blocks are preserved passively in `raw`/`raw_item` and are **never** executed via `load`, `loadstring`, or shell commands. |
| **Secret Exposure** | Boundary-aware `>= 6`-char secret redaction, URL userinfo/query redaction, flat & nested auth redaction in `0600` history, `[REDACTED]` replay guard, masked UI/notifications, and `confirm_persist` guard on `env` extractions. |
| **Keymap Hijacking** | `keymaps.lua` inspects `vim.fn.maparg` before registering any binding and warns without overwriting existing user maps. |

---

## 7. Verified QA & Benchmark Metrics (`P1-QA`)

All metrics below are verified from the `P1-QA` gate run (`tests/postman/run_tests.lua` and `tests/postman/bench_postman.lua` with isolated temporary `XDG_STATE_HOME` / `history.file`):

### Automated Verification Summary
- **`check_syntax.lua`**: `20/20` Lua files passed (`loadfile` + `luajit -bl`).
- **`check_load.lua`**: `19/19` modules loaded standalone; `0` DAG violations, `0` deprecated API calls, `0` `_G` global leaks.
- **`stylua --check`**: Exit `0` across `lua/postman/` and `lua/plugins/postman.lua`.
- **`run_tests.lua`**: `9/9` steps passed (**`59/59` test cases**, `0` failures) covering unit tests, local `python3` mock HTTP/HTTPS integration, async non-blocking event-loop timer checks, UI lifecycle, Treesitter attachment/fallback, keymap collision safety, and security regressions.
- **`:checkhealth postman`**: Exit `0` (`postman: ✅`).

### Benchmark 1: Large JSON Response Formatting & Buffer Rendering (`bench_postman.lua`)

| Payload | Raw Bytes | `json.pretty_format` | `response_viewer.render` | Total | Pretty Applied | TS Attached | Wrap | Truncated Winbar |
| :--- | ---: | ---: | ---: | ---: | :---: | :---: | :---: | :---: |
| **100 KB** | 102,381 | 4.06 ms | 11.09 ms | 15.16 ms | `true` | `true` | `false` | No |
| **512 KB** | 524,271 | 21.25 ms | 32.64 ms | 53.88 ms | `true` | `false` | `false` | No |
| **2 MB** | 2,097,121 | 0.01 ms | 67.26 ms | **67.27 ms** | `false` | `false` | `false` | **Yes** (`< 100 ms` target) |

### Benchmark 2: Repeated HTTP Request Execution (50 Consecutive `POST /echo` Requests)
- **Completed**: `50/50` (`200 OK`)
- **Total Wall Time**: `519.53 ms`
- **Latency**: `avg = 10.39 ms`, `p50 = 10.27 ms`, `p95 = 12.45 ms`, `max = 14.09 ms`
- **Memory Delta (`collectgarbage("count")`)**: `3347.8 KB` → `3745.5 KB` (`+397.6 KB`)
- **Leaked Temp Files**: `0`
