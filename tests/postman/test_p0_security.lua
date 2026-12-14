-- P0 Security Tests:
-- 0600 permissions & redacted history, zero plaintext secrets in vim.notify,
-- zero execution of imported Postman event scripts / $(...) payloads,
-- and rejection of malicious URLs & CRLF headers.

local h = dofile("tests/postman/harness.lua")
local ctx = h.setup_isolation({ redirect_history = true })

local config = require("postman.config")
local env = require("postman.env")
local history = require("postman.history")
local runner = require("postman.runner")
local parser = require("postman.parser")
local collection = require("postman.collection")
local validate = require("postman.utils.validate")

ctx.redirect_history()

local server = h.start_mock_server()

local function exec_sync(req, opts)
  opts = opts or {}
  local done = false
  local got_resp, got_err
  opts.callback = function(resp, err)
    got_resp = resp
    got_err = err
    done = true
  end
  runner.execute(req, opts)
  local ok = vim.wait(opts.wait_ms or 5000, function()
    return done
  end, 10)
  h.assert_true(ok, "runner.execute timed out")
  return got_resp, got_err
end

h.describe("P0 Security: history 0600 permissions & redaction", function()
  h.after_each(function()
    config.reset()
    ctx.redirect_history()
    env.clear_env()
    env.clear_runtime_vars()
    history.clear()
  end)

  h.it("writes postman_history.json with 0600 perms and zero plaintext secrets", function()
    config.setup({ history = { file = ctx.history_file, redact_secrets = true, enabled = true } })
    history.clear()

    local secret_bearer = "bearer-top-secret-9988"
    local secret_apikey = "apikey-top-secret-7766"
    local secret_user = "alice_secret_user"
    local secret_pass = "pw_secret_998877"
    local secret_var = "env-secret-value-5544"
    local secret_cookie = "cookie-secret-val-3322"

    env.set_var("my_secret_token", secret_var, { scope = "runtime", secret = true, silent = true })
    env.set_var("base_url", server.http_url, { scope = "runtime", silent = true })

    local resp, err = exec_sync({
      name = "Secret Echo",
      method = "POST",
      url = string.format(
        "http://%s:%s@127.0.0.1:%d/echo?api_key=%s&token=%s",
        secret_user,
        secret_pass,
        server.http_port,
        secret_apikey,
        secret_var
      ),
      headers = {
        Authorization = "Bearer " .. secret_bearer,
        Cookie = "sid=" .. secret_cookie,
        ["X-API-Key"] = secret_apikey,
        ["Content-Type"] = "application/json",
      },
      body_mode = "json",
      body = string.format('{"password":"%s","note":"hello %s"}', secret_pass, secret_var),
    }, { silent = true })

    h.assert_nil(err)
    h.assert_eq(resp.status_code, 200)

    local st = vim.uv.fs_stat(ctx.history_file)
    h.assert_not_nil(st, "history file must exist")
    h.assert_eq(st.mode % 512, 384, "history file permissions must be 0600 (384)")

    local fh = io.open(ctx.history_file, "r")
    h.assert_not_nil(fh)
    local raw_json = fh:read("*a")
    fh:close()

    for _, secret in ipairs({
      secret_bearer,
      secret_apikey,
      secret_user,
      secret_pass,
      secret_var,
      secret_cookie,
    }) do
      h.assert_false(raw_json:find(secret, 1, true) ~= nil, "plaintext secret leaked into history: " .. secret)
    end
    h.assert_match(raw_json, "%[REDACTED%]")
  end)
end)

h.describe("P0 Security: zero plaintext secrets in vim.notify", function()
  h.after_each(function()
    env.clear_env()
    env.clear_runtime_vars()
  end)

  h.it("masks secrets across set_var, apply_extractions/extract_from_json, and runner.execute", function()
    local captured = {}
    local orig_notify = vim.notify
    vim.notify = function(msg)
      table.insert(captured, tostring(msg))
    end

    local ok_run, err_run = pcall(function()
      local sec_1 = "notify-secret-token-112233"
      local sec_2 = "extracted-secret-jwt-445566"
      local sec_3 = "url-secret-apikey-778899"

      env.set_var("api_token", sec_1, { scope = "runtime", secret = true })
      env.extract_from_json(string.format('{"data":{"access_token":"%s"}}', sec_2), "data.access_token", "access_token")
      env.apply_extractions({
        { path = "data.access_token", var = "refresh_token", scope = "runtime" },
      }, string.format('{"data":{"access_token":"%s"}}', sec_2), { silent = false })

      exec_sync({
        name = "Notify Secret URL",
        method = "GET",
        url = string.format("%s/echo?api_key=%s&token=%s", server.http_url, sec_3, sec_1),
        headers = { Authorization = "Bearer " .. sec_1 },
      }, { silent = false })

      local all_msgs = table.concat(captured, "\n")
      h.assert_false(all_msgs:find(sec_1, 1, true) ~= nil, "sec_1 leaked in vim.notify")
      h.assert_false(all_msgs:find(sec_2, 1, true) ~= nil, "sec_2 leaked in vim.notify")
      h.assert_false(all_msgs:find(sec_3, 1, true) ~= nil, "sec_3 leaked in vim.notify")
    end)

    vim.notify = orig_notify
    h.assert_true(ok_run, tostring(err_run))
  end)
end)

h.describe("P0 Security: no script or shell execution, and malicious input rejection", function()
  h.it("never executes Postman event scripts or $(...) shell payloads", function()
    local pwn_marker_1 = ctx.state_dir .. "/pwn_event.marker"
    local pwn_marker_2 = ctx.state_dir .. "/pwn_shell.marker"
    local col_path = ctx.state_dir .. "/malicious.postman_collection.json"

    local col_data = {
      info = { name = "Untrusted", schema = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json" },
      event = {
        { listen = "prerequest", script = { exec = { string.format("os.execute('touch %s')", pwn_marker_1) } } },
        { listen = "test", script = { exec = { string.format("vim.fn.system('touch %s')", pwn_marker_1) } } },
      },
      item = {
        {
          name = "Shell Payload Request",
          event = {
            { listen = "prerequest", script = { exec = { string.format("touch %s", pwn_marker_1) } } },
          },
          request = {
            method = "POST",
            url = server.http_url .. "/echo?q=$(touch+" .. pwn_marker_2 .. ")",
            header = {
              { key = "X-Payload", value = "$(touch " .. pwn_marker_2 .. ")" },
            },
            body = {
              mode = "raw",
              raw = "$(touch " .. pwn_marker_2 .. "); `touch " .. pwn_marker_2 .. "`",
            },
          },
        },
      },
    }

    validate.write_secure_file(col_path, vim.json.encode(col_data), { force = true })
    local ok_load = collection.load_collection(col_path)
    h.assert_true(ok_load)

    local col = collection.get_active()
    h.assert_eq(#col.requests, 1)
    -- Event metadata preserved passively
    h.assert_not_nil(col.requests[1].raw_item.event)

    local resp, err = exec_sync(col.requests[1], { silent = true })
    h.assert_nil(err)
    h.assert_eq(resp.status_code, 200)

    h.assert_nil(vim.uv.fs_stat(pwn_marker_1), "Postman event script executed!")
    h.assert_nil(vim.uv.fs_stat(pwn_marker_2), "Shell $(...) payload executed!")

    -- Round-trip v2.1 preserves event without running
    local exported = parser.to_postman_v21(col)
    h.assert_not_nil(exported.event)
    h.assert_nil(vim.uv.fs_stat(pwn_marker_1))
  end)

  h.it("rejects malicious URLs and CRLF headers in runner.execute", function()
    local bad_urls = {
      "file:///etc/passwd",
      "-K /etc/passwd",
      "http://x\r\nBad: 1",
      "ftp://127.0.0.1/test",
    }
    for _, u in ipairs(bad_urls) do
      local resp, err = exec_sync({
        name = "Bad URL",
        method = "GET",
        url = u,
      }, { silent = true })
      h.assert_nil(resp, "should reject URL: " .. u)
      h.assert_not_nil(err, "should return error for URL: " .. u)
    end

    local resp_hdr, err_hdr = exec_sync({
      name = "CRLF Header",
      method = "GET",
      url = server.http_url .. "/echo",
      headers = { ["X-Evil"] = "foo\r\nInjected: bar" },
    }, { silent = true })
    h.assert_nil(resp_hdr)
    h.assert_not_nil(err_hdr)
  end)
end)

local ok = h.summary()
server.stop()
ctx.assert_no_globals()
ctx.cleanup()
os.exit(ok and 0 or 1)
