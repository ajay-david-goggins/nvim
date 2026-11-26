-- =============================================================================
-- plugins/colorscheme.lua · Catppuccin (Configurable Theme Entry Point)
--
-- Customize any option in `theme_config` below based on your requirement:
--   • flavour                : "mocha" | "macchiato" | "frappe" | "latte" | "auto"
--   • transparent_background : false (toggled dynamically via <leader>tr / <leader>tb)
--                              or true (always transparent)
--   • float                  : { transparent = false, solid = false }
--   • styles                 : italic / bold / underline per syntax category
--   • color_overrides        : override palette hex colors (per flavour or "all")
--   • custom_highlights      : override specific highlight groups
--
-- Live preview without editing: run `:Catppuccin <flavour>` in Neovim.
-- =============================================================================

local theme_config = {
    flavour = "mocha", -- "latte" (light), "frappe", "macchiato", "mocha" (dark), "auto"
    background = {
        light = "latte",
        dark = "mocha",
    },
    transparent_background = false, -- transparent.nvim toggles transparency dynamically (<leader>tr)
    float = {
        transparent = false,
        solid = false,
    },
    show_end_of_buffer = false,
    term_colors = true,
    dim_inactive = {
        enabled = false,
        shade = "dark",
        percentage = 0.15,
    },
    no_italic = false,
    no_bold = false,
    no_underline = false,
    styles = {
        comments = { "italic" },
        conditionals = { "italic" },
        loops = {},
        functions = {},
        keywords = {},
        strings = {},
        variables = {},
        numbers = {},
        booleans = {},
        properties = {},
        types = {},
        operators = {},
    },
    lsp_styles = {
        virtual_text = {
            errors = { "italic" },
            hints = { "italic" },
            warnings = { "italic" },
            information = { "italic" },
            ok = { "italic" },
        },
        underlines = {
            errors = { "underline" },
            hints = { "underline" },
            warnings = { "underline" },
            information = { "underline" },
            ok = { "underline" },
        },
        inlay_hints = {
            background = true,
        },
    },
    color_overrides = {},
    -- Example for extra contrast over bright wallpapers:
    -- custom_highlights = function(colors)
    --     return {
    --         Comment = { fg = colors.overlay2, italic = true },
    --         ["@punctuation.bracket.javascript"] = { link = "String" },
    --     }
    -- end,
    custom_highlights = function()
        return {
            -- Keep Tailwind class brackets styled like strings in JS/TS/JSX/TSX
            ["@punctuation.bracket.javascript"] = { link = "String" },
        }
    end,
}

return {
    "catppuccin/nvim",
    name = "catppuccin",
    lazy = false,
    priority = 1000,
    config = function()
        require("catppuccin").setup({
            flavour = theme_config.flavour,
            background = theme_config.background,
            transparent_background = theme_config.transparent_background,
            float = theme_config.float,
            show_end_of_buffer = theme_config.show_end_of_buffer,
            term_colors = theme_config.term_colors,
            dim_inactive = theme_config.dim_inactive,
            no_italic = theme_config.no_italic,
            no_bold = theme_config.no_bold,
            no_underline = theme_config.no_underline,
            styles = theme_config.styles,
            lsp_styles = theme_config.lsp_styles,
            color_overrides = theme_config.color_overrides,
            custom_highlights = theme_config.custom_highlights,
            compile_path = vim.fn.stdpath("cache") .. "/catppuccin",
            auto_integrations = true, -- automatically enables integrations for installed plugins (nvimtree, telescope, blink_cmp, etc.)
            integrations = {
                blink_cmp = { style = "bordered" },
                nvimtree = true,
            },
        })

        vim.cmd.colorscheme("catppuccin")
    end,
}
