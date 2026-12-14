-- P1 Unit & Persistence Tests:
-- Lossless Postman v2.1 round-trip, Collection/Folder/Request CRUD & tree<->requests sync,
-- 0600 atomic save & overwrite protection, recursive auth inheritance & interpolation,
-- variable scopes/masking/secret persistence guard, and history filtering/replay/delete.

local h = dofile("tests/postman/harness.lua")
local ctx = h.setup_isolation({ redirect_history = true })

local config = require("postman.config")
local validate = require("postman.utils.validate")
local redact = require("postman.utils.redact")
local auth = require("postman.auth")
local parser = require("postman.parser")
local env = require("postman.env")
local collection = require("postman.collection")
local history = require("postman.history")

ctx.redirect_history()

h.describe("P1 Unit: Lossless Postman v2.1 round-trip", function()
  h.after_each(function()
    collection.set_active(nil, nil)
    env.clear_env()
    env.clear_runtime_vars()
  end)

  h.it(
    "preserves events passively, protocolProfileBehavior, disabled items, json options, folders, and _postman_nvim",
    function()
      local pwn_marker = ctx.state_dir .. "/p1_event_pwn.marker"
      local v21_in = {
        info = {
          _postman_id = "col-lossless-001",
          name = "Lossless API",
          description = "Top-level description",
          schema = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json",
        },
        protocolProfileBehavior = {
          disableBodyPruning = true,
          followRedirects = false,
        },
        event = {
          {
            listen = "prerequest",
            script = { type = "text/javascript", exec = { string.format("os.execute('touch %s')", pwn_marker) } },
          },
          {
            listen = "test",
            script = { type = "text/javascript", exec = { "pm.test('noop', function(){})" } },
          },
        },
        auth = {
          type = "bearer",
          bearer = { { key = "token", value = "{{col_token}}", type = "string" } },
        },
        variable = {
          { key = "base_url", value = "http://127.0.0.1:9000", type = "string" },
          { key = "col_secret", value = "s3cr3t_col", type = "secret" },
          { key = "disabled_col_var", value = "ignored", disabled = true },
        },
        item = {
          {
            id = "folder-auth",
            name = "Auth",
            description = "Auth folder",
            protocolProfileBehavior = { followOriginalHttpMethod = true },
            event = { { listen = "prerequest", script = { exec = { "console.log('folder')" } } } },
            auth = { type = "noauth" },
            item = {
              {
                id = "folder-nested",
                name = "V1",
                item = {
                  {
                    id = "req-login",
                    name = "Login",
                    event = {
                      {
                        listen = "test",
                        script = { exec = { string.format("vim.fn.system('touch %s')", pwn_marker) } },
                      },
                    },
                    protocolProfileBehavior = { followRedirects = false },
                    response = { { name = "200 OK Example", status = "OK", code = 200, body = '{"ok":true}' } },
                    _postman_nvim = {
                      extract = {
                        { path = "data.token", var = "auth_token", scope = "env", confirm_persist = true },
                      },
                      next_request_id = "req-profile",
                    },
                    request = {
                      method = "POST",
                      url = {
                        raw = "{{base_url}}/login?active=1",
                        query = {
                          { key = "active", value = "1", description = "Active flag" },
                          { key = "debug", value = "true", disabled = true, description = "Debug toggle" },
                        },
                      },
                      header = {
                        { key = "X-Trace", value = "trace-1", description = "Trace ID" },
                        { key = "X-Disabled", value = "off", disabled = true },
                      },
                      body = {
                        mode = "raw",
                        raw = '{"user":"alice"}',
                        options = {
                          raw = { language = "json", customRawOpt = "keep-me" },
                        },
                      },
                    },
                  },
                  {
                    id = "req-form",
                    name = "Form Submit",
                    request = {
                      method = "POST",
                      url = "{{base_url}}/submit",
                      body = {
                        mode = "urlencoded",
                        urlencoded = {
                          { key = "a", value = "1" },
                          { key = "b", value = "2", disabled = true },
                        },
                      },
                    },
                  },
                },
              },
            },
          },
        },
      }

      local col, err = parser.parse_collection(v21_in)
      h.assert_nil(err)
      h.assert_not_nil(col)
      h.assert_nil(vim.uv.fs_stat(pwn_marker), "parse_collection must never execute scripts")

      h.assert_eq(col.variables.base_url, "http://127.0.0.1:9000")
      h.assert_nil(col.variables.disabled_col_var)
      h.assert_eq(#col.variable_items, 3)
      h.assert_eq(col.variable_items[3].disabled, true)

      h.assert_eq(#col.requests, 2)
      local login = col.requests[1]
      h.assert_eq(login.id, "req-login")
      h.assert_eq(login.folder, "Auth / V1")
      h.assert_eq(login.path, { "Auth", "V1" })
      h.assert_eq(login.body_mode, "json")
      h.assert_eq(#login.query_params, 2)
      h.assert_eq(login.query_params[2].enabled, false)
      h.assert_eq(#login.header_list, 2)
      h.assert_eq(login.header_list[2].enabled, false)
      h.assert_eq(login.extract, {
        { path = "data.token", var = "auth_token", scope = "env", confirm_persist = true },
      })
      h.assert_eq(login.next_request_id, "req-profile")

      -- Export to JSON file & re-import
      local export_path = ctx.state_dir .. "/roundtrip.postman_collection.json"
      local ok_exp, exp_res = parser.export_collection_v21(col, export_path, { force = false })
      h.assert_true(ok_exp, tostring(exp_res))

      local st = vim.uv.fs_stat(export_path)
      h.assert_not_nil(st)
      h.assert_eq(st.mode % 512, 384, "exported collection must have 0600 permissions")

      local ok_load, load_err = collection.load_collection(export_path)
      h.assert_true(ok_load, tostring(load_err))
      h.assert_nil(vim.uv.fs_stat(pwn_marker), "load_collection must never execute scripts")

      local reloaded = collection.get_active()
      h.assert_eq(reloaded.id, "col-lossless-001")
      h.assert_eq(reloaded.raw.protocolProfileBehavior, v21_in.protocolProfileBehavior)
      h.assert_eq(reloaded.raw.event, v21_in.event)
      h.assert_eq(#reloaded.variable_items, 3)
      h.assert_eq(reloaded.variable_items[3].disabled, true)

      local folder_auth = reloaded.tree[1]
      h.assert_eq(folder_auth.auth.type, "noauth")
      h.assert_eq(folder_auth.raw_item.protocolProfileBehavior, { followOriginalHttpMethod = true })
      h.assert_eq(#folder_auth.raw_item.event, 1)

      local r_login = reloaded.requests[1]
      h.assert_eq(r_login.body_mode, "json")
      h.assert_eq(r_login.raw_item.request.body.options.raw.language, "json")
      h.assert_eq(r_login.raw_item.request.body.options.raw.customRawOpt, "keep-me")
      h.assert_eq(r_login.raw_item.protocolProfileBehavior, { followRedirects = false })
      h.assert_eq(#r_login.raw_item.event, 1)
      h.assert_eq(#r_login.raw_item.response, 1)
      h.assert_eq(r_login.header_list[2].enabled, false)
      h.assert_eq(r_login.query_params[2].enabled, false)
      h.assert_eq(r_login.next_request_id, "req-profile")
      h.assert_eq(r_login.extract[1].confirm_persist, true)

      local r_form = reloaded.requests[2]
      h.assert_eq(r_form.body_mode, "urlencoded")
      h.assert_eq(#r_form.urlencoded, 2)
      h.assert_eq(r_form.urlencoded[2].enabled, false)
    end
  )
end)

h.describe("P1 Unit: Collection/Folder/Request CRUD, tree<->requests sync & atomic persistence", function()
  h.after_each(function()
    collection.set_active(nil, nil)
    env.clear_env()
    env.clear_runtime_vars()
  end)

  h.it("maintains tree<->requests sync across folder/request CRUD and duplication", function()
    local col = collection.new_collection("CRUD Suite", ctx.state_dir .. "/crud.postman_collection.json")
    h.assert_eq(#col.requests, 0)

    local f_root, f1_err = collection.create_folder("Users")
    h.assert_nil(f1_err)
    local f_child, f2_err = collection.create_folder("Admin", f_root.id)
    h.assert_nil(f2_err)

    local r1, r1_err = collection.create_request({
      name = "List Users",
      method = "GET",
      url = "http://127.0.0.1/users",
    }, f_child.id)
    h.assert_nil(r1_err)
    h.assert_eq(#col.requests, 1)
    h.assert_eq(r1.folder, "Users / Admin")
    h.assert_eq(r1.path, { "Users", "Admin" })

    -- Rename parent folder -> nested request path/folder must resync immediately
    local ok_ren, ren_err = collection.rename_folder(f_root.id, "Accounts")
    h.assert_true(ok_ren, tostring(ren_err))
    h.assert_eq(col.requests[1].folder, "Accounts / Admin")
    h.assert_eq(col.requests[1].path, { "Accounts", "Admin" })

    -- Update request
    local updated, upd_err = collection.update_request(r1.id, {
      name = "List Accounts",
      method = "POST",
      body_mode = "json",
      body = '{"active":true}',
    })
    h.assert_nil(upd_err)
    h.assert_eq(updated.method, "POST")
    h.assert_eq(col.requests[1].name, "List Accounts")

    -- Duplicate request (fresh ID, right after original in same folder)
    local dup, dup_err = collection.duplicate_request(r1.id)
    h.assert_nil(dup_err)
    h.assert_ne(dup.id, r1.id)
    h.assert_eq(dup.name, "List Accounts (Copy)")
    h.assert_eq(dup.folder, "Accounts / Admin")
    h.assert_eq(#col.requests, 2)
    h.assert_eq(col.requests[2].id, dup.id)

    -- Duplicate into root tree via folder_id = ""
    local dup_root, dup_root_err = collection.duplicate_request(r1.id, { name = "Root Copy", folder_id = "" })
    h.assert_nil(dup_root_err)
    h.assert_eq(dup_root.name, "Root Copy")
    h.assert_eq(dup_root.folder, "")
    h.assert_eq(dup_root.path, {})
    h.assert_eq(#col.requests, 3)

    -- Duplicate into another folder with custom name
    local f_other = collection.create_folder("Other")
    local dup_custom, dup2_err = collection.duplicate_request(r1.id, { name = "Other Copy", folder_id = f_other.id })
    h.assert_nil(dup2_err)
    h.assert_eq(dup_custom.name, "Other Copy")
    h.assert_eq(dup_custom.folder, "Other")
    h.assert_eq(#col.requests, 4)

    -- Delete one request
    local ok_del_req = collection.delete_request(dup.id)
    h.assert_true(ok_del_req)
    h.assert_eq(#col.requests, 3)

    -- Delete parent folder -> nested r1 removed, Root Copy & Other Copy remain in tree order
    local ok_del_fld = collection.delete_folder(f_root.id)
    h.assert_true(ok_del_fld)
    h.assert_eq(#col.requests, 2)
    h.assert_eq(col.requests[1].id, dup_root.id)
    h.assert_eq(col.requests[2].id, dup_custom.id)
  end)

  h.it("saves atomically with 0600 permissions and enforces overwrite protection on export", function()
    local save_path = ctx.state_dir .. "/atomic_save.postman_collection.json"
    local col = collection.new_collection("PersistTest", save_path)
    collection.create_request({ name = "Ping", method = "GET", url = "http://127.0.0.1/ping" })

    local ok_save, saved_path = collection.save_collection()
    h.assert_true(ok_save, tostring(saved_path))
    h.assert_false(col.dirty)

    local st = vim.uv.fs_stat(save_path)
    h.assert_not_nil(st)
    h.assert_eq(st.mode % 512, 384, "saved collection must be 0600")

    -- Overwrite protection on export_collection
    local exp_path = ctx.state_dir .. "/exported.postman_collection.json"
    local ok_e1 = collection.export_collection(exp_path, { force = false })
    h.assert_true(ok_e1)

    local ok_e2, err_e2 = collection.export_collection(exp_path, { force = false })
    h.assert_false(ok_e2)
    h.assert_match(tostring(err_e2), "already exists")

    local ok_e3 = collection.export_collection(exp_path, { force = true })
    h.assert_true(ok_e3)
  end)
end)

h.describe("P1 Unit: Recursive Auth Inheritance & Credential Interpolation", function()
  h.after_each(function()
    collection.set_active(nil, nil)
    env.clear_env()
    env.clear_runtime_vars()
  end)

  h.it("resolves Collection -> Outer Folder -> Inner Folder -> Request with noauth stop and interpolation", function()
    env.set_var("col_tok", "tok-from-col", { scope = "runtime", silent = true })
    env.set_var("f_user", "alice", { scope = "runtime", silent = true })
    env.set_var("f_pass", "s3cr3t", { scope = "runtime", silent = true })
    env.set_var("hdr_name", "X-Env-Key", { scope = "runtime", silent = true })
    env.set_var("hdr_val", "key-999", { scope = "runtime", silent = true })

    local col = collection.new_collection("AuthInherit", {
      auth = { type = "bearer", bearer = { token = "{{col_tok}}" } },
    })
    local f_outer = collection.create_folder({ name = "Outer" }) -- auth = nil (inherit)
    local f_mid = collection.create_folder({
      name = "Mid",
      auth = { type = "basic", basic = { username = "{{f_user}}", password = "{{f_pass}}" } },
    }, f_outer.id)
    local f_noauth = collection.create_folder({
      name = "Public",
      auth = { type = "noauth" },
    }, f_mid.id)

    local r_inh_col = collection.create_request({
      name = "Inherit Collection",
      method = "GET",
      url = "http://127.0.0.1/a",
      auth = { type = "inherit" },
    }, f_outer.id)

    local r_inh_mid = collection.create_request({
      name = "Inherit Mid Basic",
      method = "GET",
      url = "http://127.0.0.1/b",
      auth = nil,
    }, f_mid.id)

    local r_stopped = collection.create_request({
      name = "Stopped by Public noauth",
      method = "GET",
      url = "http://127.0.0.1/c",
      auth = { type = "inherit" },
    }, f_noauth.id)

    local r_override = collection.create_request({
      name = "Request Override APIKey",
      method = "GET",
      url = "http://127.0.0.1/d",
      auth = { type = "apikey", apikey = { key = "{{hdr_name}}", value = "{{hdr_val}}", target = "header" } },
    }, f_noauth.id)

    local _, anc1 = collection.get_request(r_inh_col.id)
    local res1 = auth.resolve(r_inh_col, anc1, col)
    local app1 = auth.apply(res1, r_inh_col.url, {}, env.interpolate)
    h.assert_eq(app1.auth_type, "bearer")
    h.assert_eq(app1.headers.Authorization, "Bearer tok-from-col")

    local _, anc2 = collection.get_request(r_inh_mid.id)
    local res2 = auth.resolve(r_inh_mid, anc2, col)
    local app2 = auth.apply(res2, r_inh_mid.url, {}, env.interpolate)
    h.assert_eq(app2.auth_type, "basic")
    h.assert_eq(app2.headers.Authorization, "Basic " .. vim.base64.encode("alice:s3cr3t"))

    local _, anc3 = collection.get_request(r_stopped.id)
    local res3 = auth.resolve(r_stopped, anc3, col)
    h.assert_eq(res3.type, "noauth")

    local _, anc4 = collection.get_request(r_override.id)
    local res4 = auth.resolve(r_override, anc4, col)
    local app4 = auth.apply(res4, r_override.url, {}, env.interpolate)
    h.assert_eq(app4.auth_type, "apikey")
    h.assert_eq(app4.headers["X-Env-Key"], "key-999")
  end)
end)

h.describe("P1 Unit: Variable Scopes, Secret Masking & Persistence Guard", function()
  h.before_each(function()
    env.clear_env()
    env.clear_runtime_vars()
    env.set_collection_vars({})
  end)

  h.after_each(function()
    env.clear_env()
    env.clear_runtime_vars()
    env.set_collection_vars({})
  end)

  h.it("enforces runtime > environment > collection precedence and masks secret values", function()
    env.set_collection_vars({
      { key = "endpoint", value = "col.example", type = "default" },
      { key = "api_secret", value = "col_secret_12345", type = "secret" },
    })
    env.set_var("endpoint", "env.example", "env", { silent = true })
    h.assert_eq(env.get_var("endpoint"), "env.example")

    env.set_var("endpoint", "rt.example", "runtime", { silent = true })
    h.assert_eq(env.get_var("endpoint"), "rt.example")

    local effective = env.get_all_vars()
    h.assert_eq(effective.endpoint.source, "runtime")
    h.assert_eq(effective.api_secret.secret, true)

    local masked = env.mask_value("col_secret_12345")
    h.assert_false(masked:find("col_secret_12345", 1, true) ~= nil)
    h.assert_eq(masked, redact.MASK)
  end)

  h.it("refuses env secret persistence without confirm_persist/confirm_fn and writes 0600 when confirmed", function()
    local env_path = ctx.state_dir .. "/test.postman_environment.json"
    validate.write_secure_file(
      env_path,
      vim.json.encode({ name = "TestEnv", values = { { key = "base", value = "http://127.0.0.1", enabled = true } } }),
      { force = true }
    )
    local ok_load = env.load_env(env_path)
    h.assert_true(ok_load)

    local body = '{"data":{"access_token":"jwt-secret-value-1122","user":"alice"}}'

    -- 1. Refused when scope="env" on secret without confirm_persist
    local res_refused = env.apply_extractions({
      { path = "data.access_token", var = "access_token", scope = "env" },
    }, body)
    h.assert_eq(#res_refused.applied, 0)
    h.assert_eq(#res_refused.errors, 1)
    h.assert_match(res_refused.errors[1], "Refused to persist secret")
    h.assert_nil(env.get_var("access_token"))

    -- Check disk file does NOT contain secret
    local raw_disk_1 = parser.read_file(env_path)
    h.assert_false(raw_disk_1:find("jwt-secret-value-1122", 1, true) ~= nil)

    -- 1b. Refused for bracket-quoted JSONPaths even when target var name is non-sensitive
    local bracket_body = '{"data":{"token":"tok-bracket-11","access_token":["acc-bracket-22"]}}'
    local res_bracket = env.apply_extractions({
      { path = "data['token']", var = "out_a", scope = "env" },
      { path = 'data["access_token"][0]', var = "out_b", scope = "env" },
    }, bracket_body)
    h.assert_eq(#res_bracket.applied, 0)
    h.assert_eq(#res_bracket.errors, 2)
    h.assert_match(res_bracket.errors[1], "Refused to persist secret")
    h.assert_match(res_bracket.errors[2], "Refused to persist secret")
    h.assert_nil(env.get_var("out_a"))
    h.assert_nil(env.get_var("out_b"))
    local raw_disk_bracket = parser.read_file(env_path)
    h.assert_false(raw_disk_bracket:find("tok-bracket-11", 1, true) ~= nil)
    h.assert_false(raw_disk_bracket:find("acc-bracket-22", 1, true) ~= nil)

    -- 2. Refused by confirm_fn returning false, with fallback_runtime = true
    local res_fallback = env.apply_extractions(
      {
        { path = "data.access_token", var = "access_token", scope = "env" },
      },
      body,
      {
        fallback_runtime = true,
        confirm_fn = function()
          return false
        end,
      }
    )
    h.assert_eq(#res_fallback.errors, 1)
    h.assert_eq(#res_fallback.applied, 1)
    h.assert_eq(res_fallback.applied[1].scope, "runtime")
    h.assert_eq(res_fallback.applied[1].refused_env_persist, true)
    h.assert_eq(env.get_var("access_token"), "jwt-secret-value-1122")

    env.delete_var("access_token", "runtime")

    -- 3. Non-secret key persists to env without confirm_persist; secret succeeds when confirm_fn returns true
    local confirm_calls = 0
    local res_ok = env.apply_extractions(
      {
        { path = "data.user", var = "current_user", scope = "env" },
        { path = "data.access_token", var = "access_token", scope = "env" },
      },
      body,
      {
        confirm_fn = function(var_name, scope)
          confirm_calls = confirm_calls + 1
          h.assert_eq(var_name, "access_token")
          h.assert_eq(scope, "env")
          return true
        end,
      }
    )
    h.assert_eq(confirm_calls, 1)
    h.assert_eq(#res_ok.errors, 0)
    h.assert_eq(#res_ok.applied, 2)
    h.assert_eq(res_ok.applied[2].persisted, true)

    local st = vim.uv.fs_stat(env_path)
    h.assert_not_nil(st)
    h.assert_eq(st.mode % 512, 384, "saved env file must be 0600")

    local disk_data = parser.read_json_file(env_path)
    local found_tok = false
    for _, v in ipairs(disk_data.values or {}) do
      if v.key == "access_token" then
        found_tok = true
        h.assert_eq(v.value, "jwt-secret-value-1122")
        h.assert_eq(v.type, "secret")
      end
    end
    h.assert_true(found_tok)
  end)

  h.it("redacts userinfo with @ in passwords and masks/guards nested secret paths", function()
    h.assert_eq(
      redact.redact_url("http://alice:sec@ret1234@127.0.0.1:8080/get?token=abc12345"),
      "http://[REDACTED]@127.0.0.1:8080/get?token=[REDACTED]"
    )
    h.assert_eq(
      redact.redact_url("https://user:p@ss@host.example/path@ok?token=tok_123456"),
      "https://[REDACTED]@host.example/path@ok?token=[REDACTED]"
    )

    local env_path = ctx.state_dir .. "/nested_secret.postman_environment.json"
    validate.write_secure_file(
      env_path,
      vim.json.encode({ name = "NestedEnv", values = { { key = "base", value = "http://127.0.0.1", enabled = true } } }),
      { force = true }
    )
    local orig_notify = vim.notify
    local notes = {}
    vim.notify = function(msg)
      table.insert(notes, tostring(msg))
    end
    h.assert_true(env.load_env(env_path))
    notes = {}

    local nested_body = '{"data":{"secret":{"value":"nested_secret_987654"}}}'
    local ok_ext, ext_val = env.extract_from_json(nested_body, "data.secret.value", "my_var")
    vim.notify = orig_notify

    h.assert_true(ok_ext)
    h.assert_eq(ext_val, redact.MASK)
    h.assert_false(tostring(ext_val):find("nested_secret_987654", 1, true) ~= nil)
    h.assert_false(table.concat(notes, "\n"):find("nested_secret_987654", 1, true) ~= nil)

    env.delete_var("my_var", "runtime")

    local res_nested = env.apply_extractions({
      { path = "data['secret']['value']", var = "my_var", scope = "env" },
    }, nested_body)
    h.assert_eq(#res_nested.applied, 0)
    h.assert_eq(#res_nested.errors, 1)
    h.assert_match(res_nested.errors[1], "Refused to persist secret")
    h.assert_nil(env.get_var("my_var"))
    local raw_disk = parser.read_file(env_path)
    h.assert_false(raw_disk:find("nested_secret_987654", 1, true) ~= nil)
  end)
end)

h.describe("P1 Unit: History Filtering, Replay, Delete & Clear", function()
  h.before_each(function()
    config.setup({ history = { file = ctx.history_file, max_entries = 20, redact_secrets = true } })
    history.clear()
  end)

  h.it("filters by method, status_class, status, query, limit and supports replay/delete/clear", function()
    local e1 = history.add(
      { name = "Get Users", method = "GET", url = "http://127.0.0.1/users", raw_url = "{{base}}/users" },
      { status_code = 200, time_duration = "10ms", duration_ms = 10, body = "[]" }
    )
    history.add({
      name = "Create Order",
      method = "POST",
      url = "http://127.0.0.1/orders",
      raw_url = "{{base}}/orders",
      body_mode = "json",
      body = '{"id":1}',
    }, { status_code = 201, time_duration = "15ms", duration_ms = 15, body = '{"id":1}' })
    history.add(
      { name = "Missing Item", method = "GET", url = "http://127.0.0.1/items/99" },
      { status_code = 404, time_duration = "8ms", duration_ms = 8, body = '{"err":"not found"}' }
    )
    history.add(
      { name = "Server Crash", method = "DELETE", url = "http://127.0.0.1/orders/1" },
      { status_code = 500, time_duration = "20ms", duration_ms = 20, body = "error" }
    )

    h.assert_eq(#history.list({ method = "GET" }), 2)
    h.assert_eq(#history.list({ status_class = "2xx" }), 2)
    h.assert_eq(#history.list({ status_class = "4xx" }), 1)
    h.assert_eq(#history.list({ status = 500 }), 1)
    h.assert_eq(#history.list({ query = "order" }), 2)
    h.assert_eq(#history.list({ method = "POST", status_class = "2xx", query = "create" }), 1)
    h.assert_eq(#history.list({ limit = 2 }), 2)

    local replay = history.to_replay_request(history.list({ method = "POST" })[1])
    h.assert_eq(replay.method, "POST")
    h.assert_eq(replay.url, "{{base}}/orders")
    h.assert_eq(replay.body_mode, "json")
    h.assert_eq(replay.body, '{"id":1}')

    local ok_del = history.delete(e1.id)
    h.assert_true(ok_del)
    history.reload()
    h.assert_eq(#history.list(), 3)

    local ok_clr = history.clear()
    h.assert_true(ok_clr)
    history.reload()
    h.assert_eq(#history.list(), 0)
  end)

  h.it("redacts flat auth fields (token, username, password, value) including < 6-char secrets", function()
    history.add({
      name = "Flat Bearer",
      method = "GET",
      url = "http://127.0.0.1/b",
      auth = { type = "bearer", token = "s1" },
    }, { status_code = 200, time_duration = "2ms", duration_ms = 2 })

    history.add({
      name = "Flat Basic",
      method = "GET",
      url = "http://127.0.0.1/ba",
      auth = { type = "basic", username = "bob", password = "pw" },
    }, { status_code = 200, time_duration = "2ms", duration_ms = 2 })

    history.add({
      name = "Flat APIKey",
      method = "GET",
      url = "http://127.0.0.1/ak",
      auth = { type = "apikey", key = "X-Api", value = "k9", target = "header" },
    }, { status_code = 200, time_duration = "2ms", duration_ms = 2 })

    history.reload()
    local items = history.list()
    h.assert_eq(#items, 3)

    -- Newest first: Flat APIKey, Flat Basic, Flat Bearer
    h.assert_eq(items[1].request.auth.value, "[REDACTED]")
    h.assert_eq(items[2].request.auth.username, "[REDACTED]")
    h.assert_eq(items[2].request.auth.password, "[REDACTED]")
    h.assert_eq(items[3].request.auth.token, "[REDACTED]")

    local raw_disk = parser.read_file(ctx.history_file)
    local decoded = vim.json.decode(raw_disk)
    h.assert_eq(decoded[1].request.auth.value, "[REDACTED]")
    h.assert_eq(decoded[2].request.auth.username, "[REDACTED]")
    h.assert_eq(decoded[2].request.auth.password, "[REDACTED]")
    h.assert_eq(decoded[3].request.auth.token, "[REDACTED]")
  end)
end)

local ok = h.summary()
ctx.assert_no_globals()
ctx.cleanup()
os.exit(ok and 0 or 1)
