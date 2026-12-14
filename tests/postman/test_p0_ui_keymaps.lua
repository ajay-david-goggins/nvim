-- P0 UI Lifecycle, Treesitter, Native Browser Fallback & Keymap Collision Tests.

local h = dofile("tests/postman/harness.lua")
local ctx = h.setup_isolation({ redirect_history = true })

local config = require("postman.config")
local ui = require("postman.ui")
local layout = require("postman.ui.layout")
local response_viewer = require("postman.ui.response_viewer")
local history = require("postman.history")
local collection = require("postman.collection")
local postman = require("postman")

ctx.redirect_history()

local function sample_response(override)
  local base = {
    request_id = "req-1",
    status_code = 200,
    status_line = "HTTP/1.1 200 OK",
    time_duration = "12ms",
    size_formatted = "24 B",
    size_bytes = 24,
    duration_ms = 12,
    content_type = "application/json; charset=utf-8",
    headers_raw = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nSet-Cookie: sid=xyz; Path=/; HttpOnly",
    headers = { ["Content-Type"] = "application/json", ["Set-Cookie"] = "sid=xyz; Path=/; HttpOnly" },
    header_list = {
      { key = "Content-Type", value = "application/json" },
      { key = "Set-Cookie", value = "sid=xyz; Path=/; HttpOnly" },
    },
    cookies = {
      {
        name = "sid",
        value = "xyz",
        domain = "127.0.0.1",
        path = "/",
        http_only = true,
        secure = false,
        same_site = "Lax",
        expires = nil,
      },
    },
    body = '{"hello":"world","n":1}',
    raw_body = '{"hello":"world","n":1}',
    raw_http = 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{"hello":"world","n":1}',
    is_json = true,
    is_binary = false,
    is_truncated = false,
    timeline = {
      dns_ms = 1.1,
      connect_ms = 2.2,
      tls_ms = 0,
      ttfb_ms = 5.5,
      transfer_ms = 1.2,
      total_ms = 10.0,
      redirect_count = 0,
      effective_url = "http://127.0.0.1/test",
      ssl_verify_result = 0,
      tls_verified = false,
      hops = {
        {
          status_line = "HTTP/1.1 200 OK",
          headers = { { key = "Content-Type", value = "application/json" } },
        },
      },
    },
    request = {
      id = "req-1",
      name = "Sample Request",
      method = "GET",
      url = "http://127.0.0.1/test",
      raw_url = "http://127.0.0.1/test",
      headers = { Accept = "application/json" },
      body_mode = "none",
      body = nil,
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

h.describe("P0 UI: adaptive layout, 6 response tabs, Treesitter, E95 & cleanup", function()
  h.after_each(function()
    ui.close_workspace()
    layout.close_all()
    config.reset()
    ctx.redirect_history()
  end)

  h.it("resolves and opens adaptive workspace across 80x24 and 160x45 dimensions", function()
    local narrow = layout.resolve_layout({ layout = "auto", columns = 80, lines = 24 })
    h.assert_eq(narrow.mode, "split-horizontal")
    h.assert_true(narrow.compact)

    local wide = layout.resolve_layout({ layout = "auto", columns = 160, lines = 45 })
    h.assert_eq(wide.mode, "split-vertical")
    h.assert_false(wide.compact)

    vim.o.columns = 80
    vim.o.lines = 24
    local ws_narrow =
      ui.open_workspace({ name = "Narrow", method = "GET", url = "http://127.0.0.1/a" }, sample_response())
    h.assert_true(layout.is_valid_win(ws_narrow.studio.winid))
    h.assert_true(layout.is_valid_win(ws_narrow.response.winid))
    h.assert_eq(vim.bo[ws_narrow.studio.bufnr].buftype, "nofile")
    h.assert_eq(vim.bo[ws_narrow.response.bufnr].buftype, "nofile")
    ui.close_workspace()

    vim.o.columns = 160
    vim.o.lines = 45
    local ws_wide = ui.open_workspace({ name = "Wide", method = "GET", url = "http://127.0.0.1/b" }, sample_response())
    h.assert_true(layout.is_valid_win(ws_wide.studio.winid))
    h.assert_true(layout.is_valid_win(ws_wide.response.winid))
    ui.close_workspace()
  end)

  h.it("switches all 6 Response tabs, keeps Body pure JSON with winbar tabs, and handles TS/missing XML", function()
    local resp = sample_response()
    local bufnr, winid = response_viewer.render(resp, { tab = "body" })
    h.assert_true(layout.is_valid_buf(bufnr))
    h.assert_true(layout.is_valid_win(winid))

    -- [1] Body keeps pure JSON lines (tabs live in winbar)
    local body_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local decoded = vim.json.decode(table.concat(body_lines, "\n"))
    h.assert_eq(decoded, { hello = "world", n = 1 })
    h.assert_eq(vim.bo[bufnr].filetype, "json")
    h.assert_eq(vim.bo[bufnr].buftype, "nofile")
    h.assert_eq(vim.bo[bufnr].modifiable, false)

    local wb = vim.wo[winid].winbar
    h.assert_match(wb, "Body")
    h.assert_match(wb, "Headers")
    h.assert_match(wb, "Cookies")
    h.assert_match(wb, "Timeline")

    -- Switch through remaining 5 tabs
    response_viewer.switch_tab("headers")
    local hdr_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    h.assert_match(hdr_text, "Content%-Type")

    response_viewer.switch_tab("cookies")
    local ck_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    h.assert_match(ck_text, "session_id|sid" == "" and "" or "sid")
    h.assert_match(ck_text, "HttpOnly")

    response_viewer.switch_tab("request")
    local req_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    h.assert_match(req_text, "GET")
    h.assert_match(req_text, "127%.0%.0%.1")

    response_viewer.switch_tab("timeline")
    local tl_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    h.assert_match(tl_text, "DNS")
    h.assert_match(tl_text, "TTFB")

    response_viewer.switch_tab("raw")
    local raw_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    h.assert_match(raw_text, "200 OK")

    -- Missing XML parser falls back gracefully without error
    local xml_resp = sample_response({
      content_type = "application/xml",
      is_json = false,
      body = "<root><item>1</item></root>",
      raw_body = "<root><item>1</item></root>",
    })
    local xml_buf = response_viewer.render(xml_resp, { tab = "body" })
    h.assert_eq(vim.bo[xml_buf].filetype, "xml")
    response_viewer.close()
  end)

  h.it("prevents E95 on reopen and leaves zero orphaned buffers or windows on close", function()
    local base_wins = #vim.api.nvim_list_wins()
    local base_bufs = #vim.api.nvim_list_bufs()

    for _ = 1, 3 do
      local ws = ui.open_workspace(
        { name = "Reopen", method = "POST", url = "http://127.0.0.1/x", body_mode = "json", body = '{"a":1}' },
        sample_response()
      )
      h.assert_true(layout.is_valid_win(ws.studio.winid))
      h.assert_true(layout.is_valid_win(ws.response.winid))
    end

    ui.close_workspace()
    layout.close_all()

    h.assert_eq(#vim.api.nvim_list_wins(), base_wins)
    h.assert_eq(#vim.api.nvim_list_bufs(), base_bufs)
  end)

  h.it("falls back to native browser/history picker when use_telescope=false", function()
    config.setup({ ui = { use_telescope = false }, history = { file = ctx.history_file } })
    local col = collection.new_collection("NativeTest")
    collection.add_request({ name = "Ping", method = "GET", url = "http://127.0.0.1/ping" })
    local b_buf, b_win = ui.open_request_picker(col, { use_telescope = false })
    h.assert_true(layout.is_valid_buf(b_buf))
    h.assert_true(layout.is_valid_win(b_win))
    h.assert_eq(vim.bo[b_buf].buftype, "nofile")
    layout.close_panel("browser")

    history.clear()
    history.add(
      { name = "H1", method = "GET", url = "http://127.0.0.1/h1" },
      { status_code = 200, time_duration = "5ms" }
    )
    local h_buf, h_win = ui.open_history_picker({ use_telescope = false })
    h.assert_true(layout.is_valid_buf(h_buf))
    h.assert_true(layout.is_valid_win(h_win))
    layout.close_panel("browser")
  end)
end)

h.describe("P0 Keymaps: collision safety, custom prefix, and opt-out", function()
  local keymaps = require("postman.keymaps")

  h.after_each(function()
    keymaps.clear()
    pcall(vim.keymap.del, "n", "<leader>pr")
    config.reset()
    ctx.redirect_history()
  end)

  h.it("preserves existing user <leader>pr sentinel mapping and warns on conflict", function()
    local sentinel_called = false
    local sentinel = function()
      sentinel_called = true
    end
    vim.keymap.set("n", "<leader>pr", sentinel, { desc = "User Sentinel Mapping" })

    local notifications = {}
    local orig_notify = vim.notify
    vim.notify = function(msg, level)
      table.insert(notifications, { msg = tostring(msg), level = level })
    end

    local ok_setup, err_setup = pcall(postman.setup, {
      history = { file = ctx.history_file },
      keymaps = { enabled = true, prefix = "<leader>p", warn_on_conflict = true },
    })

    vim.notify = orig_notify
    h.assert_true(ok_setup, tostring(err_setup))

    local mapped = vim.fn.maparg("<leader>pr", "n", false, true)
    h.assert_eq(mapped.callback, sentinel)
    mapped.callback()
    h.assert_true(sentinel_called)

    local conflicts = keymaps.get_conflicts()
    h.assert_true(#conflicts >= 1)
    local warned = false
    for _, n in ipairs(notifications) do
      if n.msg:find("conflict", 1, true) or n.msg:find("already mapped", 1, true) then
        warned = true
      end
    end
    h.assert_true(warned, "expected conflict warning via vim.notify")
  end)

  h.it("supports custom prefix (<leader>a) and keymaps.enabled=false", function()
    postman.setup({
      history = { file = ctx.history_file },
      keymaps = { enabled = true, prefix = "<leader>a" },
    })
    local custom_map = vim.fn.maparg("<leader>ar", "n", false, true)
    h.assert_true(type(custom_map) == "table" and next(custom_map) ~= nil)

    postman.setup({
      history = { file = ctx.history_file },
      keymaps = { enabled = false },
    })
    h.assert_eq(#keymaps.get_registered(), 0)
    local cleared_map = vim.fn.maparg("<leader>ar", "n", false, true)
    h.assert_true(type(cleared_map) ~= "table" or next(cleared_map) == nil)
  end)
end)

local ok = h.summary()
ctx.assert_no_globals()
ctx.cleanup()
os.exit(ok and 0 or 1)
