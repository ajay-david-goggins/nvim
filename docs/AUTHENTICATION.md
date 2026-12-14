# Authentication & TLS Security (`lua/postman/`)

`lua/postman/auth.lua`, `lua/postman/runner.lua`, and `lua/postman/utils/redact.lua` implement Postman-compatible authentication inheritance, credential variable interpolation, TLS certificate verification enabled by default, and end-to-end secret redaction.

---

## 1. Supported Authentication Types (`auth.lua`)

`PostmanAuth` supports five canonical `type` values:

| Type | Structure | Execution Behavior (`auth.apply`) |
| :--- | :--- | :--- |
| `inherit` | `{ type = "inherit" }` | Defers resolution to nearest ancestor Folder, then Collection (`auth.to_postman` omits it as `nil`). |
| `noauth` | `{ type = "noauth" }` | Explicitly disables authentication and stops ancestor inheritance. |
| `bearer` | `{ type = "bearer", bearer = { token = "..." } }` | Sets case-insensitive `Authorization: Bearer <token>`. |
| `basic` | `{ type = "basic", basic = { username = "...", password = "..." } }` | Encodes `username .. ":" .. password` via Neovim v0.13 `vim.base64.encode` and sets `Authorization: Basic <encoded>`. |
| `apikey` | `{ type = "apikey", apikey = { key = "...", value = "...", target = "header" \| "query" } }` | Adds `<key>: <value>` header (`target == "header"`, default) or appends RFC-3986 encoded `key=value` to the URL query string before `#fragment` (`target == "query"`). |

### Passive Preservation of Unsupported Schemes
Postman Collection v2.1 auth types outside the supported set (such as `oauth2`, `awsv4`, or `digest`) are preserved passively inside `PostmanAuth.raw` on import (`auth.from_postman`) and re-emitted unchanged on v2.1 export (`auth.to_postman`) without executing external flows or scripts. (OAuth 2.0 flows are tracked on the [P2 Roadmap](ROADMAP.md).)

---

## 2. Inheritance Resolution (`Collection -> Folder -> Request`)

`auth.resolve(request, ancestors, collection)` resolves effective authentication in nearest-ancestor-first order:

1. `request.auth`
2. `ancestors[#ancestors].auth` (immediate parent folder)
3. ... walking outward to `ancestors[1].auth` (outermost folder)
4. `collection.auth`

### Resolution Rules
- Any `nil` or `{ type = "inherit" }` entry is skipped so resolution continues up the chain.
- The first explicit `{ type = "noauth" }` **immediately terminates inheritance** and returns `{ type = "noauth" }` (even if an outer folder or collection configures Bearer/Basic/API Key auth).
- If no ancestor specifies auth, resolution falls back to `{ type = "noauth" }`.

---

## 3. Credential Variable Interpolation

At execution time (`runner.execute`), `auth.apply(resolved_auth, url, headers, env.interpolate)` dynamically interpolates credential fields using the active `runtime > environment > collection` scopes:

- **Bearer**: `bearer.token`
- **Basic**: `basic.username` and `basic.password` (interpolated before `vim.base64.encode`)
- **API Key**: `apikey.key` and `apikey.value`

Stored templates (such as `{{access_token}}` or `{{client_secret}}`) remain intact in the collection and Request Studio buffer. Any resulting header is validated against CRLF/NUL injection via `validate.header` before passing `-H` arguments to `curl`.

---

## 4. Request Studio `# @auth` Directive

In Request Studio (`<leader>pw` / `<leader>pW`), press `ga` to pick an authentication mode interactively, or edit the `# @auth` directive line directly:

```http
# @auth inherit
# Inherited auth: bearer
```

```http
# @auth noauth
# @auth bearer {{access_token}}
# @auth basic {{api_user}} {{api_pass}}
# @auth apikey header X-API-Key {{api_key}}
# @auth apikey query api_key {{api_key}}
```

When `# @auth inherit` is active, Request Studio displays `# Inherited auth: <resolved_type>` as a read-only hint below the directive.

---

## 5. TLS Certificate Verification & Custom CA Bundles

### Secure Default (`tls.insecure = false`)
TLS certificate verification is **enabled by default** in both `lua/postman/config.lua` and `lua/plugins/postman.lua`. `curl` is invoked **without** `-k` unless explicitly opted in via one of:

- `config.tls.insecure = true`
- Legacy flat `require("postman").setup({ insecure = true })` (mapped to `tls.insecure` unless nested `tls.insecure` is already set)
- Per-request `request.insecure = true` or `opts.insecure = true`

### Custom CA Bundle (`tls.ca_cert`)
For internal/corporate CAs or self-signed test servers without disabling verification, configure `tls.ca_cert`:

```lua
require("postman").setup({
  tls = {
    insecure = false,
    ca_cert = "/path/to/ca-bundle.pem",
  },
})
```

When `tls_insecure` is `false` and `tls.ca_cert` is set, `runner.lua` validates the path via `validate.safe_path(cfg.tls.ca_cert, { must_exist = true, check_readable = true })` and passes `--cacert <safe_ca>` to `curl`. `:checkhealth postman` also verifies `tls.ca_cert` readability.

### `[TLS INSECURE]` Warnings & Status Indicators
Whenever `tls_insecure` is active, clear visual warnings appear across the plugin:
- **Execution Notification**: `[GET] https://... [TLS INSECURE]...`
- **Request Studio**: `# [TLS INSECURE] Certificate verification is disabled` line and `[TLS INSECURE]` winbar badge
- **Response Viewer**: `[TLS INSECURE]` winbar badge, `TLS: INSECURE (verification disabled)` in `[4] Request`, and `TLS Verified: false` (`ssl_verify_result`) in `[5] Timeline`
- **Healthcheck (`:checkhealth postman`)**: Emits `WARN` when `tls.insecure = true`

---

## 6. Secret Redaction & History Replay Safeguards

1. **Notifications & Errors (`runner.lua`)**:
   - Execution notifications redact URL userinfo (`https://user:pass@host` → `https://[REDACTED]@host`), sensitive query parameters (`token`, `api_key`, `auth`, `code`, etc.), and active secret values (`>= 6` chars).
   - `curl` stderr error messages pass through `redact.redact_text` before invoking callbacks.
2. **Persistent History (`history.lua`, `0600` `postman_history.json`)**:
   - When `history.redact_secrets = true` (default), `history.add` extracts secrets from the request (`auth` including flat `token`/`username`/`password`/`value`/`key` fields regardless of length, URL userinfo/query, sensitive headers, JSON/urlencoded/formdata bodies) and merges them with `env.get_secret_values()`.
   - Structured `auth` credentials, `Cookie` / `Set-Cookie` values, `Authorization` / `X-API-Key` headers, URL userinfo/query params, and JSON/form secret fields are replaced with `"[REDACTED]"`.
3. **Redacted Replay Guard (`ui/browser.lua`, `ui/response_viewer.lua`)**:
   - Replaying a redacted history entry (`<CR>` / `r` in History Browser) or re-running a redacted snapshot (`r` in Response Viewer) detects `[REDACTED]` markers and **blocks automatic execution**, opening the request in Request Studio instead with a warning so credentials can be re-entered or replaced with `{{var}}` templates.
