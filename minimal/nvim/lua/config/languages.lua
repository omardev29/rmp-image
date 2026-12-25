-- What a game is written in. Any other: :TSInstall NAME.
local M = {}

M.parsers = {
  "bash", "c", "cmake", "cpp", "diff", "json", "lua", "luadoc", "markdown", "markdown_inline",
  "printf", "python", "query", "regex", "toml", "vim", "vimdoc", "yaml",
}

-- For the image's build: LazyVim builds what is missing as it loads, and this waits for all of it.
function M.wait()
  local treesitter = require("nvim-treesitter")
  local missing
  vim.wait(600000, function()
    local built = treesitter.get_installed("parsers")
    missing = vim.tbl_filter(function(parser)
      return not vim.tbl_contains(built, parser)
    end, M.parsers)
    return #missing == 0
  end, 200)
  if #missing > 0 then
    io.stderr:write("no parser for " .. table.concat(missing, ", ") .. "\n")
    vim.cmd("cquit 1")
  end
end

return M
