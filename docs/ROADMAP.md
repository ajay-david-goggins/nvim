# Future Development Roadmap (Deferred P2 Features)

All **P0 (Core)** and **P1 (Advanced)** milestones for `lua/postman/` are implemented and verified.  
The **P2** capabilities listed below are **explicitly deferred** from the current release and documented here as planned future work so none are left half-implemented or unsafe.

---

## Deferred P2 Feature Scope

### 1. OAuth 2.0 Flows (Interactive & Automated)
- **Planned Scope**:
  - Authorization Code + PKCE (opening browser + ephemeral `127.0.0.1` loopback callback server via `vim.uv.new_tcp()`), Client Credentials, and automatic refresh-token rotation.
  - Preservation and execution of Postman `auth.type == "oauth2"` configurations (currently preserved passively in `PostmanAuth.raw`).
- **Why Deferred**: Requires loopback HTTP callback lifecycle management, PKCE state/nonce verification, token expiry tracking, and secure encrypted/keychain or `0600` token cache design.
- **Security Considerations**: Strict redirect URI validation (`127.0.0.1` / `localhost` only), `state` CSRF verification, zero token logging in `vim.notify`/history, and explicit user consent before caching refresh tokens on disk.

### 2. Pre-Request & Post-Response Scripting Sandbox
- **Planned Scope**:
  - Sandboxed execution of pre-request setup and post-response assertions/test checks (including opt-in `pm.environment` / `pm.variables` / `pm.test` compatibility).
- **Why Deferred**: Imported Postman `event` (`prerequest` and `test`) blocks come from untrusted third-party collections and often rely on Node/Postman JS APIs. Automatically executing arbitrary collection scripts poses a critical Remote Code Execution (RCE) risk.
- **Security Considerations**:
  - Imported `event` blocks remain **100% passive** today (`parser.lua` preserves them without execution).
  - Any future runner MUST require explicit per-collection/per-workspace trust opt-in, execute inside an isolated capability-restricted sandbox (with zero filesystem, `os.execute`, `io.popen`, `vim.system`, or unconstrained `vim.api` access), and enforce strict CPU/memory/timeout limits.

### 3. Collection Runner & Batch Execution
- **Planned Scope**:
  - Multi-request sequential or bounded-concurrency batch execution across a whole folder or collection, with per-request pass/fail summary reports, configurable inter-request delays, stop-on-error options, and batch abort controls.
- **Current P1 Boundary**: P1 intentionally provides only **single-link request chaining** (`# @next <request_id>` / `runner.execute_chain()` with cycle & `max_hops` guards), not batch collection execution.
- **Why Deferred**: Requires a dedicated batch job scheduler, aggregated summary UI panel, and bounded concurrency/rate-limiting controls so large collections do not saturate file descriptors or remote APIs.

### 4. Data-Driven Requests (CSV & JSON Iteration Sets)
- **Planned Scope**:
  - Loading external CSV or JSON dataset arrays and executing a request or collection run once per row, binding row fields into a temporary per-iteration variable scope (`iteration > runtime > environment > collection`).
- **Why Deferred**: Depends directly on the **Collection Runner (#3)** and requires streaming/bounded dataset parsing plus per-iteration result aggregation and secret redaction.

### 5. OpenAPI / Swagger Specification Import
- **Planned Scope**:
  - Importing OpenAPI `3.0` / `3.1` and Swagger `2.0` (JSON and YAML) specifications into canonical `PostmanCollection` trees, generating folders by tag, base URL variables, auth definitions, and example request bodies/parameters.
- **Why Deferred**: Requires `$ref` resolution (including cycle-guarded JSON Pointer resolution), optional YAML parsing without adding mandatory external dependencies, and schema-to-example synthesis.

### 6. Advanced cURL & `.http` Multi-Request Runner Workflows
- **Planned Scope**:
  - Bi-directional `curl` command parsing/import into `PostmanRequest` objects and "Copy as cURL" export (with secret masking option).
  - Executing multi-request `.http` / `.rest` files directly inside normal Neovim buffers (supporting `###` request separators, file-level `@var = value` declarations, `rest-client`/`http-client.env.json` interop, and inline virtual-text status indicators).
- **Current P1 Boundary**: P1 supports one-way `.http` export (`:PostmanExportHttp` / `collection.export_to_http`) and single-request editing inside the `[Postman Request Studio]` buffer.
- **Why Deferred**: Multi-request `.http` execution requires a full document parser with cursor-scoped request resolution, file-local variable state, and strict `curl` flag-whitelist sanitization when importing raw `curl` commands (rejecting unsafe flags such as `-K`/`--config`, `-o`, `@file` leaks, or shell expansions).
