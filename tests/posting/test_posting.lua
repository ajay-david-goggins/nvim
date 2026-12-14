-- Headless integration & visual geometry test for nvim-posting
vim.opt.rtp:prepend("/home/david/.config/nvim")

local function assert_ok(cond, msg)
  if not cond then
    error("ASSERTION FAILED: " .. tostring(msg), 2)
  end
end

local posting = require("posting")
local state = require("posting.state")
local layout = require("posting.ui.layout")
local request_ui = require("posting.ui.request")
local response_ui = require("posting.ui.response")
local storage = require("posting.core.storage")
local collections = require("posting.core.collections")
local variables = require("posting.core.variables")
local import_export = require("posting.core.import_export")
local http = require("posting.core.http")

local tmp_dir = vim.fn.tempname()
vim.fn.mkdir(tmp_dir, "p")

-- 1. Setup & Open UI
posting.setup({ collection_dir = tmp_dir })
posting.open()

local wins = layout.all_wins()
for _, name in ipairs({ "backdrop", "header", "tabs", "sidebar", "url", "request", "response", "footer" }) do
  assert_ok(wins[name] and vim.api.nvim_win_is_valid(wins[name]), "window missing: " .. name)
end

-- 2. Verify non-overlapping geometry in stacked and side_by_side layouts
local geo_stacked = layout.compute_geometry()
assert_ok(geo_stacked.request.row + geo_stacked.request.height + 2 <= geo_stacked.response.row, "stacked request/response overlap")

state.get().layout = "side_by_side"
vim.o.columns = 140
vim.o.lines = 40
posting.render_all()
local geo_sbs = layout.compute_geometry()
assert_ok(geo_sbs.request.col + geo_sbs.request.width + 2 <= geo_sbs.response.col, "side_by_side request/response overlap")

-- 2b. Verify zoom in / zoom out (<leader>zi / <leader>zo) across all panes
for _, pane in ipairs({ "sidebar", "url", "request", "response" }) do
  state.get().expanded_panel = pane
  posting.render_all()
  local gz = layout.compute_geometry()
  assert_ok(gz[pane] ~= nil, "zoomed pane missing: " .. pane)
end
state.get().expanded_panel = nil
posting.render_all()
assert_ok(layout.get_win("sidebar") and layout.get_win("url") and layout.get_win("request") and layout.get_win("response"), "zoom out failed to restore all panes")

-- 3. Cycle all 7 Request tabs & 4 Response tabs
for _, tab in ipairs(request_ui.TABS) do
  state.get().request_tab = tab.id
  posting.render_all()
end
for _, tab in ipairs(response_ui.TABS) do
  state.get().response_tab = tab.id
  posting.render_all()
end

-- 4. Test .posting.yaml storage & collection scan
local req = state.new_request({
  name = "Get Users",
  method = "POST",
  url = "https://example.com/api/users/:id",
  headers = { { name = "Accept", value = "application/json", enabled = true } },
  params = { { name = "page", value = "1", enabled = true } },
  body = { mode = "raw", content_type = "application/json", raw = '{"hello":"world"}' },
})
local yaml_path = vim.fs.joinpath(tmp_dir, "get_users.posting.yaml")
local sok, serr = storage.save_request_file(req, yaml_path)
assert_ok(sok, "save_request_file failed: " .. tostring(serr))
local loaded, lerr = storage.load_request_file(yaml_path)
assert_ok(loaded and loaded.method == "POST" and loaded.url == req.url, "load_request_file failed: " .. tostring(lerr))
local tree = collections.scan_tree(tmp_dir)
assert_ok(#tree == 1 and tree[1].name == "Get Users", "collection tree scan failed")

-- 5. Test variables & cURL import/export
local pnames = variables.extract_path_params("https://api.test/users/:user_id/posts/{post_id}?a=${VAR}")
assert_ok(#pnames == 2 and pnames[1] == "user_id" and pnames[2] == "post_id", "path param extraction failed")
local sub = variables.substitute("https://${HOST}/v1/$VER", { HOST = "localhost", VER = "2" })
assert_ok(sub == "https://localhost/v1/2", "variable substitution failed: " .. sub)

local parsed_curl = import_export.parse_curl([[curl -X POST https://httpbin.org/post -H 'Content-Type: application/json' -d '{"a":1}']])
assert_ok(parsed_curl and parsed_curl.method == "POST" and parsed_curl.url == "https://httpbin.org/post", "parse_curl failed")

-- 6. Test live async HTTP request against local Python server
local port = 18923
local srv = vim.system({
  "python3", "-c",
  string.format([[
import http.server, json
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Set-Cookie", "sid=abc123; Path=/")
        self.end_headers()
        self.wfile.write(json.dumps({"ok": True, "path": self.path}).encode())
    def log_message(self, *args): pass
http.server.HTTPServer(("127.0.0.1", %d), H).serve_forever()
]], port)
})
vim.wait(400)

local done_resp = nil
local live_req = state.new_request({
  method = "GET",
  url = string.format("http://127.0.0.1:%d/ping", port),
})
http.send(live_req, {}, function(resp)
  done_resp = resp
end)

local ok_wait = vim.wait(5000, function()
  return done_resp ~= nil
end, 50)
pcall(function() srv:kill(9) end)

assert_ok(ok_wait and done_resp, "HTTP request timed out")
assert_ok(done_resp.status == 200, "expected 200, got " .. tostring(done_resp.status) .. " err=" .. tostring(done_resp.error))
assert_ok(done_resp.cookies and #done_resp.cookies == 1 and done_resp.cookies[1].name == "sid", "cookie parsing failed")

state.active_request().response = done_resp
state.get().response_tab = "body"
posting.render_all()
state.get().response_tab = "trace"
posting.render_all()

-- 7. Close & verify cleanup
posting.close()
assert_ok(not state.get().is_open, "is_open should be false after close")
assert_ok(layout.get_win("url") == nil, "url window should be closed")

vim.fn.delete(tmp_dir, "rf")
print("ALL POSTING TESTS PASSED!")
