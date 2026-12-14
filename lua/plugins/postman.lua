-- =============================================================================
-- lua/plugins/postman.lua
-- Open-Source Postman Alternative & HTTP Testing Suite for Neovim
-- =============================================================================

return {
  -- Native Postman Collection & Environment Engine (zero mandatory dependencies)
  {
    dir = vim.fn.stdpath("config") .. "/lua/postman",
    name = "nvim-postman",
    lazy = false,
    cmd = {
      "PostmanRun",
      "PostmanSelectCollection",
      "PostmanSelectEnv",
      "PostmanEditEnv",
      "PostmanModifyVar",
      "PostmanResponse",
      "PostmanVariables",
      "PostmanExtractVar",
      "PostmanHistory",
      "PostmanStudio",
      "PostmanWorkspace",
      "PostmanCancel",
      "PostmanExportHttp",
      "PostmanSetVar",
      "PostmanImportCollection",
      "PostmanExportCollection",
      "PostmanNewCollection",
      "PostmanSaveCollection",
    },
    config = function()
      require("postman").setup({
        timeout = 30, -- 30s timeout (TLS verification enabled by default)
      })
    end,
  },
}
