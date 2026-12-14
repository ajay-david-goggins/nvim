# Posting TUI HTTP Client for Neovim

A native Neovim Lua recreation of the **Posting** terminal HTTP client (`darrenburns/posting`), integrated alongside your existing Neovim configuration and `lua/postman/` features.

---

## Opening & Closing

| Action | Keymap / Command |
| :--- | :--- |
| Toggle Posting TUI | `<leader>P` (Space + Shift+P) or `:PostingToggle` |
| Open Posting TUI | `:Posting` |
| Close Posting TUI | `q` (in Normal mode inside Posting) or `:PostingClose` |
| Health Check | `:checkhealth posting` |

---

## Keyboard Shortcuts

### Panel Navigation & Standard Keys
- `Ctrl+W h` / `l` / `j` / `k` — Focus **Sidebar** / **URL Bar** / **Response** / **Request** (preserving each panel's cursor position).
- `Ctrl+W w` — Cycle through visible Posting panels.
- `Ctrl+H` / `Ctrl+J` in Insert mode — Standard Backspace / Enter (Newline).
- `:q` / `:q!` / `<leader>qq` / `q` — Close Posting completely and restore your previous tab, splits, and cursor.

### Global Posting Shortcuts (Normal, Insert, & Visual modes inside Posting)
| Shortcut | Action |
| :--- | :--- |
| `Alt+J` / `Alt+Enter` / `F5` | Send HTTP request |
| `Esc` | Cancel in-flight request (Normal) |
| `Alt+S` | Save active request as `.posting.yaml` |
| `Alt+N` / `Alt+W` | Open new request tab / Close active request tab |
| `gt` / `gT` | Next / Previous request tab (Normal) |
| `Alt+O` | **Jump Mode** — overlay single-letter focus badges (`S`, `L`, `M`, `Q`–`U`, `A`/`D`/`F`/`G`) |
| `Alt+P` | **Command Palette** — switch layout (`stacked` / `side_by_side`), import/export, Postman tools |
| `Alt+H` / `Alt+L` | Toggle Collection Sidebar / Focus URL Bar |
| `Alt+T` | Open **searchable** HTTP Method picker |
| `Alt+[` / `Alt+]` | Previous / Next sub-tab (works in Normal, Insert, & Visual) |
| `Alt+Z` / `<leader>zi` / `<leader>zo` | Expand / Zoom in / Zoom out active panel |
| `Alt+V` | Variables Manager (add/delete/reveal session & env variables) |
| `F3` / `F4` | Open Body in Floating Pager / Floating Editor |
| `F1` | Show Help & Shortcuts modal |

### Sidebar (`Requests` & `History`)
- `<CR>` — Open request or expand/collapse folder
- `<Tab>` — Switch between `Requests` and `History`
- `a` / `A` — New request / New folder
- `r` / `d` / `c` — Rename / Delete / Duplicate request

### Request Panel (`Headers`, `Body`, `Path`, `Query`, `Auth`, `Info`, `Options`)
- `[` / `]` — Previous / Next sub-tab
- `a` — Add row (opens a **searchable header picker** on `Headers` where you can filter or type a custom name)
- `e` / `<CR>` — Edit **both Key and Value** (or toggle option)
- `K` / `V` — Edit **Key only** / **Value only**
### Mnemonic `<leader>p*` Shortcuts (Inside Posting)
- **Request Tabs (`<leader>pq`):** `h` (Headers), `b` (Body), `p` (Path), `q` (Query), `a` (Auth), `i` (Info), `o` (Options)
- **Response Tabs (`<leader>ps`):** `b` (Body), `h` (Headers), `c` (Cookies), `t` (Trace)
- **Actions (`<leader>p`):** `u` (URL), `m` (Method), `r` (Run/Send), `w` (Write/Save), `n` (New tab), `c` (Close tab), `x` (Extract var), `e` (Environment), `v` (Variables), `l` (Layout), `b` (Sidebar), `p` (Palette), `j` (Jump Mode), `h` (Help)

### Strict Editing Mode Rules
- **Insert & Visual modes** are strictly enabled **only** in the **URL Bar** and **Request Body (`raw` mode)**.
- **Sidebar**, **Response**, and structured tables lock `v`/`V`/`<C-v>` and raw insert keys so you never accidentally edit UI chrome or leak into background buffers.
- `m` / `t` — Cycle Body mode (`none`/`raw`/`form`/`urlencoded`) or Auth type / Body `Content-Type`

- `d` / `Alt+R` — Delete row / Enable-Disable row

### Response Panel (`Body`, `Headers`, `Cookies`, `Trace`)
- `[` / `]` — Previous / Next sub-tab
- `/` — Filter JSON response with `jq`
- `p` — Toggle Pretty / Raw JSON
- `y` — Copy response body to system clipboard
- `x` — Extract JSON field into a session variable (`${VAR}`)

---

## Storage & Interoperability
- **Requests:** Saved as `.posting.yaml` files in `.posting/` (or `stdpath("data")/posting/default`). Switch collection folders anytime via `Alt+P` -> `Collection: switch / open folder`.
- **Multiple Environments:** Discovers `.env`, `*.env`, and `*.postman_environment.json` files. Create, edit, and switch environments via `Alt+P` -> `Environment: ...`. Supports `${VAR}`, `$VAR`, `${$uuid}`, and `${$timestamp}`.
- **Import / Export (via `Alt+P` Command Palette):**
  - Paste a `curl` command directly into the URL bar or via Command Palette
  - Copy active request as `curl`
  - Import & Export **Postman v2.1 JSON** collections
  - Import **OpenAPI JSON** specs & Export to **`.http`** files
