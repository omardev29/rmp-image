-- The programs Mason downloads are built for glibc, and Alpine's C library is musl: they do not
-- start here. clangd is the one apk installs, and nothing else is downloaded on its own.
return {
  {
    "neovim/nvim-lspconfig",
    opts = {
      servers = {
        clangd = { mason = false },
        emmylua_ls = { enabled = false },
        lua_ls = { enabled = false },
        stylua = { enabled = false },
      },
    },
  },
  {
    "mason-org/mason.nvim",
    opts = function(_, opts)
      opts.ensure_installed = {}
    end,
  },
  {
    "nvim-treesitter/nvim-treesitter",
    opts = function(_, opts)
      opts.ensure_installed = require("config.languages").parsers
    end,
  },
}
