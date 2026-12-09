-- Run with nvim-dap and the C++ parser and its locals query on the runtime path:
-- nvim --headless -u NONE --cmd "set rtp+=.,/path/to/nvim-dap" -l tests/cpp_shadowing.lua
local plugin = require 'nvim-dap-virtual-text'
local buf = vim.api.nvim_get_current_buf()
local path = vim.fn.tempname() .. '.cpp'
vim.api.nvim_buf_set_name(buf, path)
vim.bo[buf].filetype = 'cpp'
vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
  '#include <iostream>',
  'int main() {',
  '  int i = 10;',
  '  for (int i = 0; i < 13; i++) {',
  '    std::cout << i;',
  '  }',
  '  std::cout << i;',
  '}',
})
assert(vim.treesitter.get_parser(buf, 'cpp'))
assert(vim.treesitter.query.get('cpp', 'locals'), 'missing C++ locals query')

-- CodeLLDB returns a single Local variable named i at each breakpoint. The fixture stops
-- inside and after the loop; expected lists the one-based source lines that own that binding.
local function check(line, column, value, expected)
  local frame = {
    line = line,
    column = column,
    source = { path = path },
    scopes = { { name = 'Local', variables = { { name = 'i', value = value } } } },
  }
  plugin.refresh { current_frame = frame }
  local marks = vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true, type = 'virt_text' })
  local rows = {}
  for _, mark in ipairs(marks) do
    assert(mark[4].virt_text[1][1] == 'i = ' .. value)
    table.insert(rows, mark[2] + 1)
  end
  assert(
    vim.deep_equal(rows, expected),
    ('stop %d: expected %s, got %s'):format(line, vim.inspect(expected), vim.inspect(rows))
  )
end

plugin.setup { virt_text_pos = 'eol' }
check(5, 18, '0', { 4 })
check(7, 16, '10', { 3 })
plugin.setup { only_first_definition = false }
check(5, 18, '0', { 4 })
plugin.setup { all_references = true }
check(5, 18, '0', { 4, 5 })
check(7, 16, '10', { 3, 7 })
print 'PASS C++ loop shadowing'
