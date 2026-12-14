-- P1 HTTP Integration Tests using local mock_server.py:
-- multipart/form-data (--form-string @/< literal safety + file upload + bad src rejection),
-- ordered x-www-form-urlencoded, multi-hop -L redirects & final-hop headers/cookies,
-- binary/NUL-byte response handling, token extraction + single-chain next_request_id + cycle guard,
-- and request + mid-chain cancellation.

local h = dofile("tests/postman/harness.lua")
local ctx = h.setup_isolation({ redirect_history = true })

local config = require("postman.config")
local collection = require("postman.collection")
local env = require("postman.env")
local history = require("postman.history")
local runner = require("postman.runner")
local json = require("postman.utils.json")
local validate = require("postman.utils.validate")

ctx.redirect_history()

local server = h.start_mock_server()

local function exec_sync(req, opts)
  opts = opts or {}
  local done = false
  local got_resp, got_err
  opts.silent = true
  opts.callback = function(resp, err)
    got_resp = resp
    got_err = err
    done = true
  end
  local handle = runner.execute(req, opts)
  local ok = vim.wait(opts.wait_ms or 5000, function()
    return done
  end, 10)
  h.assert_true(ok, "runner.execute timed out")
  return got_resp, got_err, handle
end

local function list_postman_temp_files()
  local tmp_dir = vim.fs.dirname(vim.fn.tempname())
  local found = {}
  local iter = vim.fs.dir(tmp_dir)
  if iter then
    for name in iter do
      if name:match("^postman_") then
        found[name] = true
      end
    end
  end
  return found
end

h.describe("P1 HTTP: multipart/form-data & ordered x-www-form-urlencoded", function()
  h.after_each(function()
    config.reset()
    ctx.redirect_history()
    env.clear_env()
    env.clear_runtime_vars()
  end)

  h.it("sends multipart text literally via --form-string (@ and <) and uploads validated files", function()
    local upload_file = ctx.state_dir .. "/upload_sample.txt"
    validate.write_secure_file(upload_file, "hello-multipart-file-content\n", { force = true })
    env.set_var("note_val", "interpolated-note", { scope = "runtime", silent = true })

    local resp, err = exec_sync({
      name = "Multipart Test",
      method = "POST",
      url = server.http_url .. "/echo",
      body_mode = "formdata",
      formdata = {
        { key = "at_literal", value = "@/etc/passwd", type = "text", enabled = true },
        { key = "lt_literal", value = "</etc/passwd", type = "text", enabled = true },
        { key = "interp_note", value = "{{note_val}}", type = "text", enabled = true },
        { key = "disabled_field", value = "skip-me", type = "text", enabled = false },
        { key = "attachment", type = "file", src = upload_file, enabled = true },
      },
    })

    h.assert_nil(err)
    h.assert_eq(resp.status_code, 200)
    local data = json.decode(resp.raw_body)
    h.assert_not_nil(data.form_multipart)
    h.assert_eq(#data.form_multipart, 4)

    local by_name = {}
    for _, part in ipairs(data.form_multipart) do
      by_name[part.name] = part
    end
    h.assert_eq(by_name.at_literal.value, "@/etc/passwd")
    h.assert_true(by_name.at_literal.filename == nil or by_name.at_literal.filename == vim.NIL)
    h.assert_eq(by_name.lt_literal.value, "</etc/passwd")
    h.assert_eq(by_name.interp_note.value, "interpolated-note")
    h.assert_nil(by_name.disabled_field)
    h.assert_eq(by_name.attachment.filename, "upload_sample.txt")
    h.assert_eq(by_name.attachment.value, "hello-multipart-file-content\n")
  end)

  h.it("rejects NUL, semicolon, and unreadable/traversal file src in multipart formdata", function()
    local bad_srcs = {
      ctx.state_dir .. "/bad\0file.txt",
      ctx.state_dir .. "/bad;type=text/plain",
      ctx.state_dir .. "/../../definitely_missing_xyz_12345.txt",
    }
    for _, bad_src in ipairs(bad_srcs) do
      local resp, err = exec_sync({
        name = "Bad Multipart File",
        method = "POST",
        url = server.http_url .. "/echo",
        body_mode = "formdata",
        formdata = {
          { key = "file", type = "file", src = bad_src, enabled = true },
        },
      })
      h.assert_nil(resp, "should reject multipart src: " .. bad_src)
      h.assert_not_nil(err, "should return error for multipart src: " .. bad_src)
    end
  end)

  h.it("sends ordered x-www-form-urlencoded preserving interpolation, order, and duplicate keys", function()
    env.set_var("k_dyn", "dup", { scope = "runtime", silent = true })
    env.set_var("v_dyn", "val&1=2", { scope = "runtime", silent = true })

    local resp, err = exec_sync({
      name = "Urlencoded Ordered",
      method = "POST",
      url = server.http_url .. "/echo",
      body_mode = "urlencoded",
      urlencoded = {
        { key = "z_first", value = "1", enabled = true },
        { key = "skip_me", value = "off", enabled = false },
        { key = "{{k_dyn}}", value = "{{v_dyn}}", enabled = true },
        { key = "{{k_dyn}}", value = "second val", enabled = true },
      },
    })

    h.assert_nil(err)
    h.assert_eq(resp.status_code, 200)
    local data = json.decode(resp.raw_body)
    h.assert_eq(data.form_urlencoded, {
      { "z_first", "1" },
      { "dup", "val&1=2" },
      { "dup", "second val" },
    })
  end)
end)

h.describe("P1 HTTP: multi-hop -L redirects & binary/NUL response handling", function()
  h.after_each(function()
    config.reset()
    ctx.redirect_history()
  end)

  h.it("records all redirect hops in timeline.hops while keeping final-hop headers & cookies", function()
    local resp, err = exec_sync({
      name = "Three Hop Redirect",
      method = "GET",
      url = server.http_url .. "/redirect/2",
    })
    h.assert_nil(err)
    h.assert_eq(resp.status_code, 200)
    h.assert_eq(resp.timeline.redirect_count, 2)
    h.assert_eq(#resp.timeline.hops, 3)
    h.assert_match(resp.timeline.effective_url, "/redirect/final$")
    h.assert_eq(resp.headers["X-Redirect-Hop"], "final")

    local resp_ck, err_ck = exec_sync({
      name = "Redirect Cookie Isolation",
      method = "GET",
      url = server.http_url .. "/redirect/cookie-hop",
    })
    h.assert_nil(err_ck)
    h.assert_eq(resp_ck.status_code, 200)
    h.assert_eq(resp_ck.timeline.redirect_count, 1)
    h.assert_eq(#resp_ck.timeline.hops, 2)
    h.assert_eq(resp_ck.headers["X-Final-Only"], "final-ok")
    h.assert_nil(resp_ck.headers["X-Intermediate-Only"])
    h.assert_eq(#resp_ck.cookies, 1)
    h.assert_eq(resp_ck.cookies[1].name, "final_session")
    h.assert_eq(resp_ck.cookies[1].value, "ok_val")
    h.assert_eq(resp_ck.cookies[1].http_only, true)
  end)

  h.it("detects binary/NUL-byte responses and produces safe hex summary without NUL bytes", function()
    local resp, err = exec_sync({
      name = "Binary Payload",
      method = "GET",
      url = server.http_url .. "/binary",
    })
    h.assert_nil(err)
    h.assert_eq(resp.status_code, 200)
    h.assert_true(resp.is_binary)
    h.assert_nil(resp.body:find("%z"), "display body must not contain NUL bytes")
    h.assert_match(resp.body, "Binary Payload")
    h.assert_match(resp.body, "Hex Preview")
    h.assert_not_nil(resp.raw_body:find("%z"), "raw_body should preserve exact binary payload")

    -- Verify buffer insertion succeeds cleanly without NUL crash
    local tmp_buf = vim.api.nvim_create_buf(false, true)
    local ok_set =
      pcall(vim.api.nvim_buf_set_lines, tmp_buf, 0, -1, false, vim.split(resp.body, "\n", { plain = true }))
    h.assert_true(ok_set)
    pcall(vim.api.nvim_buf_delete, tmp_buf, { force = true })
  end)
end)

h.describe("P1 HTTP: token extraction, single-chain next_request_id & cycle guard", function()
  h.before_each(function()
    collection.set_active(nil, nil)
    env.clear_env()
    env.clear_runtime_vars()
  end)

  h.after_each(function()
    collection.set_active(nil, nil)
    env.clear_env()
    env.clear_runtime_vars()
  end)

  h.it("extracts token from /login and chains into /profile via next_request_id", function()
    local col = collection.new_collection("ChainSuite")
    local req_profile = collection.create_request({
      name = "Profile",
      method = "GET",
      url = server.http_url .. "/profile",
      auth = { type = "bearer", bearer = { token = "{{chain_jwt}}" } },
    })
    local req_login = collection.create_request({
      name = "Login",
      method = "POST",
      url = server.http_url .. "/login",
      extract = {
        { path = "data.token", var = "chain_jwt", scope = "runtime" },
      },
      next_request_id = req_profile.id,
    })

    local done = false
    local final_resp, chain_err, all_responses
    runner.execute_chain(req_login, {
      collection = col,
      resolve_request = collection.get_request,
      silent = true,
    }, function(resp, err, responses)
      final_resp = resp
      chain_err = err
      all_responses = responses
      done = true
    end)

    local ok = vim.wait(5000, function()
      return done
    end, 10)
    h.assert_true(ok, "execute_chain timed out")
    h.assert_nil(chain_err)
    h.assert_not_nil(final_resp)
    h.assert_eq(#all_responses, 2)
    h.assert_eq(all_responses[1].status_code, 200)
    h.assert_eq(final_resp.status_code, 200)

    local prof_json = json.decode(final_resp.raw_body)
    h.assert_eq(prof_json.ok, true)
    h.assert_eq(prof_json.user, "alice")
    h.assert_eq(env.get_var("chain_jwt"), "mock-jwt-token-987654321")
  end)

  h.it("guards against request chain cycles and max_hops overflow", function()
    local col = collection.new_collection("CycleSuite")
    local req_a = collection.create_request({
      id = "chain-a",
      name = "Step A",
      method = "GET",
      url = server.http_url .. "/echo?step=a",
      next_request_id = "chain-b",
    })
    collection.create_request({
      id = "chain-b",
      name = "Step B",
      method = "GET",
      url = server.http_url .. "/echo?step=b",
      next_request_id = "chain-a",
    })

    local done = false
    local got_resp, got_err, got_list
    runner.execute_chain(req_a, {
      collection = col,
      resolve_request = collection.get_request,
      silent = true,
    }, function(resp, err, responses)
      got_resp = resp
      got_err = err
      got_list = responses
      done = true
    end)

    local ok = vim.wait(5000, function()
      return done
    end, 10)
    h.assert_true(ok, "cycle chain timed out")
    h.assert_nil(got_resp)
    h.assert_match(tostring(got_err), "cycle")
    h.assert_eq(#got_list, 2)
  end)
end)

h.describe("P1 HTTP: request & mid-chain cancellation", function()
  h.before_each(function()
    config.setup({ history = { file = ctx.history_file, enabled = true, redact_secrets = true } })
    history.clear()
    env.clear_runtime_vars()
  end)

  h.after_each(function()
    runner.cancel()
    config.reset()
    ctx.redirect_history()
    env.clear_runtime_vars()
  end)

  h.it(
    "cancels slow request cleanly, blocks stale last_response/history/extraction/callback, and cleans temp files",
    function()
      local tmp_before = list_postman_temp_files()
      local sentinel_resp = { status_code = 299, body = "sentinel" }
      runner.last_response = sentinel_resp

      local cb_called = false
      local handle = runner.execute({
        name = "Slow Cancelled Request",
        method = "GET",
        url = server.http_url .. "/delay?ms=3000",
        extract = { { path = "delayed_ms", var = "should_not_exist", scope = "runtime" } },
      }, {
        silent = true,
        callback = function()
          cb_called = true
        end,
      })

      vim.wait(80, function()
        return false
      end, 10)

      local t0 = vim.uv.hrtime()
      local cancelled = handle.cancel()
      local cancel_ms = (vim.uv.hrtime() - t0) / 1e6

      h.assert_true(cancelled)
      h.assert_true(cancel_ms < 500, "cancel() took too long: " .. cancel_ms)

      -- Wait past normal short window to ensure no late callback fires
      vim.wait(300, function()
        return false
      end, 10)

      h.assert_false(cb_called, "cancelled request callback must not fire")
      h.assert_eq(runner.get_last_response(), sentinel_resp)
      h.assert_eq(#history.list(), 0)
      h.assert_nil(env.get_var("should_not_exist"))
      h.assert_eq(list_postman_temp_files(), tmp_before, "temp files leaked after cancel")
    end
  )

  h.it("aborts multi-step chain mid-flight when cancelled during step 1", function()
    local tmp_before = list_postman_temp_files()
    local col = collection.new_collection("CancelChain")
    local step2 = collection.create_request({
      id = "cancel-step-2",
      name = "Step 2",
      method = "GET",
      url = server.http_url .. "/echo?ran=step2",
    })
    local step1 = collection.create_request({
      id = "cancel-step-1",
      name = "Step 1 Slow",
      method = "GET",
      url = server.http_url .. "/delay?ms=2000",
      next_request_id = step2.id,
    })

    local cb_called = false
    local handle = runner.execute_chain(step1, {
      collection = col,
      resolve_request = collection.get_request,
      silent = true,
    }, function()
      cb_called = true
    end)

    vim.wait(80, function()
      return false
    end, 10)
    local ok_cancel = handle.cancel()
    h.assert_true(ok_cancel)

    vim.wait(300, function()
      return false
    end, 10)
    h.assert_false(cb_called)
    h.assert_eq(#history.list(), 0)
    h.assert_eq(list_postman_temp_files(), tmp_before)
  end)
end)

local ok = h.summary()
server.stop()
ctx.assert_no_globals()
ctx.cleanup()
os.exit(ok and 0 or 1)
