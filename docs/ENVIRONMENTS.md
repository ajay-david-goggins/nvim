# Environments, Variables & Secret Masking (`lua/postman/`)

`lua/postman/env.lua`, `lua/postman/utils/redact.lua`, and the interactive **Variable Manager** (`lua/postman/ui/browser.lua`) manage variable discovery, deterministic scope resolution, cycle-guarded `{{variable}}` interpolation, secret detection/masking, runtime JSONPath extraction, and `0600` atomic environment persistence.

---

## 1. Environment Discovery, Selection & Editing

### Pruned Discovery (`env.find_envs` / `env.find_env_files`)
`env.find_envs(opts)` walks the current working directory using `vim.fs.dir` (and top-level `~/` when `opts.root` is omitted and `opts.include_home ~= false`):

- **Filename Match**: Matches `.json` files whose lowercase filename contains `"environment"` or ends with `".env.json"` (e.g., `dev.postman_environment.json`, `staging.env.json`).
- **Directory Pruning**: Skips `config.discovery.ignore_dirs` (`{ ".git", "node_modules", ".venv", "venv", "dist", "build", "target" }`).
- **Depth Cap**: Stops at `config.discovery.max_depth` (default `4`).

### Supported Environment JSON Formats
`env.load_env(filepath)` (aliased as `env.load_env_file`) validates the path via `validate.safe_path(..., { must_exist = true, check_readable = true })` and accepts both:

1. **Standard Postman Environment JSON**:
   ```json
   {
     "name": "Staging",
     "_postman_variable_scope": "environment",
     "values": [
       { "key": "base_url", "value": "https://staging.example.com", "type": "default", "enabled": true },
       { "key": "api_token", "value": "secret-value", "type": "secret", "enabled": true }
     ]
   }
   ```
2. **Flat Key-Value JSON Dictionary**:
   ```json
   {
     "base_url": "http://localhost:8080",
     "api_token": "secret-value"
   }
   ```

### Selecting & Editing Environments
- **`<leader>pe` (`:PostmanSelectEnv`)**: Calls `env.select_env()` to switch environments or choose **`Clear active environment`** (`env.clear_env()`). If no environment files are discovered, prompts for a file path.
- **`<leader>pE` (`:PostmanEditEnv`)**: Opens the active environment JSON file (or prompts to pick one) in a split window and attaches a buffer-local `BufWritePost` autocmd (`{ buf = bufnr }`) that automatically reloads the environment via `env.load_env_file()` on `:w`.

---

## 2. Variable Scopes & Precedence

Variables are resolved in strict precedence order (highest to lowest):

```text
runtime  >  environment  >  collection
```

1. **`runtime`**: Session-only variables set via `:PostmanSetVar <key> <value>`, `:PostmanModifyVar` (`<leader>pm`), `env.set_var(key, val, "runtime")`, or default `# @extract` rules. Never written to disk automatically; cleared with `env.clear_runtime_vars()`.
2. **`environment`**: Variables loaded from the active Postman Environment JSON (`env.env_vars` / `env.env_entries`).
3. **`collection`**: Variables defined on the active Postman Collection (`collection.variable_items` / `collection.variables`). Whenever `collection.set_active()` or `collection.sync()` runs, enabled collection variables are pushed to `env.set_collection_vars()`.

### Inspection & Mutation APIs (`env.lua`)
- `env.get_var(key)` — Returns the highest-precedence enabled string value or `nil`.
- `env.get_all_vars()` (aliases `env.get_effective_vars()`, `env.get_all_resolved()`) — Returns a map of `key -> VariableEntry` (`{ key, value, secret, enabled, source }`).
- `env.list_vars()` / `env.list_variables(scope?)` — Returns a sorted array of `VariableEntry` tables (merged effective scopes when `scope` is omitted, or a single scope `"collection"`, `"environment"`/`"env"`, or `"runtime"`).
- `env.set_var(key, value, scope_or_opts?, extra_opts?)` — Sets or updates a variable in `runtime` (default), `environment`/`env`, or `collection`.
- `env.delete_var(key, scope?)` — Deletes a variable from `"runtime"` (default), `"env"`/`"environment"`, `"collection"`, or `"all"`.

---

## 3. `{{variable}}` Interpolation & Cycle Guard

`env.interpolate(str)` (and `parser.interpolate(str, env_vars, collection_vars, runtime_vars)`) expands `{{variable_name}}` placeholders matching `{{%s*([%w_%-%.]+)%s*}}`:

- **Applied at Execution Time**: `runner.lua` interpolates URLs, query parameters, header names/values, resolved auth credentials (`auth.apply`), JSON/raw bodies, `urlencoded` keys/values, and `formdata` keys/text values/file paths without mutating stored collection templates.
- **Unresolved Placeholders**: Unknown variables remain literal `{{key}}` (with surrounding inner whitespace trimmed).
- **Nested Expansion & Cycle Guard**: Expansion runs up to **`MAX_INTERP_DEPTH = 5`** passes while tracking previously seen intermediate strings (`seen`). Self-referential or cyclic definitions such as `{{a}} -> {{b}} -> {{a}}` are detected and terminated cleanly without hanging.

---

## 4. Secret Detection, Masking & Redaction

### How Secrets Are Classified
A variable is treated as secret (`secret = true`) if any of the following holds:
1. Its Postman entry has `type == "secret"`.
2. It was explicitly marked secret via `env.set_var(..., { secret = true })`, `env.set_secret(key, true, scope)`, or the Variable Manager `s` toggle.
3. Its key name matches `redact.is_sensitive_key(key)` (case-insensitive exact or substring match on `password`, `passwd`, `secret`, `token`, `apikey`, `api_key`, `api-key`, `private_key`, `private-key`, `authorization`, `cookie`, and related header/token names).

### Masking & Redaction Guarantees
- **UI & Prompt Masking**: Secret values render as `••••••` (`redact.MASK` via `env.mask_value` / `redact.mask_value`) in `:PostmanModifyVar`, `:PostmanVariables` (`[Postman Variables]`), and the JSONPath Inspector (`J`).
- **Notification Redaction**: `env.set_var()` masks secret values in `vim.notify` (`••••••`), and runs `redact.redact_secret_values()` on non-secret values so an accidental secret pasted into a regular variable is not echoed in notifications.
- **Minimum Secret Length (`>= 6` chars)**: `env.get_secret_values()` collects deduplicated active secret strings of length `>= redact.MIN_SECRET_LENGTH` (`6`) across all scopes. `redact.redact_secret_values()` uses identifier-boundary matching so short values like `"1"`, `"true"`, or `"ok"` never corrupt JSON responses or logs.

---

## 5. Runtime JSONPath Extraction & Persistence Confirmation Guard

Variables can be extracted from JSON responses either declaratively on a request or interactively:

- **Declarative Request Rules (`request.extract`)**: Defined in Request Studio as `# @extract <path> -> <var> [scope]` (or stored in `item._postman_nvim.extract`). On `2xx` HTTP responses, `runner.lua` calls `env.apply_extractions(request.extract, raw_body, opts.extract_opts)`.
- **Interactive Extraction**:
  - `:PostmanExtractVar` (`<leader>px`) or `x` in Response Viewer calls `env.extract_from_json(json_str, json_path, var_name)` into `runtime` scope, returning a masked value when sensitive.
  - `J` in Response Viewer opens `[Postman JSONPath]` where `s` saves to `runtime` and `S` saves to `environment`.

### Secret Persistence Confirmation Guard (`confirm_persist`)
Writing extracted secrets back to a plaintext environment JSON file on disk requires explicit confirmation:

- `env.apply_extractions(rules, raw_body, opts)` marks an extracted value as secret if `rule.secret == true`, an existing variable with name `var` is already marked secret, `redact.is_sensitive_key(var)` is true, **or** `redact.is_sensitive_key(extract_path_leaf(path))` is true (including bracket-quoted paths such as `data['token']` or `data["access_token"][0]`, even when the target variable name itself looks non-sensitive).
- When `scope == "env"` and the value is secret, `env.apply_extractions()` **refuses** to write to the environment file unless one of the following is true:
  - `rule.confirm_persist == true` (set in Studio via `# @extract data.token -> api_token [env!]`)
  - `opts.confirm_persist == true`
  - `opts.confirm_fn(var, scope, info)` returns `true`
- If `opts.fallback_runtime == true` (or `rule.fallback_runtime == true`) and persistence is not confirmed, the value is stored safely in `runtime` memory without touching disk.

---

## 6. Atomic `0600` Environment Saving (`env.save_env`)

`env.save_env(filepath?, opts?)`:
1. Validates the target path with `validate.safe_path`.
2. Serializes `M.active_env_data` (preserving existing environment metadata) with `values` entries carrying `type = "secret" | "default"` and `enabled`.
3. Formats the payload using the pure-Lua `utils/json.lua` pretty-printer.
4. Writes via `validate.write_secure_file` to an exclusive `0600` (`384` octal) temporary file in the same directory and atomically replaces the destination with `vim.uv.fs_rename`.

---

## 7. Variable Manager UI (`[Postman Variables]`)

Open with `<leader>p?` (`:PostmanVariables`) or `require("postman").manage_variables()`:

| Key | Action |
| :--- | :--- |
| `<Tab>` | Cycle scope view: `Effective (runtime > environment > collection)` → `Runtime` → `Environment` → `Collection` |
| `r` | Toggle secret reveal (`••••••` ↔ plaintext) for the selected row |
| `R` | Toggle secret reveal for all rows |
| `a` | Add a new variable (prompts for key, scope, value, and secret flag) |
| `e` / `<CR>` | Edit selected variable value in its scope (secret defaults to empty input to avoid exposing existing secret) |
| `d` | Delete selected variable from its scope (`collection.delete_var` or `env.delete_var`) |
| `s` | Toggle `secret` flag on the selected variable (`env.set_secret` / `collection.set_var`) |
| `S` | Save active environment atomically to disk with `0600` permissions (prompts for path if none is active) |
| `q` / `<Esc>` | Close Variable Manager |
