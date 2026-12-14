-- Performance Benchmarks for lua/postman/:
-- Benchmark 1: Large JSON response formatting + buffer rendering (100 KB, 512 KB, 2 MB).
-- Benchmark 2: 50 consecutive HTTP requests against local mock_server.py.
-- Runs completely isolated in temp XDG_STATE_HOME cleaned up on exit.

local h = dofile("tests/postman/harness.lua")
local ctx = h.setup_isolation({ redirect_history = true })

local config = require("postman.config")
local json = require("postman.utils.json")
local runner = require("postman.runner")
local response_viewer = require("postman.ui.response_viewer")
local layout = require("postman.ui.layout")
local history = require("postman.history")

ctx.redirect_history()

local function build_json_payload(target_bytes)
  local prefix = '{"ok":true,"items":['
  local suffix = "]}"
  local chunks = { prefix }
  local cur_len = #prefix + #suffix
  local idx = 0
  while cur_len < target_bytes do
    local item = string.format('{"id":%d,"name":"item_%d","active":true,"tag":"0123456789abcdef"}', idx, idx)
    local sep = idx > 0 and "," or ""
    if cur_len + #sep + #item > target_bytes and idx > 0 then
      break
    end
    table.insert(chunks, sep)
    table.insert(chunks, item)
    cur_len = cur_len + #sep + #item
    idx = idx + 1
  end
  table.insert(chunks, suffix)
  return table.concat(chunks)
end

local function list_postman_temp_files()
  local tmp_dir = vim.fs.dirname(vim.fn.tempname())
  local found = {}
  local iter = vim.fs.dir(tmp_dir)
  if iter then
    for name in iter do
      if name:match("^postman_") then
        table.insert(found, name)
      end
    end
  end
  table.sort(found)
  return found
end

local function percentile(sorted_vals, p)
  if #sorted_vals == 0 then
    return 0
  end
  local idx = math.max(1, math.min(#sorted_vals, math.ceil((p / 100) * #sorted_vals)))
  return sorted_vals[idx]
end

local failures = {}

print("=== Benchmark 1: Large JSON Response Formatting & Buffer Rendering ===")
config.setup({ history = { file = ctx.history_file, enabled = true, redact_secrets = true } })
local cfg = config.get()

local sizes = {
  { label = "100 KB", bytes = 100 * 1024 },
  { label = "512 KB", bytes = 512 * 1024 },
  { label = "2 MB", bytes = 2 * 1024 * 1024 },
}

for _, spec in ipairs(sizes) do
  local raw = build_json_payload(spec.bytes)
  local resp = {
    request_id = "bench-" .. spec.label,
    status_code = 200,
    status_line = "HTTP/1.1 200 OK",
    time_duration = "5ms",
    size_formatted = string.format("%.2f KB", #raw / 1024),
    size_bytes = #raw,
    duration_ms = 5,
    content_type = "application/json; charset=utf-8",
    body = raw,
    raw_body = raw,
    raw_http = "",
    is_json = true,
    is_binary = false,
    is_truncated = false,
    headers = { ["Content-Type"] = "application/json" },
    header_list = { { key = "Content-Type", value = "application/json" } },
    cookies = {},
    timeline = { hops = {} },
    request = { method = "GET", url = "http://127.0.0.1/large" },
  }

  local fmt_t0 = vim.uv.hrtime()
  local formatted, fmt_ok = json.pretty_format(raw, { max_bytes = cfg.ui.max_pretty_bytes })
  local fmt_ms = (vim.uv.hrtime() - fmt_t0) / 1e6
  if fmt_ok then
    resp.body = formatted
  end

  local ren_t0 = vim.uv.hrtime()
  local bufnr, winid = response_viewer.render(resp, { tab = "body" })
  local ren_ms = (vim.uv.hrtime() - ren_t0) / 1e6
  local total_ms = fmt_ms + ren_ms

  local wb = layout.is_valid_win(winid) and vim.wo[winid].winbar or ""
  local wrap_on = layout.is_valid_win(winid) and vim.wo[winid].wrap or false
  local ts_active = false
  if layout.is_valid_buf(bufnr) and vim.treesitter and vim.treesitter.highlighter then
    ts_active = vim.treesitter.highlighter.active[bufnr] ~= nil
  end

  print(
    string.format(
      "  [%s] raw=%d bytes | pretty_fmt=%.2f ms (applied=%s) | render=%.2f ms | total=%.2f ms | ts_attached=%s | wrap=%s",
      spec.label,
      #raw,
      fmt_ms,
      tostring(fmt_ok),
      ren_ms,
      total_ms,
      tostring(ts_active),
      tostring(wrap_on)
    )
  )

  if spec.label == "2 MB" then
    if not wb:find("Truncated", 1, true) then
      table.insert(failures, "2 MB payload winbar missing [Truncated: ...] notice")
    end
    if ts_active then
      table.insert(failures, "2 MB payload should not attach Treesitter")
    end
    if wrap_on then
      table.insert(failures, "2 MB payload should disable wrap")
    end
    if ren_ms >= 100 then
      table.insert(failures, string.format("2 MB render latency %.2f ms exceeded 100 ms target", ren_ms))
    end
    if total_ms >= 100 then
      table.insert(failures, string.format("2 MB total latency %.2f ms exceeded 100 ms target", total_ms))
    end
  end

  response_viewer.close()
  layout.close_all()
end

print("\n=== Benchmark 2: Repeated HTTP Request Execution (50 Consecutive Requests) ===")
history.clear()
local tmp_before = list_postman_temp_files()
local server = h.start_mock_server()

-- Warm up 1 request so module/TLS/history lazy state is initialized before memory delta
do
  local done = false
  runner.execute({
    name = "Warmup",
    method = "GET",
    url = server.http_url .. "/echo?n=0",
  }, {
    silent = true,
    callback = function()
      done = true
    end,
  })
  local ok_w = vim.wait(5000, function()
    return done
  end, 5)
  if not ok_w then
    table.insert(failures, "Warmup request timed out")
  end
end

collectgarbage("collect")
collectgarbage("collect")
local mem_before_kb = collectgarbage("count")

local n_requests = 50
local latencies_ms = {}
local wall_t0 = vim.uv.hrtime()

for i = 1, n_requests do
  local done = false
  local got_resp, got_err
  local req_t0 = vim.uv.hrtime()
  runner.execute({
    name = "BenchReq " .. i,
    method = "POST",
    url = server.http_url .. "/echo?i=" .. i,
    body_mode = "json",
    body = string.format('{"seq":%d,"ok":true}', i),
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
  end, 2)
  local req_ms = (vim.uv.hrtime() - req_t0) / 1e6
  table.insert(latencies_ms, req_ms)

  if not ok or got_err or not got_resp or got_resp.status_code ~= 200 then
    table.insert(failures, string.format("Request #%d failed (ok=%s, err=%s)", i, tostring(ok), tostring(got_err)))
    break
  end
end

local wall_ms = (vim.uv.hrtime() - wall_t0) / 1e6

-- Allow any scheduled cleanup to settle
vim.wait(50, function()
  return false
end, 10)

collectgarbage("collect")
collectgarbage("collect")
local mem_after_kb = collectgarbage("count")
local mem_delta_kb = mem_after_kb - mem_before_kb

local tmp_after = list_postman_temp_files()
server.stop()

local sum_ms = 0
for _, v in ipairs(latencies_ms) do
  sum_ms = sum_ms + v
end
local avg_ms = #latencies_ms > 0 and (sum_ms / #latencies_ms) or 0
table.sort(latencies_ms)
local p50_ms = percentile(latencies_ms, 50)
local p95_ms = percentile(latencies_ms, 95)
local max_ms = #latencies_ms > 0 and latencies_ms[#latencies_ms] or 0

print(
  string.format(
    "  Completed %d/%d requests | wall=%.2f ms | avg=%.2f ms | p50=%.2f ms | p95=%.2f ms | max=%.2f ms",
    #latencies_ms,
    n_requests,
    wall_ms,
    avg_ms,
    p50_ms,
    p95_ms,
    max_ms
  )
)
print(
  string.format("  Memory: before=%.1f KB | after=%.1f KB | delta=%+.1f KB", mem_before_kb, mem_after_kb, mem_delta_kb)
)
print(string.format("  Temp files: before=%d | after=%d", #tmp_before, #tmp_after))

if #tmp_after ~= #tmp_before then
  table.insert(failures, string.format("Temp file leak detected (before=%d, after=%d)", #tmp_before, #tmp_after))
end

ctx.assert_no_globals()
ctx.cleanup()

if #failures > 0 then
  print("\nBenchmark Failures:")
  for _, f in ipairs(failures) do
    print("  - " .. f)
  end
  os.exit(1)
end

print("\nAll benchmarks PASSED.")
os.exit(0)
