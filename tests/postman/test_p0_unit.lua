-- P0 Unit Tests for core lua/postman modules:
-- config, validate, redact, json, treesitter, auth, parser, env, collection, history.

local h = dofile("tests/postman/harness.lua")
local ctx = h.setup_isolation({ redirect_history = true })

local config = require("postman.config")
local validate = require("postman.utils.validate")
local redact = require("postman.utils.redact")
local json = require("postman.utils.json")
local ts = require("postman.utils.treesitter")
local auth = require("postman.auth")
local parser = require("postman.parser")
local env = require("postman.env")
local collection = require("postman.collection")
local history = require("postman.history")

ctx.redirect_history()

h.describe("P0 Unit: config", function()
  h.after_each(function()
    config.reset()
    ctx.redirect_history()
  end)

  h.it("provides secure defaults (tls.insecure = false)", function()
    config.reset()
    local cfg = config.get()
    h.assert_eq(cfg.tls.insecure, false)
    h.assert_eq(cfg.timeout, 30)
    h.assert_eq(cfg.history.redact_secrets, true)
    h.assert_eq(cfg.keymaps.enabled, true)
    h.assert_eq(cfg.keymaps.prefix, "<leader>p")
  end)

  h.it("supports legacy flat opts (insecure, timeout)", function()
    local cfg = config.setup({ insecure = true, timeout = 12 })
    h.assert_eq(cfg.tls.insecure, true)
    h.assert_eq(cfg.timeout, 12)
  end)
end)

h.describe("P0 Unit: validate", function()
  h.it("validates HTTP methods against strict whitelist", function()
    for _, m in ipairs({ "get", "POST", " put ", "Patch", "DELETE", "HEAD", "options" }) do
      local norm, err = validate.method(m)
      h.assert_not_nil(norm, "method " .. m)
      h.assert_nil(err)
    end
    for _, bad in ipairs({ "", "TRACE", "CONNECT", "GET /", 123 }) do
      local norm, err = validate.method(bad)
      h.assert_nil(norm)
      h.assert_not_nil(err)
    end
  end)

  h.it("validates URLs, auto-prefixes http://, and rejects bad schemes/injection", function()
    local u1, e1 = validate.url("localhost:8080/api?a=1")
    h.assert_eq(u1, "http://localhost:8080/api?a=1")
    h.assert_nil(e1)

    local u2 = validate.url("HTTPS://example.com/v1")
    h.assert_eq(u2, "https://example.com/v1")

    local bad_urls = {
      "",
      "   ",
      "file:///etc/passwd",
      "ftp://example.com/a",
      "gopher://127.0.0.1:70/_",
      "javascript:alert(1)",
      "http://example.com\r\nBad: 1",
      "http://example.com/a b",
      "-K",
    }
    for _, bad in ipairs(bad_urls) do
      local res, err = validate.url(bad)
      h.assert_nil(res, "should reject URL: " .. bad)
      h.assert_not_nil(err)
    end
  end)

  h.it("rejects CRLF, NUL, and invalid header names", function()
    local ok1 = validate.header("X-Custom_Header.1", "abc\t123")
    h.assert_true(ok1)

    local bad_headers = {
      { "", "val" },
      { "Bad Name", "val" },
      { "X-Test\r\n", "val" },
      { "X-Test", "val\r\nInjected: 1" },
      { "X-Test", "val\nInjected: 1" },
      { "X-Test", "val\0nul" },
    }
    for _, pair in ipairs(bad_headers) do
      local ok, err = validate.header(pair[1], pair[2])
      h.assert_false(ok)
      h.assert_not_nil(err)
    end
  end)

  h.it("enforces safe_path traversal, readability, and overwrite checks", function()
    local base = ctx.state_dir .. "/safe_base"
    vim.fn.mkdir(base, "p")
    local sample = base .. "/sample.json"
    local ok_w = validate.write_secure_file(sample, '{"ok":true}', { force = true })
    h.assert_true(ok_w)

    local p_ok = validate.safe_path("sample.json", { base_dir = base, check_readable = true })
    h.assert_not_nil(p_ok)

    local p_esc, esc_err = validate.safe_path("../../etc/passwd", { base_dir = base })
    h.assert_nil(p_esc)
    h.assert_match(esc_err, "escapes")

    local p_nul = validate.safe_path(base .. "/bad\0name")
    h.assert_nil(p_nul)

    local p_ov, ov_err = validate.safe_path(sample, { no_overwrite = true })
    h.assert_nil(p_ov)
    h.assert_match(ov_err, "already exists")
  end)

  h.it("encodes ordered x-www-form-urlencoded pairs preserving order and duplicates", function()
    local encoded = validate.encode_urlencoded_pairs({
      { key = "b", value = "one&two=three", enabled = true },
      { key = "skip", value = "ignored", enabled = false },
      { key = "a", value = "first+val", enabled = true },
      { key = "a", value = "second val", enabled = true },
    })
    h.assert_eq(encoded, "b=one%26two%3Dthree&a=first%2Bval&a=second%20val")
  end)
end)

h.describe("P0 Unit: redact", function()
  h.it("detects sensitive keys case-insensitively", function()
    for _, k in ipairs({ "Authorization", "x-api-key", "Cookie", "Set-Cookie", "password", "client_secret" }) do
      h.assert_true(redact.is_sensitive_key(k), k)
    end
    for _, k in ipairs({ "Content-Type", "Accept", "User-Agent", "X-Request-Id" }) do
      h.assert_false(redact.is_sensitive_key(k), k)
    end
  end)

  h.it("redacts URL userinfo, sensitive query params, headers, and bodies", function()
    local red_u = redact.redact_url("https://alice:pw1234@api.test/v1?token=secret99&page=2", { "mysecretval" })
    h.assert_not_match(red_u, "alice")
    h.assert_not_match(red_u, "pw1234")
    h.assert_not_match(red_u, "secret99")
    h.assert_match(red_u, "%[REDACTED%]")
    h.assert_match(red_u, "page=2")

    local red_h = redact.redact_headers({
      Authorization = "Bearer tok_123456",
      ["X-API-Key"] = "key_abcdef",
      Accept = "application/json",
    })
    h.assert_eq(red_h.Authorization, "[REDACTED]")
    h.assert_eq(red_h["X-API-Key"], "[REDACTED]")
    h.assert_eq(red_h.Accept, "application/json")

    local red_b =
      redact.redact_body('{"user":"alice","password":"mypassword","access_token":"tok_xyz"}', "application/json")
    h.assert_not_match(red_b, "mypassword")
    h.assert_not_match(red_b, "tok_xyz")
    h.assert_match(red_b, '"user":"alice"')
  end)

  h.it("enforces >= 6-char secret threshold so short values do not corrupt JSON", function()
    local payload = '{"ok":true,"count":1,"status":"ok","secret":"supersecret99"}'
    local out = redact.redact_secret_values(payload, { "1", "true", "ok", "12345", "supersecret99" })
    h.assert_match(out, '"ok":true')
    h.assert_match(out, '"count":1')
    h.assert_match(out, '"status":"ok"')
    h.assert_not_match(out, "supersecret99")
    h.assert_match(out, "%[REDACTED%]")
  end)
end)

h.describe("P0 Unit: json & treesitter", function()
  h.it("pretty-prints JSON preserving order and extracts JSONPath", function()
    local formatted, ok, err = json.pretty_format('{"z":1,"a":[{"token":"tok_abc"}]}')
    h.assert_true(ok)
    h.assert_nil(err)
    local z_pos = formatted:find('"z"', 1, true)
    local a_pos = formatted:find('"a"', 1, true)
    h.assert_true(z_pos < a_pos)

    local _, ok_big, err_big = json.pretty_format('{"a":1}', { max_bytes = 3 })
    h.assert_false(ok_big)
    h.assert_match(err_big, "exceeds max_bytes")

    local val, xerr = json.extract_path(formatted, "a[0].token")
    h.assert_nil(xerr)
    h.assert_eq(val, "tok_abc")

    local val1 = json.extract_path(formatted, "a[1].token", { one_based = true })
    h.assert_eq(val1, "tok_abc")
  end)

  h.it("checks Treesitter availability, size threshold, and missing-parser fallback", function()
    local has_json = ts.is_available("json")
    h.assert_true(has_json)
    local has_missing = ts.is_available("nonexistent_lang_xyz")
    h.assert_false(has_missing)

    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '{"ok": true}' })
    local ok_attach = ts.attach(buf, "json", 12)
    h.assert_true(ok_attach)

    local ok_over, err_over = ts.attach(buf, "json", 1024 * 1024)
    h.assert_false(ok_over)
    h.assert_match(err_over, "max_bytes")

    local ok_xml = ts.attach(buf, "nonexistent_lang_xyz", 12)
    h.assert_false(ok_xml)
    ts.detach(buf)
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end)
end)

h.describe("P0 Unit: auth", function()
  h.it("applies Bearer, Basic, and API Key (header & query) with interpolation", function()
    local interp = function(s)
      return (s:gsub("{{tok}}", "my-token"):gsub("{{u}}", "bob"):gsub("{{p}}", "pw"):gsub("{{k}}", "kval"))
    end

    local b_res = auth.apply({ type = "bearer", bearer = { token = "{{tok}}" } }, "http://x.test", {}, interp)
    h.assert_eq(b_res.headers.Authorization, "Bearer my-token")

    local ba_res = auth.apply(
      { type = "basic", basic = { username = "{{u}}", password = "{{p}}" } },
      "http://x.test",
      {},
      interp
    )
    h.assert_eq(ba_res.headers.Authorization, "Basic " .. vim.base64.encode("bob:pw"))

    local kh_res = auth.apply(
      { type = "apikey", apikey = { key = "X-Api", value = "{{k}}", target = "header" } },
      "http://x.test",
      {},
      interp
    )
    h.assert_eq(kh_res.headers["X-Api"], "kval")

    local kq_res = auth.apply(
      { type = "apikey", apikey = { key = "api_key", value = "{{k}}", target = "query" } },
      "http://x.test/p?a=1#frag",
      {},
      interp
    )
    h.assert_eq(kq_res.url, "http://x.test/p?a=1&api_key=kval#frag")
  end)

  h.it("resolves inheritance Request -> Folder -> Collection and stops on noauth", function()
    local col = { auth = { type = "bearer", bearer = { token = "col-tok" } } }
    local f_auth = { auth = { type = "basic", basic = { username = "f", password = "p" } } }
    local f_noauth = { auth = { type = "noauth" } }
    local req_inh = { auth = { type = "inherit" } }

    h.assert_eq(auth.resolve(req_inh, {}, col).type, "bearer")
    h.assert_eq(auth.resolve(req_inh, { f_auth }, col).type, "basic")
    h.assert_eq(auth.resolve(req_inh, { f_auth, f_noauth }, col).type, "noauth")
  end)
end)

h.describe("P0 Unit: parser", function()
  h.it("parses v2.1 collection, JSON raw mapping, unique IDs, and passive events", function()
    local col, err = parser.parse_collection({
      info = { name = "Demo", schema = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" },
      variable = {
        { key = "base_url", value = "http://127.0.0.1:8080" },
        { key = "disabled_var", value = "nope", disabled = true },
      },
      item = {
        {
          name = "Folder A",
          item = {
            {
              name = "Create Item",
              event = { { listen = "prerequest", script = { exec = { "os.execute('echo PWNED')" } } } },
              request = {
                method = "POST",
                url = {
                  raw = "{{base_url}}/items?a=1",
                  query = {
                    { key = "a", value = "1" },
                    { key = "b", value = "2", disabled = true },
                  },
                },
                header = {
                  { key = "X-Test", value = "1" },
                  { key = "X-Off", value = "2", disabled = true },
                },
                body = {
                  mode = "raw",
                  raw = '{"x":1}',
                  options = { raw = { language = "json" } },
                },
              },
            },
            {
              name = "Create Item",
              request = {
                method = "POST",
                url = "{{base_url}}/items?a=1",
                body = { mode = "raw", raw = "plain text" },
              },
            },
          },
        },
      },
    })

    h.assert_nil(err)
    h.assert_not_nil(col)
    h.assert_eq(col.name, "Demo")
    h.assert_eq(col.variables.base_url, "http://127.0.0.1:8080")
    h.assert_nil(col.variables.disabled_var)
    h.assert_eq(#col.requests, 2)
    h.assert_ne(col.requests[1].id, col.requests[2].id)
    h.assert_eq(col.requests[1].body_mode, "json")
    h.assert_eq(col.requests[2].body_mode, "raw")
    h.assert_eq(col.requests[1].folder, "Folder A")
    h.assert_eq(#col.requests[1].header_list, 2)
    h.assert_eq(col.requests[1].header_list[2].enabled, false)
    h.assert_not_nil(col.requests[1].raw_item.event)
  end)
end)

h.describe("P0 Unit: env, collection, history", function()
  h.before_each(function()
    env.clear_env()
    env.clear_runtime_vars()
    env.set_collection_vars({})
  end)

  h.it("enforces variable precedence (runtime > environment > collection) and cycle guard", function()
    env.set_collection_vars({ host = "col.test", shared = "from-col" })
    env.set_var("host", "env.test", { scope = "env", silent = true })
    h.assert_eq(env.get_var("host"), "env.test")
    h.assert_eq(env.get_var("shared"), "from-col")

    env.set_var("host", "rt.test", { scope = "runtime", silent = true })
    h.assert_eq(env.get_var("host"), "rt.test")

    env.set_var("a", "{{b}}", { scope = "runtime", silent = true })
    env.set_var("b", "{{a}}", { scope = "runtime", silent = true })
    local out = env.interpolate("start-{{a}}-end")
    h.assert_true(type(out) == "string")

    env.set_var("short_secret", "12345", { scope = "runtime", secret = true, silent = true })
    env.set_var("api_token", "real_secret_token_99", { scope = "runtime", secret = true, silent = true })
    local secrets = env.get_secret_values()
    h.assert_contains(secrets, "real_secret_token_99")
    for _, s in ipairs(secrets) do
      h.assert_true(#s >= 6)
    end
  end)

  h.it("discovers collections via pruned vim.fs.dir and keeps tree<->requests synced", function()
    local d = ctx.state_dir .. "/disc"
    vim.fn.mkdir(d .. "/sub", "p")
    vim.fn.mkdir(d .. "/node_modules/pkg", "p")
    vim.fn.mkdir(d .. "/.git/hooks", "p")

    validate.write_secure_file(
      d .. "/sub/api.postman_collection.json",
      '{"info":{"name":"Sub"},"item":[]}',
      { force = true }
    )
    validate.write_secure_file(
      d .. "/node_modules/pkg/skip.postman_collection.json",
      '{"info":{"name":"Skip"},"item":[]}',
      { force = true }
    )
    validate.write_secure_file(
      d .. "/.git/hooks/skip2.postman_collection.json",
      '{"info":{"name":"Skip2"},"item":[]}',
      { force = true }
    )

    local found = collection.find_collections({ root = d, include_home = false })
    h.assert_eq(#found, 1)
    h.assert_match(found[1], "api%.postman_collection%.json$")

    local col = collection.new_collection("Created", d .. "/created.postman_collection.json")
    h.assert_eq(#col.requests, 0)
    local ok_add = collection.add_request({ name = "Ping", method = "GET", url = "http://127.0.0.1/ping" })
    h.assert_true(ok_add)
    h.assert_eq(#col.requests, 1)
    local req_id = col.requests[1].id
    local ok_del = collection.delete_request(req_id)
    h.assert_true(ok_del)
    h.assert_eq(#col.requests, 0)
  end)

  h.it("lazy-loads history, enforces max_entries cap, and builds replay requests", function()
    config.setup({ history = { file = ctx.history_file, max_entries = 3, redact_secrets = true } })
    history.clear()

    for i = 1, 5 do
      history.add({
        name = "Req " .. i,
        method = "POST",
        url = "http://127.0.0.1/r/" .. i,
        raw_url = "{{base}}/r/" .. i,
        headers = { ["Content-Type"] = "application/json" },
        body_mode = "json",
        body = '{"n":' .. i .. "}",
      }, {
        status_code = 200,
        time_duration = "10ms",
        duration_ms = 10,
        body = '{"ok":true}',
      })
    end

    local items = history.list()
    h.assert_eq(#items, 3)
    h.assert_eq(items[1].name, "Req 5")

    local replay = history.to_replay_request(items[1])
    h.assert_eq(replay.method, "POST")
    h.assert_eq(replay.url, "{{base}}/r/5")
    h.assert_eq(replay.body_mode, "json")
  end)
end)

local ok = h.summary()
ctx.assert_no_globals()
ctx.cleanup()
os.exit(ok and 0 or 1)
