-- P0 HTTP/HTTPS Integration & Non-Blocking Async Tests using mock_server.py.

local h = dofile("tests/postman/harness.lua")
local ctx = h.setup_isolation({ redirect_history = true })

local config = require("postman.config")
local runner = require("postman.runner")
local env = require("postman.env")
local json = require("postman.utils.json")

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
  h.assert_true(ok, "timed out waiting for runner.execute")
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

h.describe("P0 HTTP: methods, params, headers, auth, JSON body", function()
  h.after_each(function()
    config.reset()
    ctx.redirect_history()
    env.clear_env()
    env.clear_runtime_vars()
  end)

  h.it("executes all 7 HTTP methods (GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS)", function()
    for _, method in ipairs({ "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS" }) do
      local resp, err = exec_sync({
        name = "Method " .. method,
        method = method,
        url = server.http_url .. "/echo",
      })
      h.assert_nil(err, method)
      h.assert_not_nil(resp, method)
      h.assert_eq(resp.status_code, 200, method)
      if method ~= "HEAD" then
        local data = json.decode(resp.raw_body)
        h.assert_eq(data.method, method)
      end
    end
  end)

  h.it("sends query params, custom headers, and JSON body", function()
    local resp, err = exec_sync({
      name = "JSON Echo",
      method = "POST",
      url = server.http_url .. "/echo",
      query_params = {
        { key = "page", value = "2", enabled = true },
        { key = "tag", value = "a&b", enabled = true },
        { key = "off", value = "skip", enabled = false },
      },
      header_list = {
        { key = "X-Custom", value = "hello-world", enabled = true },
        { key = "X-Disabled", value = "nope", enabled = false },
      },
      body_mode = "json",
      body = '{"hello":"nvim","num":42}',
    })
    h.assert_nil(err)
    h.assert_eq(resp.status_code, 200)
    local data = json.decode(resp.raw_body)
    h.assert_eq(data.query_list, { { "page", "2" }, { "tag", "a&b" } })
    h.assert_eq(data.headers["x-custom"], "hello-world")
    h.assert_nil(data.headers["x-disabled"])
    h.assert_eq(data.body_json, { hello = "nvim", num = 42 })
  end)

  h.it("executes Bearer, Basic, and API Key (header & query) auth requests", function()
    local r_bearer, e_bearer = exec_sync({
      method = "GET",
      url = server.http_url .. "/auth/bearer?expected=tok-abc-123",
      auth = { type = "bearer", bearer = { token = "tok-abc-123" } },
    })
    h.assert_nil(e_bearer)
    h.assert_eq(r_bearer.status_code, 200)

    local r_basic, e_basic = exec_sync({
      method = "GET",
      url = server.http_url .. "/auth/basic?username=alice&password=pw1",
      auth = { type = "basic", basic = { username = "alice", password = "pw1" } },
    })
    h.assert_nil(e_basic)
    h.assert_eq(r_basic.status_code, 200)

    local r_kh, e_kh = exec_sync({
      method = "GET",
      url = server.http_url .. "/auth/apikey-header?expected=key-hdr-1",
      auth = { type = "apikey", apikey = { key = "X-API-Key", value = "key-hdr-1", target = "header" } },
    })
    h.assert_nil(e_kh)
    h.assert_eq(r_kh.status_code, 200)

    local r_kq, e_kq = exec_sync({
      method = "GET",
      url = server.http_url .. "/auth/apikey-query?expected=key-qry-1",
      auth = { type = "apikey", apikey = { key = "api_key", value = "key-qry-1", target = "query" } },
    })
    h.assert_nil(e_kq)
    h.assert_eq(r_kq.status_code, 200)
  end)
end)

h.describe("P0 HTTP: TLS verification default-on vs insecure/ca_cert", function()
  h.after_each(function()
    config.reset()
    ctx.redirect_history()
  end)

  h.it("rejects self-signed HTTPS by default and succeeds with insecure=true or ca_cert", function()
    if not server.https_url then
      return
    end

    config.setup({ tls = { insecure = false, ca_cert = nil }, history = { file = ctx.history_file } })
    local r_fail, e_fail = exec_sync({
      method = "GET",
      url = server.https_url .. "/echo",
    })
    h.assert_nil(r_fail)
    h.assert_not_nil(e_fail)

    local r_insec, e_insec = exec_sync({
      method = "GET",
      url = server.https_url .. "/echo",
      insecure = true,
    })
    h.assert_nil(e_insec)
    h.assert_eq(r_insec.status_code, 200)
    h.assert_eq(r_insec.timeline.tls_verified, false)

    if server.cert_path then
      config.setup({ tls = { insecure = false, ca_cert = server.cert_path }, history = { file = ctx.history_file } })
      local r_ca, e_ca = exec_sync({
        method = "GET",
        url = server.https_url .. "/echo",
      })
      h.assert_nil(e_ca)
      h.assert_eq(r_ca.status_code, 200)
      h.assert_eq(r_ca.timeline.tls_verified, true)
    end
  end)
end)

h.describe("P0 HTTP: cookies, timeline, raw_http, and async non-blocking timer", function()
  h.it("parses multiple Set-Cookie headers, timeline metrics, and raw_http", function()
    local resp_ck, err_ck = exec_sync({
      method = "GET",
      url = server.http_url .. "/cookies/set",
    })
    h.assert_nil(err_ck)
    h.assert_eq(resp_ck.status_code, 200)
    h.assert_eq(#resp_ck.cookies, 3)
    h.assert_eq(resp_ck.cookies[1].name, "session_id")
    h.assert_eq(resp_ck.cookies[1].http_only, true)
    h.assert_eq(resp_ck.cookies[1].secure, true)
    h.assert_eq(resp_ck.cookies[1].same_site, "Strict")

    local resp_red, err_red = exec_sync({
      method = "GET",
      url = server.http_url .. "/redirect/1",
    })
    h.assert_nil(err_red)
    h.assert_eq(resp_red.status_code, 200)
    h.assert_eq(resp_red.timeline.redirect_count, 1)
    h.assert_true(resp_red.timeline.total_ms >= 0)
    h.assert_true(#resp_red.timeline.hops >= 2)
    h.assert_match(resp_red.raw_http, "302")
    h.assert_match(resp_red.raw_http, "200")
  end)

  h.it("executes slow request asynchronously without blocking event loop and cleans temp files", function()
    local tmp_before = list_postman_temp_files()

    local done = false
    local got_resp, got_err
    local tick_times = {}
    local timer = vim.uv.new_timer()
    local t_start = vim.uv.hrtime()

    timer:start(50, 50, function()
      table.insert(tick_times, (vim.uv.hrtime() - t_start) / 1e6)
    end)

    runner.execute({
      name = "Slow Delay",
      method = "GET",
      url = server.http_url .. "/delay?ms=1200",
    }, {
      silent = true,
      callback = function(resp, err)
        got_resp = resp
        got_err = err
        done = true
      end,
    })

    local ok = vim.wait(5000, function()
      return done
    end, 10)

    timer:stop()
    timer:close()

    h.assert_true(ok, "slow request timed out")
    h.assert_nil(got_err)
    h.assert_eq(got_resp.status_code, 200)
    h.assert_true(#tick_times >= 15, "expected >= 15 50ms timer ticks during 1200ms request, got " .. #tick_times)

    local max_jitter = 0
    for i = 2, #tick_times do
      local delta = tick_times[i] - tick_times[i - 1]
      local jitter = math.abs(delta - 50)
      if jitter > max_jitter then
        max_jitter = jitter
      end
    end
    h.assert_true(max_jitter < 30, string.format("timer jitter %.2f ms exceeded 30ms", max_jitter))

    -- Allow scheduled cleanup to settle if any
    vim.wait(50, function()
      return false
    end, 10)
    local tmp_after = list_postman_temp_files()
    h.assert_eq(tmp_after, tmp_before, "temp files leaked after runner completion")
  end)
end)

local ok = h.summary()
server.stop()
ctx.assert_no_globals()
ctx.cleanup()
os.exit(ok and 0 or 1)
