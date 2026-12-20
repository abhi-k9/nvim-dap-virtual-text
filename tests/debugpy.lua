-- Optional end-to-end test. Use the Python interpreter containing debugpy
-- for both the adapter and the debuggee, independent of the user's config.
local python = assert(arg[1], 'pass the path to a Python interpreter with debugpy')
local api = vim.api
-- -u NONE skips normal plugin startup. Load nvim-dap's command definitions
-- so stepping follows the same path as an interactive Neovim session.
vim.cmd.runtime 'plugin/dap.lua'
local dap = require 'dap'
local plugin = require 'nvim-dap-virtual-text'
local path = vim.fn.fnamemodify('tests/fixtures/stepping.py', ':p')
vim.cmd.edit(vim.fn.fnameescape(path))
local buf = api.nvim_get_current_buf()
vim.bo[buf].filetype = 'python'
plugin.setup { virt_text_pos = 'eol', clear_on_continue = true }
dap.adapters.python = { type = 'executable', command = python, args = { '-m', 'debugpy.adapter' } }

local function labels()
  local ns = api.nvim_get_namespaces()['nvim-dap-virtual-text']
  local result = {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
    local label = mark[4].virt_text[1]
    result[label[1]] = label[2]
  end
  return result
end

local function wait_for(label)
  if not vim.wait(15000, function()
    return labels()[label] ~= nil
  end, 20) then
    error(('expected %s, got %s'):format(label, vim.inspect(labels())))
  end
end

-- Locate the two statements in the source so comments can move freely.
assert(vim.fn.search('count += 1', 'w') > 0)
vim.cmd 'DapToggleBreakpoint'
dap.run {
  type = 'python',
  name = 'step over',
  request = 'launch',
  program = path,
  pythonPath = python,
  console = 'internalConsole',
}
wait_for 'count = 1'
vim.cmd 'DapStepOver'
wait_for 'count = 2'
assert(not labels()['count = 1'] and labels()['count = 2'] == 'NvimDapVirtualTextChanged')
assert(vim.fn.search('limit$', 'w') > 0)
vim.cmd 'DapVirtualTextShowMember'
wait_for 'limit = 2'
vim.cmd 'DapContinue'
assert(
  vim.wait(15000, function()
    return not dap.session() and not next(labels())
  end, 20),
  'debugger did not clean up after exit'
)
print 'PASS debugpy breakpoint, step, member lookup and exit'
