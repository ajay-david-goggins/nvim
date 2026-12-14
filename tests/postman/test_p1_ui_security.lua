-- P1 UI, Layouts, Keymaps & Security Tests:
-- Configurable layouts & cycle_layout with zero orphaned windows/buffers,
-- Request Builder 5 body modes, JSON diagnostics, @extract/@next, save & duplicate,
-- Response Viewer 6 winbar tabs, Cookies table, truncated raw_body search, JSONPath masking & env guard,
-- Browser CRUD, History filter & redacted replay guard, Variable Manager mask/reveal/0600 save,
-- and P1 keymaps collision safety.

local h = dofile("tests/postman/harness.lua")
local ctx = h.setup_isolation({ redirect_history = true })

local config = require("postman.config")
local collection = require("postman.collection")
local env = require("postman.env")
local history = require("postman.history")
local ui = require("postman.ui")
local layout = require("postman.ui.layout")
local request_builder = require("postman.ui.request_builder")
local response_viewer = require("postman.ui.response_viewer")
local browser = require("postman.ui.browser")
local keymaps = require("postman.keymaps")
local validate = require("postman.utils.validate")
local postman = require("postman")

ctx.redirect_history()

local function sample_response(override)
  local base = {
    request_id = "p1-resp-1",
    status_code = 200,
    status_line = "HTTP/1.1 200 OK",
    time_duration = "18ms",
    size_formatted = "128 B",
    size_bytes = 128,
    duration_ms = 18,
    content_type = "application/json; charset=utf-8",
    headers_raw = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nSet-Cookie: sid=tok99; Path=/; HttpOnly",
    headers = { ["Content-Type"] = "application/json", ["Set-Cookie"] = "sid=tok99; Path=/; HttpOnly" },
    header_list = {
      { key = "Content-Type", value = "application/json" },
      { key = "Set-Cookie", value = "sid=tok99; Path=/; HttpOnly" },
    },
    cookies = {
      {
        name = "sid",
        value = "tok99",
        domain = "127.0.0.1",
        path = "/",
        http_only = true,
        secure = true,
        same_site = "Strict",
        expires = "Wed, 21 Oct 2037 07:28:00 GMT",
      },
    },
    body = '{"data":{"access_token":"secret-jwt-token-887766","user":"alice"}}',
    raw_body = '{"data":{"access_token":"secret-jwt-token-887766","user":"alice"}}',
    raw_http = 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{"data":{"access_token":"secret-jwt-token-887766","user":"alice"}}',
    is_json = true,
    is_binary = false,
    is_truncated = false,
    timeline = {
      dns_ms = 1.0,
      connect_ms = 2.0,
      tls_ms = 0,
      ttfb_ms = 10.0,
      transfer_ms = 5.0,
      total_ms = 18.0,
      redirect_count = 1,
      effective_url = "http://127.0.0.1/final",
      ssl_verify_result = 0,
      tls_verified = true,
      hops = {
        { status_line = "HTTP/1.1 302 Found", headers = { { key = "Location", value = "/final" } } },
        { status_line = "HTTP/1.1 200 OK", headers = { { key = "Content-Type", value = "application/json" } } },
      },
    },
    request = {
      id = "req-1",
      name = "Sample",
      method = "GET",
      url = "http://127.0.0.1/final",
      raw_url = "http://127.0.0.1/final",
      headers = { Accept = "application/json" },
      body_mode = "none",
      tls_insecure = false,
    },
    timestamp = "12:00:00",
    date = "2026-12-13",
  }
  if override then
    return vim.tbl_deep_extend("force", base, override)
  end
  return base
end

local function trigger_buf_keymap(bufnr, lhs)
  for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if map.lhs == lhs or map.lhs == vim.api.nvim_replace_termcodes(lhs, true, true, true) then
      if type(map.callback) == "function" then
        map.callback()
        return true
      end
    end
  end
  return false
end

h.describe("P1 UI: Configurable Layouts, cycle_layout & Zero Orphaned Buffers/Windows", function()
  h.after_each(function()
    ui.close_workspace()
    layout.close_all()
    config.reset()
    ctx.redirect_history()
  end)

  h.it("switches across all 5 layouts, cycles cleanly without E95, and leaves zero orphans on close", function()
    local base_wins = #vim.api.nvim_list_wins()
    local base_bufs = #vim.api.nvim_list_bufs()

    vim.o.columns = 160
    vim.o.lines = 45

    local req = { name = "LayoutTest", method = "GET", url = "http://127.0.0.1/ping" }
    local resp = sample_response()

    local ws = ui.open_workspace(req, resp, { layout = "auto" })
    h.assert_true(layout.is_valid_win(ws.studio.winid))
    h.assert_true(layout.is_valid_win(ws.response.winid))

    for _, mode in ipairs({ "split-vertical", "split-horizontal", "float", "compact", "auto" }) do
      local ok_sw, res = ui.switch_layout(mode)
      h.assert_true(ok_sw, mode)
      h.assert_eq(layout.get_layout(), mode)
      local sp = layout.get_panel("studio")
      local rp = layout.get_panel("response")
      h.assert_true(layout.is_valid_win(sp and sp.winid), "studio win invalid in " .. mode)
      h.assert_true(layout.is_valid_win(rp and rp.winid), "response win invalid in " .. mode)
      if mode == "float" then
        h.assert_eq(vim.api.nvim_win_get_config(sp.winid).relative, "editor")
        h.assert_eq(vim.api.nvim_win_get_config(rp.winid).relative, "editor")
      end
      h.assert_not_nil(res)
    end

    -- Cycle through all 5 layouts while workspace is open
    local seen_order = {}
    local orig_notify = vim.notify
    vim.notify = function() end
    for _ = 1, 5 do
      local next_l = ui.cycle_layout()
      table.insert(seen_order, next_l)
    end
    vim.notify = orig_notify
    h.assert_eq(seen_order, { "split-vertical", "split-horizontal", "float", "compact", "auto" })

    ui.close_workspace()
    layout.close_all()
    h.assert_eq(#vim.api.nvim_list_wins(), base_wins)
    h.assert_eq(#vim.api.nvim_list_bufs(), base_bufs)
  end)
end)

h.describe("P1 UI: Request Builder 5 Body Modes, Diagnostics, Directives, Save & Duplicate", function()
  h.after_each(function()
    layout.close_all()
    collection.set_active(nil, nil)
    config.reset()
    ctx.redirect_history()
  end)

  h.it("supports none/raw/json/urlencoded/formdata, JSON diagnostics, @extract/@next, save & duplicate", function()
    local col = collection.new_collection("StudioCRUD")
    local orig_req = collection.create_request({
      name = "Studio Target",
      method = "POST",
      url = "http://127.0.0.1/echo",
      body_mode = "json",
      body = '{"broken": ',
    })

    local bufnr, winid = request_builder.open(orig_req)
    h.assert_true(layout.is_valid_buf(bufnr))
    h.assert_true(layout.is_valid_win(winid))

    -- Broken JSON triggers diagnostic
    local diags_bad = vim.diagnostic.get(bufnr)
    h.assert_true(#diags_bad >= 1, "expected JSON diagnostic for broken JSON")
    h.assert_eq(diags_bad[1].source, "postman-json")

    -- Valid JSON with unquoted {{var}} template clears diagnostics
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local _, pos = request_builder.parse_buffer(bufnr)
    vim.api.nvim_buf_set_lines(bufnr, pos.body_start_line, -1, false, { '{"count": {{my_num}}, "ok": true}' })
    request_builder.validate_json_diagnostics(bufnr)
    h.assert_eq(#vim.diagnostic.get(bufnr), 0)

    -- @extract and @next directives
    request_builder.add_extract_rule(
      bufnr,
      { path = "data.token", var = "api_tok", scope = "env", confirm_persist = true }
    )
    request_builder.set_next_request(bufnr, "next-req-99")
    local parsed_json = request_builder.parse_buffer(bufnr)
    h.assert_eq(parsed_json.body_mode, "json")
    h.assert_eq(
      parsed_json.extract,
      { { path = "data.token", var = "api_tok", scope = "env", confirm_persist = true } }
    )
    h.assert_eq(parsed_json.next_request_id, "next-req-99")

    -- Switch across remaining 4 body modes
    request_builder.set_body_mode(bufnr, "urlencoded")
    local _, p_url = request_builder.parse_buffer(bufnr)
    vim.api.nvim_buf_set_lines(bufnr, p_url.body_start_line, -1, false, { "a=1", "a=2", "# disabled: b=3" })
    local parsed_url = request_builder.parse_buffer(bufnr)
    h.assert_eq(parsed_url.body_mode, "urlencoded")
    h.assert_eq(#parsed_url.urlencoded, 3)
    local by_key = {}
    for _, item in ipairs(parsed_url.urlencoded) do
      by_key[item.key] = by_key[item.key] or {}
      table.insert(by_key[item.key], item)
    end
    h.assert_eq(#by_key.a, 2)
    h.assert_eq(by_key.a[1].enabled, true)
    h.assert_eq(by_key.b[1].enabled, false)

    request_builder.set_body_mode(bufnr, "formdata")
    local _, p_fd = request_builder.parse_buffer(bufnr)
    vim.api.nvim_buf_set_lines(bufnr, p_fd.body_start_line, -1, false, {
      "text: field1=hello",
      "file: upload=/tmp/sample.txt",
    })
    local parsed_fd = request_builder.parse_buffer(bufnr)
    h.assert_eq(parsed_fd.body_mode, "formdata")
    h.assert_eq(parsed_fd.formdata[1].type, "text")
    h.assert_eq(parsed_fd.formdata[2].type, "file")
    h.assert_eq(parsed_fd.formdata[2].src, "/tmp/sample.txt")

    request_builder.set_body_mode(bufnr, "raw")
    local _, p_raw = request_builder.parse_buffer(bufnr)
    vim.api.nvim_buf_set_lines(bufnr, p_raw.body_start_line, -1, false, { "plain raw text" })
    local parsed_raw = request_builder.parse_buffer(bufnr)
    h.assert_eq(parsed_raw.body_mode, "raw")
    h.assert_eq(parsed_raw.body, "plain raw text")

    request_builder.set_body_mode(bufnr, "none")
    local parsed_none = request_builder.parse_buffer(bufnr)
    h.assert_eq(parsed_none.body_mode, "none")
    h.assert_nil(parsed_none.body)

    -- Save & duplicate into active collection
    local orig_notify = vim.notify
    vim.notify = function() end
    local saved, serr = request_builder.save(bufnr)
    h.assert_nil(serr)
    h.assert_eq(saved.id, orig_req.id)
    h.assert_eq(saved.body_mode, "none")

    local dup, derr = request_builder.duplicate(bufnr)
    vim.notify = orig_notify
    h.assert_nil(derr)
    h.assert_ne(dup.id, orig_req.id)
    h.assert_eq(#col.requests, 2)

    request_builder.close()
  end)

  h.it("clears @next and @extract directives without resurrecting stale values on save()", function()
    local col = collection.new_collection("ClearDirectives")
    local orig_req = collection.create_request({
      name = "Clearable Req",
      method = "POST",
      url = "http://127.0.0.1/login",
      body_mode = "json",
      body = '{"ok":true}',
      extract = { { path = "data.token", var = "old_tok", scope = "runtime" } },
      next_request_id = "old-next-id",
    })

    local bufnr = request_builder.open(orig_req)
    local before_parse = request_builder.parse_buffer(bufnr)
    h.assert_eq(#before_parse.extract, 1)
    h.assert_eq(before_parse.next_request_id, "old-next-id")

    request_builder.set_next_request(bufnr, nil)
    request_builder.set_extractions(bufnr, {})

    local after_clear = request_builder.parse_buffer(bufnr)
    h.assert_eq(after_clear.extract, {})
    h.assert_nil(after_clear.next_request_id)

    local orig_notify = vim.notify
    vim.notify = function() end
    local saved, serr = request_builder.save(bufnr)
    vim.notify = orig_notify
    h.assert_nil(serr)
    h.assert_eq(saved.extract, {})
    h.assert_nil(saved.next_request_id)
    h.assert_eq(collection.get_request(orig_req.id).extract, {})
    h.assert_nil(collection.get_request(orig_req.id).next_request_id)

    request_builder.close()
  end)
end)

h.describe("P1 UI: Response Viewer Tabs, Truncated Search & JSONPath Inspector Guard", function()
  h.after_each(function()
    response_viewer.close()
    layout.close_all()
    env.clear_env()
    env.clear_runtime_vars()
    config.reset()
    ctx.redirect_history()
  end)

  h.it("renders 6 winbar tabs, structured Cookies table, and searches across truncated raw_body", function()
    local prefix = string.rep("x", 100)
    local large_raw = prefix .. '{"data":{"secret_key":"deep-secret-value-1122","marker":"FIND_ME_IN_RAW"}}'
    local resp = sample_response({
      body = prefix,
      raw_body = large_raw,
      size_bytes = #large_raw,
      is_truncated = true,
      is_json = false,
      content_type = "text/plain",
    })

    local bufnr, winid = response_viewer.render(resp, { tab = "body" })
    h.assert_true(layout.is_valid_buf(bufnr))
    local wb = vim.wo[winid].winbar
    for _, tab_label in ipairs({ "Body", "Headers", "Cookies", "Request", "Timeline", "Raw" }) do
      h.assert_match(wb, tab_label)
    end
    h.assert_match(wb, "Truncated")

    -- Search hit only in truncated tail of raw_body
    local s_raw = response_viewer.search("FIND_ME_IN_RAW", { resp = resp, silent = true })
    h.assert_eq(s_raw.truncated, true)
    h.assert_eq(s_raw.total_matches, 1)
    h.assert_eq(#s_raw.buffer_matches, 0)
    h.assert_eq(#s_raw.raw_matches, 1)

    -- Search hit in buffer preview
    local s_buf = response_viewer.search("xxxx", { resp = resp, silent = true })
    h.assert_true(#s_buf.buffer_matches >= 1)

    -- Compact raw_body vs pretty-printed buffer: total_matches >= #buffer_matches > 0
    local compact_raw = '{"alpha":1,"beta":{"gamma":"ok"}}'
    local pretty_resp = sample_response({
      body = compact_raw,
      raw_body = compact_raw,
      size_bytes = #compact_raw,
      is_json = true,
      is_truncated = false,
      content_type = "application/json",
    })
    response_viewer.render(pretty_resp, { tab = "body" })
    local s_pretty_only = response_viewer.search('"gamma": "ok"', { resp = pretty_resp, silent = true })
    h.assert_true(#s_pretty_only.buffer_matches > 0)
    h.assert_true(s_pretty_only.total_matches >= #s_pretty_only.buffer_matches)

    -- Cookies structured table
    response_viewer.switch_tab("cookies")
    local ck_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    h.assert_match(ck_text, "Name%s+|%s+Value%s+|%s+Domain")
    h.assert_match(ck_text, "sid%s+|%s+tok99")
    h.assert_match(ck_text, "Strict")
  end)

  h.it("masks sensitive JSONPath results, enforces env persistence guard, and toggles reveal in inspector", function()
    local env_path = ctx.state_dir .. "/inspector.postman_environment.json"
    validate.write_secure_file(env_path, vim.json.encode({ name = "InspectorEnv", values = {} }), { force = true })
    local orig_notify = vim.notify
    vim.notify = function() end
    env.load_env(env_path)
    vim.notify = orig_notify

    local resp = sample_response()

    -- Masked by default for secret key
    local q_masked = response_viewer.query_jsonpath("data.access_token", { resp = resp })
    h.assert_true(q_masked.ok)
    h.assert_true(q_masked.secret)
    h.assert_true(q_masked.masked)
    h.assert_false(q_masked.display:find("secret-jwt-token-887766", 1, true) ~= nil)

    -- Refused env persistence without confirm_persist
    local q_refused = response_viewer.query_jsonpath("data.access_token", {
      resp = resp,
      save_var = { var = "access_token", scope = "env" },
    })
    h.assert_false(q_refused.ok)
    h.assert_false(q_refused.saved)
    h.assert_match(tostring(q_refused.err), "confirmation")

    -- Confirmed env persistence succeeds with 0600 file
    local q_saved = response_viewer.query_jsonpath("data.access_token", {
      resp = resp,
      save_var = { var = "access_token", scope = "env", confirm_persist = true },
    })
    h.assert_true(q_saved.ok)
    h.assert_true(q_saved.saved)
    local st = vim.uv.fs_stat(env_path)
    h.assert_eq(st.mode % 512, 384)

    -- Open interactive inspector float & toggle reveal via keymap 'R'
    response_viewer.open_jsonpath_inspector(resp, "data.access_token")
    local panel = layout.get_panel("jsonpath")
    h.assert_not_nil(panel)
    h.assert_true(layout.is_valid_buf(panel.bufnr))

    local hidden_text = table.concat(vim.api.nvim_buf_get_lines(panel.bufnr, 0, -1, false), "\n")
    h.assert_false(hidden_text:find("secret-jwt-token-887766", 1, true) ~= nil)

    h.assert_true(trigger_buf_keymap(panel.bufnr, "R"))
    panel = layout.get_panel("jsonpath")
    local revealed_text = table.concat(vim.api.nvim_buf_get_lines(panel.bufnr, 0, -1, false), "\n")
    h.assert_contains(revealed_text, "secret-jwt-token-887766")

    h.assert_true(trigger_buf_keymap(panel.bufnr, "q"))
    h.assert_nil(layout.get_panel("jsonpath"))

    -- Intermediate sensitive segment (`data.secret.value`) with non-sensitive target var (`my_var`)
    local nested_resp = sample_response({
      body = '{"data":{"secret":{"value":"nested_secret_987654"}}}',
      raw_body = '{"data":{"secret":{"value":"nested_secret_987654"}}}',
    })
    local q_nested = response_viewer.query_jsonpath("data.secret.value", { resp = nested_resp })
    h.assert_true(q_nested.ok)
    h.assert_true(q_nested.secret)
    h.assert_true(q_nested.masked)
    h.assert_false(tostring(q_nested.display):find("nested_secret_987654", 1, true) ~= nil)
    h.assert_false(tostring(q_nested.value):find("nested_secret_987654", 1, true) ~= nil)

    local q_nested_refused = response_viewer.query_jsonpath("data.secret.value", {
      resp = nested_resp,
      save_var = { var = "my_var", scope = "env" },
    })
    h.assert_false(q_nested_refused.ok)
    h.assert_false(q_nested_refused.saved)
    h.assert_match(tostring(q_nested_refused.err), "confirmation")
  end)
end)

h.describe("P1 UI: Browser CRUD, History Replay Guard & Variable Manager Mask/Reveal/Save", function()
  h.after_each(function()
    layout.close_all()
    collection.set_active(nil, nil)
    env.clear_env()
    env.clear_runtime_vars()
    history.clear()
    config.reset()
    ctx.redirect_history()
  end)

  h.it("supports Browser CRUD keymaps and History redacted-replay protection", function()
    config.setup({ ui = { use_telescope = false }, history = { file = ctx.history_file, redact_secrets = true } })
    local col = collection.new_collection("BrowserCRUD")
    collection.create_folder("Folder1")
    collection.create_request({ name = "Ping", method = "GET", url = "http://127.0.0.1/ping" })

    local b_buf = ui.open_request_picker(col, { use_telescope = false })
    h.assert_true(layout.is_valid_buf(b_buf))
    local b_lines = vim.api.nvim_buf_get_lines(b_buf, 0, -1, false)
    local joined = table.concat(b_lines, "\n")
    h.assert_contains(joined, "[Folder] Folder1")
    h.assert_contains(joined, "Ping")

    -- Move cursor to request line and trigger 'D' duplicate
    for i, line in ipairs(b_lines) do
      if line:find("Ping", 1, true) then
        vim.api.nvim_win_set_cursor(layout.get_panel("browser").winid, { i, 0 })
        break
      end
    end
    local orig_notify = vim.notify
    vim.notify = function() end
    h.assert_true(trigger_buf_keymap(b_buf, "D"))
    vim.notify = orig_notify
    h.assert_eq(#col.requests, 2)
    h.assert_eq(col.requests[2].name, "Ping (Copy)")
    layout.close_panel("browser")

    -- History browser with filter & redacted replay opening Studio instead of executing
    history.clear()
    local sec_entry = history.add({
      name = "Secret Login",
      method = "POST",
      url = "http://127.0.0.1/login",
      headers = { Authorization = "Bearer top-secret-tok-1234" },
    }, { status_code = 200, time_duration = "9ms", duration_ms = 9 })
    history.add({
      name = "Public Get",
      method = "GET",
      url = "http://127.0.0.1/public",
    }, { status_code = 404, time_duration = "4ms", duration_ms = 4 })

    local h_buf = ui.open_history_picker({
      use_telescope = false,
      filter = { method = "POST", status_class = "2xx" },
    })
    h.assert_true(layout.is_valid_buf(h_buf))
    local h_text = table.concat(vim.api.nvim_buf_get_lines(h_buf, 0, -1, false), "\n")
    h.assert_contains(h_text, "Secret Login")
    h.assert_false(h_text:find("Public Get", 1, true) ~= nil)
    layout.close_panel("browser")

    local studio_opened_req = nil
    local executed = false
    browser.configure({
      on_open_studio = function(r)
        studio_opened_req = r
      end,
      on_execute = function()
        executed = true
      end,
    })

    local notes = {}
    vim.notify = function(msg)
      table.insert(notes, tostring(msg))
    end
    browser.replay_history_entry(sec_entry)
    vim.notify = orig_notify

    h.assert_false(executed, "redacted history entry must NOT auto-execute")
    h.assert_not_nil(studio_opened_req, "redacted history entry should open in Studio")
    h.assert_match(table.concat(notes, "\n"), "redacted")
  end)

  h.it("masks secrets by default in Variable Manager, toggles reveal, and saves env with 0600", function()
    local env_path = ctx.state_dir .. "/varmgr.postman_environment.json"
    validate.write_secure_file(
      env_path,
      vim.json.encode({ name = "VarMgrEnv", values = { { key = "base_host", value = "127.0.0.1", enabled = true } } }),
      { force = true }
    )

    local orig_notify = vim.notify
    vim.notify = function() end
    env.load_env(env_path)
    env.set_var("api_secret_key", "my-super-secret-9988", "env", { secret = true, silent = true })
    vim.notify = orig_notify

    -- Default lines mask secret
    local default_lines = browser.build_variable_manager_lines({ scope = "environment" })
    local default_text = table.concat(default_lines, "\n")
    h.assert_contains(default_text, "127.0.0.1")
    h.assert_contains(default_text, "••••••")
    h.assert_false(default_text:find("my-super-secret-9988", 1, true) ~= nil)

    local vbuf = browser.manage_variables({ scope = "environment" })
    h.assert_true(layout.is_valid_buf(vbuf))

    -- Toggle reveal all ('R')
    h.assert_true(trigger_buf_keymap(vbuf, "R"))
    local rev_text = table.concat(vim.api.nvim_buf_get_lines(vbuf, 0, -1, false), "\n")
    h.assert_contains(rev_text, "my-super-secret-9988")

    -- Toggle back to masked
    h.assert_true(trigger_buf_keymap(vbuf, "R"))
    local remasked_text = table.concat(vim.api.nvim_buf_get_lines(vbuf, 0, -1, false), "\n")
    h.assert_false(remasked_text:find("my-super-secret-9988", 1, true) ~= nil)

    -- Save env ('S') with 0600
    vim.notify = function() end
    h.assert_true(trigger_buf_keymap(vbuf, "S"))
    vim.notify = orig_notify
    local st = vim.uv.fs_stat(env_path)
    h.assert_eq(st.mode % 512, 384)

    h.assert_true(trigger_buf_keymap(vbuf, "q"))
    h.assert_nil(layout.get_panel("variables"))
  end)
end)

h.describe("P1 Keymaps: Collision Safety for P1 Bindings", function()
  h.after_each(function()
    keymaps.clear()
    pcall(vim.keymap.del, "n", "<leader>pW")
    pcall(vim.keymap.del, "n", "<leader>pC")
    pcall(vim.keymap.del, "n", "<leader>pL")
    config.reset()
    ctx.redirect_history()
  end)

  h.it("never overwrites pre-existing user mappings on P1 actions and reports conflicts", function()
    local s_w, s_c, s_l = false, false, false
    local fn_w = function()
      s_w = true
    end
    local fn_c = function()
      s_c = true
    end
    local fn_l = function()
      s_l = true
    end

    vim.keymap.set("n", "<leader>pW", fn_w, { desc = "User Workspace Sentinel" })
    vim.keymap.set("n", "<leader>pC", fn_c, { desc = "User Cancel Sentinel" })
    vim.keymap.set("n", "<leader>pL", fn_l, { desc = "User Layout Sentinel" })

    local notes = {}
    local orig_notify = vim.notify
    vim.notify = function(msg)
      table.insert(notes, tostring(msg))
    end
    postman.setup({
      history = { file = ctx.history_file },
      keymaps = {
        enabled = true,
        prefix = "<leader>p",
        warn_on_conflict = true,
        bindings = {
          switch_layout = "L",
        },
      },
    })
    vim.notify = orig_notify

    local mw = vim.fn.maparg("<leader>pW", "n", false, true)
    local mc = vim.fn.maparg("<leader>pC", "n", false, true)
    local ml = vim.fn.maparg("<leader>pL", "n", false, true)

    h.assert_eq(mw.callback, fn_w)
    h.assert_eq(mc.callback, fn_c)
    h.assert_eq(ml.callback, fn_l)
    mw.callback()
    mc.callback()
    ml.callback()
    h.assert_true(s_w and s_c and s_l)

    local conflicts = keymaps.get_conflicts()
    h.assert_true(#conflicts >= 3)
  end)
end)

local ok = h.summary()
ctx.assert_no_globals()
ctx.cleanup()
os.exit(ok and 0 or 1)
