# Keybindings & Commands (`lua/postman/`)

All global normal-mode mappings for the API client are managed centrally by `lua/postman/keymaps.lua` using configuration from `lua/postman/config.lua`.

---

## 1. Default Global Normal-Mode Keybindings

Default prefix: **`<leader>p`** (`<Space>p` in this repository).

| Keybinding | Action Name | Description |
| :--- | :--- | :--- |
| `<leader>pr` | `run` | Browse active collection requests (`:PostmanRun`) |
| `<leader>pc` | `select_collection` | Select and load a Postman collection JSON (`:PostmanSelectCollection`) |
| `<leader>pe` | `select_env` | Select or clear active environment (`:PostmanSelectEnv`) |
| `<leader>pE` | `edit_env` | Open active environment JSON in a split (`:PostmanEditEnv`) |
| `<leader>pm` | `modify_var` | Interactively add or update a variable (`:PostmanModifyVar`) |
| `<leader>pw` | `studio` | Open Request Studio (`:PostmanStudio`) |
| `<leader>pW` | `workspace` | Open coordinated Studio + Response workspace (`:PostmanWorkspace`) |
| `<leader>ph` | `history` | Browse request history (`:PostmanHistory`) |
| `<leader>pv` | `view_response` | View last HTTP response (`:PostmanResponse`) |
| `<leader>px` | `extract_var` | Extract JSONPath variable from last response (`:PostmanExtractVar`) |
| `<leader>p?` | `show_variables` | Open Variable Manager (`:PostmanVariables`) |
| `<leader>pC` | `cancel` | Cancel active HTTP request(s) (`:PostmanCancel`) |

### Additional Opt-In Actions (`keymaps.bindings`)

`lua/postman/keymaps.lua` also wires handlers for these optional actions when assigned a suffix in `config.keymaps.bindings` (they have no default suffix in `config.lua` to avoid crowding `<leader>p`):

- `manage_variables` — Open Variable Manager (`ui.manage_variables`)
- `switch_layout` — Prompt to switch workspace layout (`auto`, `split-vertical`, `split-horizontal`, `float`, `compact`)
- `run_chain` — Execute single-link `@next` request chain from last request
- `duplicate_request` — Duplicate a request inside the active collection
- `new_collection` — Create a new in-memory collection
- `save_collection` — Save active collection as Postman v2.1.0 JSON
- `import_collection` — Import a Postman Collection JSON file
- `export_collection` — Export active collection as Postman v2.1.0 JSON

> Note: `extract_variable` is accepted as a backward-compatible alias for `extract_var` in `keymaps.bindings`.

---

## 2. Collision Safety, Custom Prefix & Opt-Out

`keymaps.setup(actions, opts)` guarantees **non-overwriting** registration:

1. **Conflict Detection (`find_existing_keymap`)**: Before calling `vim.keymap.set("n", lhs, ...)`, it inspects `vim.fn.maparg(lhs, "n", false, true)` (and its replaced-termcodes form).
2. **Never Overwrites**: If a user or plugin mapping already exists on `lhs`, `keymaps.lua` **skips** registering the Postman mapping, records the collision in `keymaps.get_conflicts()`, and emits a `vim.log.levels.WARN` notification when `warn_on_conflict = true` (default).
3. **Clean Re-Setup (`keymaps.clear()`)**: Only deletes mappings previously created by `keymaps.lua` (matching recorded `callback` or `desc`).
4. **Dynamic `which-key.nvim` Sync**: If `which-key.nvim` is installed, `keymaps.lua` registers the group (`{ prefix, group = "[P]ostman / API Client" }`) and hints **only** for active, non-conflicting bindings (deferring to `VimEnter` if `which-key` loads lazily).

### Configuration Examples

```lua
-- Disable all default global keybindings (use :Postman* commands instead)
require("postman").setup({
  keymaps = {
    enabled = false,
  },
})

-- Use a custom prefix and disable or remap specific actions
require("postman").setup({
  keymaps = {
    prefix = "<leader>a",
    warn_on_conflict = true,
    bindings = {
      history = false,          -- disable this single binding
      run_chain = "R",          -- enable an optional action on <leader>aR
      switch_layout = "L",      -- enable layout switcher on <leader>aL
    },
  },
})
```

Inspect active bindings and detected conflicts anytime via `:checkhealth postman` or Lua:

```lua
local km = require("postman.keymaps")
vim.print(km.get_registered())
vim.print(km.get_conflicts())
```

---

## 3. Buffer-Local Panel Keybindings

Buffer-local mappings are attached with Neovim v0.13 `{ buf = bufnr, silent = true, nowait = true }` inside each UI panel.

### Request Studio (`[Postman Request Studio]`)

| Key | Description |
| :--- | :--- |
| `<C-s>`, `<leader>r`, `<C-c><C-c>` | Execute request asynchronously |
| `gC` | Execute single-link `@next` request chain |
| `X` | Cancel active request started from Studio |
| `gm` | Cycle HTTP method (`GET`, `POST`, `PUT`, `PATCH`, `DELETE`, `HEAD`, `OPTIONS`) |
| `ga` | Configure request authentication (`# @auth ...`) |
| `gb` | Cycle body mode (`json`, `raw`, `none`, `urlencoded`, `formdata`) |
| `gf` | Pretty-format JSON body |
| `gs` | Save/update request in active collection |
| `gd` | Duplicate request in collection and open copy |
| `ge` | Add `# @extract` JSONPath extraction rule |
| `gn` | Select or clear `# @next` follow-up request |
| `gl` | Cycle workspace layout |
| `q` | Close Request Studio |

### Response Viewer (`[Postman Response]`)

| Key | Description |
| :--- | :--- |
| `1` – `6` | Switch directly to tab (`[1] Body`, `[2] Headers`, `[3] Cookies`, `[4] Request`, `[5] Timeline`, `[6] Raw`) |
| `<Tab>` / `<S-Tab>` | Cycle to next / previous response tab |
| `/` | Search across both buffer preview and full `raw_body` |
| `n` / `N` | Jump to next / previous search match |
| `<Esc>` | Clear search highlights |
| `J` | Open interactive JSONPath Inspector |
| `x` | Prompt to extract JSONPath variable into runtime scope |
| `e` | Open request snapshot in Request Studio |
| `y` | Copy active tab content to `+` and `"` registers |
| `r` | Re-run request (blocked with warning if snapshot contains redacted secrets; press `e` to edit) |
| `X` | Cancel active request |
| `gl` | Cycle workspace layout |
| `q` | Close Response Viewer |

### JSONPath Inspector (`[Postman JSONPath]`)

| Key | Description |
| :--- | :--- |
| `s` | Save queried value to `runtime` variable |
| `S` | Save queried value to `environment` variable (prompts to confirm secret persistence) |
| `R` | Toggle secret reveal in inspector view |
| `/` | Enter a new JSONPath query |
| `q` / `<Esc>` | Close JSONPath Inspector |

### Collection Browser (`[Postman Browser]`)

Native CRUD view (and fallback when `telescope.nvim` is not installed or `ui.use_telescope = false`):

| Key | Description |
| :--- | :--- |
| `<CR>` | Execute request or toggle folder expand/collapse |
| `gC` | Execute single-link `@next` request chain |
| `e` | Edit request in Studio, or rename selected folder |
| `<C-e>` | Edit selected request in Studio |
| `a` | Add a new request (inside current folder or root) |
| `F` | Create a new folder |
| `R` | Rename selected folder or request |
| `D` | Duplicate selected request |
| `X` | Delete selected folder or request (prompts for confirmation) |
| `N` | Create a new collection |
| `S` | Save active collection as Postman v2.1.0 JSON (`0600` atomic write) |
| `I` | Import a Postman v2.1.0 JSON file |
| `E` | Export collection to Postman v2.1.0 JSON (with overwrite prompt) |
| `/` | Filter requests and folders |
| `c` | Clear active filter |
| `q` / `<Esc>` | Close Collection Browser |

When `telescope.nvim` is active in the Collection picker: `<CR>` executes the request, `<C-e>` (Insert/Normal) or `e` (Normal) opens it in Studio, and `<C-f>` switches to the native CRUD browser.

### History Browser (`[Postman History]`)

Native filterable view:

| Key | Description |
| :--- | :--- |
| `<CR>` / `r` | Replay entry (if secrets were redacted, opens safely in Studio instead of firing with `[REDACTED]`) |
| `v` | View recorded response in Response Viewer |
| `e` / `<C-e>` | Open replay request in Request Studio |
| `/` | Filter history by query string |
| `m` | Filter history by HTTP method |
| `s` | Filter history by status class (`2xx`, `3xx`, `4xx`, `5xx`) |
| `d` | Delete selected history entry |
| `C` | Clear all history (prompts for confirmation) |
| `c` | Reset all filters |
| `q` / `<Esc>` | Close History Browser |

When `telescope.nvim` is active in the History picker: `<CR>` replays, `<C-v>` (Insert) or `v` (Normal) views the recorded response, `<C-e>` (Insert/Normal) or `e` (Normal) opens in Studio, and `<C-f>` switches to the native filterable history browser.

### Variable Manager (`[Postman Variables]`)

| Key | Description |
| :--- | :--- |
| `<Tab>` | Cycle scope view (`Effective`, `Runtime`, `Environment`, `Collection`) |
| `r` | Toggle secret reveal for selected variable row |
| `R` | Toggle secret reveal for all variables |
| `a` | Add new variable (`runtime`, `environment`, or `collection`) |
| `e` / `<CR>` | Edit selected variable value |
| `d` | Delete selected variable |
| `s` | Toggle `secret` flag on selected variable |
| `S` | Save active environment to disk (`0600` atomic write) |
| `q` / `<Esc>` | Close Variable Manager |

---

## 4. User Commands (`:Postman*`)

All 18 user commands defined in `lua/postman/init.lua` (and registered in `lua/plugins/postman.lua` `cmd` lazy-load list):

| Command | Arguments | Description |
| :--- | :--- | :--- |
| `:PostmanRun` | — | Run request via Collection Browser (`M.run()`) |
| `:PostmanSelectCollection` | — | Select and load a Postman Collection JSON file |
| `:PostmanSelectEnv` | — | Select or clear active Postman Environment JSON |
| `:PostmanEditEnv` | — | Open active environment JSON in a split (auto-reloads on `:w`) |
| `:PostmanModifyVar` | — | Interactively add or modify a variable |
| `:PostmanResponse` | — | View last HTTP response in the 6-tab Response Viewer |
| `:PostmanVariables` | — | Open Variable Manager (`M.show_variables()`) |
| `:PostmanExtractVar` | — | Extract JSONPath variable from last response into runtime scope |
| `:PostmanHistory` | — | Browse persisted request history |
| `:PostmanStudio` | — | Open Request Studio |
| `:PostmanWorkspace` | — | Open coordinated Request Studio + Response Viewer workspace |
| `:PostmanCancel` | `[id]` | Cancel active request by ID, or cancel all active requests |
| `:PostmanExportHttp` | `[path]` | Export active collection to a `.http` file |
| `:PostmanSetVar` | `<key> <value>` | Set a runtime variable directly |
| `:PostmanImportCollection` | `[path]` | Import a Postman Collection JSON file (prompts if path omitted) |
| `:PostmanExportCollection` | `[path]` | Export active collection to Postman v2.1.0 JSON |
| `:PostmanNewCollection` | `[name]` | Create a new in-memory collection and set it active |
| `:PostmanSaveCollection` | `[path]` | Save active collection to disk as Postman v2.1.0 JSON |
