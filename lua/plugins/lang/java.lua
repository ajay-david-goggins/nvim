-- =============================================================================
-- lang/java.lua · nvim-jdtls (dynamic project root workspace & collision-free <leader>cj*)
-- =============================================================================

return {
  "mfussenegger/nvim-jdtls",
  dependencies = { "mfussenegger/nvim-dap" },
  ft = { "java" },
  config = function()
    local root = require("core.root")
    local launcher_matches = vim.fn.glob(root.mason_pkg("jdtls") .. "/plugins/org.eclipse.equinox.launcher_*.jar", false, true)
    local launcher_jar = launcher_matches[1]
    if not launcher_jar then
      vim.notify("jdtls launcher JAR missing. Run :MasonInstall jdtls", vim.log.levels.WARN)
      return
    end

    local project_root = require("jdtls.setup").find_root({ "gradlew", "mvnw", "pom.xml", "build.gradle", ".git" })
      or root.project_root(0)
    local project_name = vim.fn.fnamemodify(project_root, ":t")
    local workspace = vim.fn.stdpath("data") .. "/jdtls/workspace/" .. project_name

    local bundles = {}
    local debug_jars = vim.fn.glob(root.mason_pkg("java-debug-adapter") .. "/extension/server/com.microsoft.java.debug.plugin-*.jar", false, true)
    vim.list_extend(bundles, debug_jars)
    local test_jars = vim.fn.glob(root.mason_pkg("java-test") .. "/extension/server/*.jar", false, true)
    vim.list_extend(bundles, test_jars)

    local capabilities = vim.lsp.protocol.make_client_capabilities()
    local loaded_blink = package.loaded["blink.cmp"]
    if loaded_blink and loaded_blink.get_lsp_capabilities then
      capabilities = loaded_blink.get_lsp_capabilities(capabilities)
    end

    local jdtls = require("jdtls")
    jdtls.start_or_attach({
      cmd = {
        "java",
        "-Declipse.application=org.eclipse.jdt.ls.core.id1",
        "-Dosgi.bundles.defaultStartLevel=4",
        "-Declipse.product=org.eclipse.jdt.ls.core.product",
        "-Dlog.level=ALL",
        "-Xmx2g",
        "--add-modules=ALL-SYSTEM",
        "--add-opens", "java.base/java.util=ALL-UNNAMED",
        "--add-opens", "java.base/java.lang=ALL-UNNAMED",
        "-jar", launcher_jar,
        "-configuration", root.mason_pkg("jdtls") .. "/config_linux",
        "-data", workspace,
      },
      root_dir = project_root,
      settings = {
        java = {
          eclipse = { downloadSources = true },
          maven = { downloadSources = true },
          inlayHints = { parameterNames = { enabled = "all" } },
          signatureHelp = { enabled = true },
          referencesCodeLens = { enabled = true },
          implementationsCodeLens = { enabled = true },
        },
      },
      init_options = {
        bundles = bundles,
        extendedClientCapabilities = jdtls.extendedClientCapabilities,
      },
      capabilities = capabilities,
      on_attach = function(_, bufnr)
        if #bundles > 0 then
          pcall(jdtls.setup_dap, { hotcodereplace = "auto" })
          vim.defer_fn(function()
            if vim.api.nvim_buf_is_valid(bufnr) and #vim.lsp.get_clients({ bufnr = bufnr, name = "jdtls" }) > 0 then
              pcall(require("jdtls.dap").setup_dap_main_class_configs)
            end
          end, 1500)
        end

        local map = function(mode, lhs, rhs, desc)
          vim.keymap.set(mode, lhs, rhs, { buffer = bufnr, silent = true, desc = desc })
        end

        map("n", "<leader>cjo", jdtls.organize_imports, "[C]ode [J]ava [O]rganize imports")
        map("n", "<leader>cjv", jdtls.extract_variable, "[C]ode [J]ava extract [V]ariable")
        map("n", "<leader>cjc", jdtls.extract_constant, "[C]ode [J]ava extract [C]onstant")
        map("v", "<leader>cjm", [[<Esc><Cmd>lua require("jdtls").extract_method(true)<CR>]], "[C]ode [J]ava extract [M]ethod")
        map("n", "<leader>dt", jdtls.test_nearest_method, "[D]ap [T]est method (Java)")
        map("n", "<leader>dT", jdtls.test_class, "[D]ap [T]est class (Java)")
      end,
    })
  end,
}
