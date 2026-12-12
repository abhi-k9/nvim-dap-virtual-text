-- Exercise the installed queries as well as broken query and missing source
-- paths. Rows in these assertions use the debugger's one-based numbering.
local api = vim.api
local plugin = require 'nvim-dap-virtual-text'
local ns = api.nvim_get_namespaces()['nvim-dap-virtual-text']
local function render(lang, lines, row, col, variables, opts)
  local buf = api.nvim_create_buf(true, false)
  api.nvim_set_current_buf(buf)
  local path = vim.fn.tempname() .. '.' .. lang
  api.nvim_buf_set_name(buf, path)
  vim.bo[buf].filetype = lang
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local frame = {
    id = 1,
    line = row,
    column = col,
    source = { path = path },
    scopes = {
      { presentationHint = 'locals', variables = variables },
    },
  }
  plugin.setup(vim.tbl_extend('force', {
    virt_text_pos = 'eol',
    all_references = false,
    virt_lines = false,
    virt_text_win_col = false,
  }, opts or {}))
  plugin.refresh { current_frame = frame }
  return api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
end
local x = { { name = 'x', value = '42' } }
local lua = { 'local x = 1', 'local function f(x)', '  return x', 'end', 'print(x)' }
local python = { 'x = 1', 'def f(x):', '    return x', 'print(x)' }
for lang, lines in pairs { lua = lua, python = python } do
  local function check(row, refs, expected)
    local marks = render(lang, lines, row, 10, x, { all_references = refs })
    local positions = vim.tbl_map(function(m)
      return m[2] + 1
    end, marks)
    assert(vim.deep_equal(positions, expected), lang .. ' ' .. vim.inspect(positions))
  end
  check(3, false, { 2 })
  check(3, true, { 2, 3 })
  check(#lines, true, { 1, #lines })
end
assert(#render('lua', { 'local f = function(x) return x end' }, 1, 30, x) == 1)

-- Before the inner declaration, references later in the block belong to
-- a different binding. After it executes only the inner pair should render.
local block = { 'local x = 1', 'do', '  print(x)', '  local x = 2', '  print(x)', 'end' }
for row, expected in pairs { [3] = { 1, 3 }, [5] = { 4, 5 } } do
  local marks = render('lua', block, row, 9, x, { all_references = true })
  local positions = vim.tbl_map(function(m)
    return m[2] + 1
  end, marks)
  assert(vim.deep_equal(positions, expected), vim.inspect(positions))
end

-- Separators are presentation. They must not defeat deduplication.
local grouped = render('lua', { 'local x = 1', 'print(x,x,x)' }, 2, 8, x, { all_references = true, virt_lines = true })
assert(#grouped == 2 and #grouped[2][4].virt_lines[1] == 1, vim.inspect(grouped))
local line = '\tlocal a, b = 1, 2'
local vars = { { name = 'a', value = '界' }, { name = 'b', value = '2' } }
local labels = render('lua', { '-- header', line }, 2, 10, vars, { virt_text_pos = 'inline', virt_text_win_col = 1 })
local start = vim.fn.strdisplaywidth(line) + 1
assert(labels[1][4].virt_text_win_col == start, vim.inspect(labels))
assert(labels[1][4].virt_text[1][1] == 'a = 界,')
assert(labels[2][4].virt_text_win_col == start + vim.fn.strdisplaywidth 'a = 界,' + 1)
local multiline = render('lua', { 'local x = 1' }, 1, 8, { { name = 'x', value = 'one\ntwo' } })
assert(multiline[1][4].virt_text[1][1] == 'x = one two')
-- Existing URI buffers must not be re-encoded as local file names.
local source = require 'nvim-dap-virtual-text.source'
local current = api.nvim_get_current_buf()
local path = vim.fn.tempname() .. ' file.lua'
api.nvim_buf_set_name(current, path)
assert(source.buffer('file://' .. path:gsub(' ', '%%20')) == current)
local uri = 'jdt://contents/library/internal/Foo.class'
api.nvim_buf_set_name(current, uri)
assert(source.buffer(uri) == current)
local before = #api.nvim_list_bufs()
plugin.refresh {
  current_frame = { source = { path = vim.fn.tempname() .. '/missing.lua' }, scopes = { { variables = x } } },
}
assert(#api.nvim_list_bufs() == before, 'render created a buffer for an unavailable source')

-- One bad query must not abort the entire refresh or warn on every step.
local messages = {}
local notify = vim.notify
vim.notify = function(message)
  table.insert(messages, message)
end
vim.treesitter.query.set('lua', 'locals', '(invalid_node_kind) @local.definition')
for _ = 1, 2 do
  assert(#render('lua', { 'local x = 1' }, 1, 1, x) == 0)
end
vim.notify = notify
assert(#messages == 1 and messages[1]:find 'lua' and messages[1]:find 'locals', vim.inspect(messages))
print 'PASS lexical bindings, grouping, display columns and source errors'
