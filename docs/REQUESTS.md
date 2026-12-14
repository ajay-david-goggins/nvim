# Requests, Request Studio & Response Viewer

`lua/postman/` supports non-blocking asynchronous HTTP/HTTPS execution via `vim.system` + `curl`, an interactive Request Studio buffer with live JSON diagnostics, and a 6-tab Response Viewer.

---

## 1. Supported HTTP Methods

Validated against a strict whitelist in `lua/postman/utils/validate.lua`:

- `GET`
- `POST`
- `PUT`
- `PATCH`
- `DELETE`
- `HEAD`
- `OPTIONS`

In Request Studio, press `gm` to cycle through methods, or edit the request line directly. Note that `GET` and `HEAD` requests never send a request body (`can_send_body = false` in `runner.lua`), and `HEAD` passes `--head` to `curl`.

---

## 2. Request Studio Buffer Syntax (`ui/request_builder.lua`)

Open the Studio with `<leader>pw` (`:PostmanStudio`) or the dual-pane workspace with `<leader>pW` (`:PostmanWorkspace`).

```http
### Create User
# Keys: <C-s> Send | gC Chain | X Cancel | gm Method | ga Auth | gb Mode | gf Format | gs Save | gd Dup | ge Extract | gn Next | q Close
# @auth bearer {{access_token}}
# @body_mode json
# @extract data.token -> access_token [runtime]
# @next req_get_profile
POST https://api.example.com/v1/users?dry_run=false
Content-Type: application/json
X-Request-Id: {{request_id}}

{
  "name": "Alice",
  "role": "admin"
}
```

### Directives & Sections

| Syntax | Purpose |
| :--- | :--- |
| `### <Name>` | Request display name (updated on `gs` save). |
| `# @auth <spec>` | Per-request auth directive: `inherit`, `noauth`, `bearer <token>`, `basic <user> <pass>`, or `apikey <header\|query> <key> <value>`. |
| `# @body_mode <mode>` | Body mode: `none`, `raw`, `json`, `urlencoded`, or `formdata`. Cycle with `gb`. |
| `# @extract <path> -> <var> [scope]` | Post-response JSONPath extraction rule run on `2xx` responses. Scope may be `[runtime]` (default), `[env]`, or `[env!]` (confirmed disk persist). |
| `# @next <request_id>` | Optional single-link follow-up request ID executed when invoking `gC` (`runner.execute_chain`). |
| `<METHOD> <URL>` | HTTP method and URL (with optional `{{var}}` templates and query parameters). |
| `<Header>: <Value>` | Ordered HTTP headers (lines before the first blank line). |
| Blank line + Body | Everything after the first blank line is parsed according to `@body_mode`. |

### Body Modes

1. **`json`**:
   - Automatically adds `Content-Type: application/json` if not already set.
   - Publishes live syntax errors via `vim.diagnostic.set` on `TextChanged` and `InsertLeave` (using namespace `postman_request_builder_json`). Unquoted `{{var}}` template placeholders are masked to `0` during live validation so valid templates like `"count": {{limit}}` do not produce false errors.
   - Press `gf` to format JSON using the pure-Lua pretty-printer (`utils/json.lua`, guarded by `ui.max_pretty_bytes`, default `512 KB`).
2. **`raw`**: Arbitrary plain text, XML, or custom payload.
3. **`none`**: Sends no body.
4. **`urlencoded`**:
   - One `key=value` pair per line (or `# disabled: key=value` to preserve disabled items without sending them). Also accepts single-line `a=1&b=2`.
   - Each key and value is `{{var}}`-interpolated and RFC-3986 percent-encoded (`validate.encode_urlencoded_pairs`) in exact order, preserving duplicate keys.
   - Automatically adds `Content-Type: application/x-www-form-urlencoded` if absent.
5. **`formdata`**:
   - `text: key=value` for text fields (also supports `# disabled: text: key=value`).
   - `file: key=/path/to/file` for file uploads (also supports `# disabled: file: key=/path/to/file`).
   - **Security**: Text fields are passed via `curl --form-string key=value` (with NUL bytes rejected) so values starting with `@` or `<` can never read local files or inject curl form directives. File paths are validated with `validate.safe_path(..., { must_exist = true, check_readable = true })` and control characters/semicolons are rejected.
   - Any bare `Content-Type: multipart/form-data` header (without boundary) is stripped before invocation so `curl` generates a valid multipart boundary.

### URL & Query Parameter Handling

- Scheme-less URLs (e.g., `localhost:8080/health`) are auto-prefixed with `http://`.
- Only `http://` and `https://` schemes are allowed (`file://`, `ftp://`, `gopher://`, whitespace, control characters, and leading `-` are rejected).
- When `query_params` are structured on a `PostmanRequest`, enabled pairs are interpolated and RFC-3986 encoded in order before building the final URL passed after `--` to `curl`.

---

## 3. Adaptive Workspace Layouts (`ui/layout.lua`)

Configured via `ui.layout` (default `"auto"`):

| Layout | Behavior |
| :--- | :--- |
| `auto` | Uses `split-vertical` when `vim.o.columns >= ui.compact_columns` (`110`), else `split-horizontal`. |
| `split-vertical` | Side-by-side vertical splits for Request Studio and Response Viewer. |
| `split-horizontal` | Stacked horizontal splits. |
| `float` | Centered floating windows (side-by-side on wide screens, top/bottom when compact). |
| `compact` | Horizontal compact layout (`compact = true`). |

Press `gl` inside Request Studio or Response Viewer (or call `require("postman").cycle_layout()` / `switch_layout(name)`) to reflow open workspace panes cleanly without orphaned buffers or windows.

---

## 4. 6-Tab Response Viewer (`ui/response_viewer.lua`)

Response metadata and tabs are rendered in the window **`winbar`** (`[200] 42ms | 1.50 KB  [1] Body  [2] Headers  [3] Cookies  [4] Request  [5] Timeline  [6] Raw`), keeping the Body buffer free of header banners so Treesitter parses JSON cleanly.

| Tab | Key | Contents |
| :--- | :---: | :--- |
| **Body** | `1` | Formatted response body (pure-Lua JSON formatting when `<= max_pretty_bytes`), or safe hex/metadata summary if binary/NUL bytes are detected. |
| **Headers** | `2` | Final-hop HTTP status line and ordered response headers. |
| **Cookies** | `3` | Structured table parsed from all final-hop `Set-Cookie` headers (`Name`, `Value`, `Domain`, `Path`, `HttpOnly`, `Secure`, `SameSite`, `Expires`). |
| **Request** | `4` | Executed request snapshot (`method`, `url`, `auth_type`, TLS verification status, headers, and formatted request body). |
| **Timeline** | `5` | Timing breakdown (`DNS Lookup`, `TCP Connect`, `TLS Handshake`, `TTFB`, `Content Transfer`, `Total Duration`), redirect count, effective URL, `ssl_verify_result`, and per-hop status/headers. |
| **Raw** | `6` | Reconstructed raw HTTP exchange including all redirect hops (`--- [Hop N] ---`) and body preview. |

### Response Search (`/`, `n`, `N`, `<Esc>`)

- Searches **both** the rendered buffer preview (highlighting matches with `Search` extmarks and jumping via `n`/`N`) **and** the full `resp.raw_body`.
- If a response is truncated (`> large_response_bytes`) or pretty-printed differently from compact `raw_body`, `response_viewer.search()` accurately reports total matches in `raw_body` alongside buffer preview matches.

### JSONPath Query Inspector (`J` / `x`)

- Press `J` in Response Viewer to evaluate a JSONPath expression against the full `raw_body` (works even when the displayed preview is truncated).
- Supports dot and bracket notation (`data.token`, `$.data.items[0].id`, `data['access_token']`), using 0-based array indexing by default.
- Sensitive paths/values (detected via key heuristics or active secrets) are masked by default (`••••••` or redacted JSON) with an explicit `R` reveal toggle inside the inspector.
- Press `s` to save into `runtime` scope or `S` to save into `environment` scope (with confirmation prompt for secrets).

### Request Cancellation

- `runner.execute(...)` returns `{ id = string, cancel = fun(): boolean }`.
- Cancel from Request Studio or Response Viewer with `X`, globally with `<leader>pC` (`:PostmanCancel`), or programmatically via `require("postman").cancel(id?)`.
- Cancellation marks `state.cancelled = true`, terminates the `curl` process (`sys_obj:kill("sigterm")` + `sys_obj:close()`), unlinks temporary files immediately, and fences the `vim.schedule` completion callback so cancelled requests never overwrite `last_response`, record history, or run extractions.

### Large-Response & Binary Safety

- **Binary / NUL Guard**: Before calling `nvim_buf_set_lines`, `runner.lua` checks for NUL bytes (`\0`), binary `Content-Type`s (`image/*`, `audio/*`, `video/*`, `application/octet-stream`, `application/pdf`, `application/zip`, `application/gzip`, `font/*`), or binary control bytes. Binary payloads render a safe 256-byte hex + ASCII preview instead of corrupting the buffer.
- **Large Payloads**:
  - `ui.max_pretty_bytes` (default `524288` / `512 KB`): skips automatic JSON pretty-printing above this threshold.
  - `ui.treesitter.max_bytes` (default `262144` / `256 KB`): disables Treesitter highlighting above this threshold.
  - `ui.large_response_bytes` (default `524288` / `512 KB`): truncates the displayed buffer preview and adds `[Truncated: showing X of Y]` to the `winbar`, while keeping `raw_body` available for `/` search and `J` JSONPath inspection, and disabling `wrap` to keep scrolling fast.
