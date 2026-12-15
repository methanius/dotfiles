return {
  {
    "nvim-lualine/lualine.nvim",
    event = "VeryLazy",
    dependencies = {},
    config = true,
    opts = function()
      return {
        options = {
          icons_enabled = true,
          theme = "auto",
          component_separators = { left = "", right = "" },
          section_separators = { left = "", right = "" },
          disabled_filetypes = {
            winbar = {},
          },
          ignore_focus = {},
          always_divide_middle = true,
          globalstatus = true,
          refresh = {
            tabline = 1000,
            winbar = 1000,
          },
        },
        sections = {
          lualine_a = {
            -- {"mode"},
          },
          lualine_b = {
            -- { "branch" },
            -- { "diff" },
            { "diagnostics" },
          },
          lualine_c = {
            {
              "filename",
              path = 0,
            },
            {
              "navic",
              color_correction = "dynamic",
            },
          },
          lualine_x = {
            -- { "encoding" },
            -- { "fileformat" },
            { "filetype" },
          },
          lualine_y = {},
          lualine_z = { 'lsp_status' },
        },
        inactive_sections = {
          lualine_a = {},
          lualine_b = {},
          lualine_c = { "filename" },
          lualine_x = { "location" },
          lualine_y = {},
          lualine_z = {},
        },
        tabline = {},
        winbar = {},
        inactive_winbar = {},
        extensions = { "lazy", "oil", "fugitive", "quickfix" },
      }
    end,
  },
}
