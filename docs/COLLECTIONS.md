# Collections, Discovery & Import/Export

`lua/postman/collection.lua` and `lua/postman/parser.lua` manage Postman Collection v2.1.0 discovery, hierarchical/flat synchronization, CRUD operations, atomic disk persistence, and `.http` export.

---

## 1. Pruned Collection Discovery

`collection.find_collections(opts)` scans the current working directory (and top-level `~/` when `opts.root` is not specified and `opts.include_home ~= false`) using `vim.fs.dir`:

- **Filename Match**: Matches `.json` files whose lowercase name contains `"collection"` (e.g., `api.postman_collection.json`).
- **Directory Pruning**: Skips heavy/irrelevant directories listed in `config.discovery.ignore_dirs`:
  `{ ".git", "node_modules", ".venv", "venv", "dist", "build", "target" }`.
- **Depth Limit**: Caps recursion at `config.discovery.max_depth` (default `4`).

Select a discovered collection interactively with `<leader>pc` (`:PostmanSelectCollection`), or load a specific file with `:PostmanImportCollection /path/to/file.json`.

---

## 2. Collection, Folder & Request CRUD

All CRUD operations are available both interactively in the native **Collection Browser** (`<leader>pr` when Telescope is off/unavailable, or `<C-f>` from Telescope) and programmatically via `require("postman.collection")`:

### Collection Operations
- **New Collection**: `N` in Browser, `:PostmanNewCollection [name]`, or `collection.new_collection(name, opts)`
- **Save Collection (v2.1.0)**: `S` in Browser, `:PostmanSaveCollection [path]`, or `collection.save_collection(filepath, opts)`
- **Import Collection**: `I` in Browser, `:PostmanImportCollection [path]`, or `collection.import_collection(filepath)`
- **Export Collection (v2.1.0)**: `E` in Browser, `:PostmanExportCollection [path]`, or `collection.export_collection(filepath, opts)`

### Folder & Request Operations
- **Folders**: `F` (`create_folder`), `R` or `e` on folder (`rename_folder`), `X` (`delete_folder`)
- **Requests**: `a` (`create_request`), `e` / `<C-e>` + `gs` in Studio (`update_request`), `D` (`duplicate_request`), `X` (`delete_request`)

### `tree <-> requests` Sync Invariant

Every `PostmanCollection` maintains both:
- `collection.tree`: Nested hierarchy of `PostmanFolder` (`items`) and `PostmanRequest` nodes.
- `collection.requests`: Flattened ordered list of all `PostmanRequest` objects.

Every CRUD mutation (`create_folder`, `rename_folder`, `delete_folder`, `create_request`, `update_request`, `duplicate_request`, `delete_request`, `add_request`) immediately runs `collection.sync()`, which calls `parser.flatten_tree()` to rebuild `collection.requests`, update each request's `folder` display string (`"Auth / V1"`) and `path` array (`{ "Auth", "V1" }`), and push collection variables into `env.set_collection_vars()`.

---

## 3. Lossless Postman Collection v2.1.0 Import & Export

`parser.parse_collection()` and `parser.to_postman_v21()` preserve Postman v2.1.0 fidelity across round-trips:

- **Root & Item Metadata**: Original `raw` (collection root) and `raw_item` (folders and requests) tables are retained so `info`, `protocolProfileBehavior`, `response` examples, descriptions, and unsupported auth schemes (`oauth2`, `awsv4`, `digest`, etc.) survive export intact.
- **Disabled Items**: Disabled query parameters, headers, urlencoded fields, formdata parts, and collection variables (`disabled = true`) are preserved in `query_params`, `header_list`, `urlencoded`, `formdata`, and `variable_items` without being sent during execution.
- **JSON Body Mapping**:
  - On import: `body.mode == "raw"` with `body.options.raw.language == "json"` (or JSON `Content-Type` with `{`/`[` body) maps to `body_mode = "json"`.
  - On export: `body_mode == "json"` serializes back to `mode = "raw"`, `raw = req.body`, `options = { raw = { language = "json" } }` while keeping other `body.options` keys.
- **Plugin Extensions (`_postman_nvim`)**: Request extraction rules (`extract`) and single-link follow-up IDs (`next_request_id`) are stored under `item._postman_nvim` so they round-trip cleanly without breaking Postman v2.1.0 schema compatibility.

---

## 4. Passive `event` Script Preservation (Zero Auto-Execution)

> **Security Guarantee:** Imported Postman `event` blocks (`prerequest` and `test` scripts) are **NEVER executed** — neither on collection load, request execution, nor export. `lua/postman/` never invokes `load`, `loadstring`, or shell commands from collection/environment payloads.

On import, `event` arrays remain passively inside `raw` / `raw_item` and are emitted unchanged when saving or exporting back to Postman v2.1.0 JSON.

---

## 5. Atomic `0600` Persistence & Overwrite Protection

- All collection saves and exports write through `validate.write_secure_file`:
  - Path validation via `validate.safe_path` (normalizes paths, rejects NUL/control characters, prevents `..` traversal when `base_dir` is set).
  - Writes to an exclusive `0600` (`384` octal) temporary file in the destination directory and atomically replaces the target with `vim.uv.fs_rename`.
- **Overwrite Protection**: `collection.export_collection`, `init.export_collection`, `parser.export_collection_v21`, and `collection.export_to_http` refuse to overwrite an existing file unless `force = true` / `overwrite = true` is explicitly passed (or confirmed interactively in the Browser `E` action).

---

## 6. `.http` File Export

Export the active collection to a standard `.http` file using `:PostmanExportHttp [output_file]` or `require("postman").export_to_http(output_file, opts)`. Enabled headers, URLs, and request bodies (including encoded `urlencoded` pairs) are emitted under `### Folder > Request Name` headers.
