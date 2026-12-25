-- Run by image.sh inside LazyVim, with a file of the game open whose last line is a mistake.
local function finish(verdict)
  io.stdout:write(verdict .. "\n")
  vim.cmd(vim.startswith(verdict, "PASS") and "qall!" or "cquit 1")
end

local function client()
  return vim.lsp.get_clients({ bufnr = 0, name = "clangd" })[1]
end
if not vim.wait(60000, function() return client() ~= nil and client().initialized end, 100) then
  return finish("FAIL: no clangd for this file")
end
local others = vim.tbl_filter(function(c) return c.name ~= "clangd" end, vim.lsp.get_clients({ bufnr = 0 }))
if #others > 0 then
  return finish("FAIL: another language server is here too: " .. others[1].name)
end

local program = vim.uv.fs_realpath(vim.fn.exepath(client().config.cmd[1]))
if not vim.startswith(program, "/usr/lib/llvm") then
  return finish("FAIL: this clangd is not Alpine's: " .. program)
end

local function mistake()
  for _, found in ipairs(vim.diagnostic.get(0)) do
    if found.message:find("nobody_wrote_this", 1, true) then return found end
  end
end
if not vim.wait(60000, function() return mistake() ~= nil end, 200) then
  return finish("FAIL: clangd did not see the mistake")
end
if #vim.diagnostic.get(0) > 1 then
  return finish("FAIL: clangd sees more than the one mistake:\n" .. vim.inspect(vim.diagnostic.get(0)))
end

vim.fn.search("rmp::ui::button")
vim.fn.search("button")
local where = vim.lsp.util.make_position_params(0, client().offset_encoding)
local answer = client():request_sync("textDocument/definition", where, 30000, 0)
local target = answer and answer.result and (answer.result[1] or answer.result)
local file = target and (target.uri or target.targetUri) or ""
if not file:find("rmp/ui", 1, true) then
  return finish("FAIL: the definition of rmp::ui::button() is not in the framework: " .. file)
end

if not vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] then
  return finish("FAIL: the file is not coloured")
end
finish(("PASS: %s sees the mistake, and finds rmp::ui::button() in %s"):format(program, file))
