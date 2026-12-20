-- Exercise real Lua captures and extmarks, including when only a pattern match is open.
local api = vim.api
local plugin = require 'nvim-dap-virtual-text'
local source = require 'nvim-dap-virtual-text.source'
local ns = api.nvim_get_namespaces()['nvim-dap-virtual-text']
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, 'p')
local function file(name)
  local path = dir .. '/' .. name .. '.lua'
  assert(vim.fn.writefile({ 'local x = 1' }, path) == 0)
  return path
end
local function load(path)
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  vim.bo[buf].filetype = 'lua'
  return buf
end
local function marks(buf)
  return api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
end
local frame = {
  id = 1,
  line = 1,
  column = 8,
  source = {},
  scopes = { { variables = { { name = 'x', value = '42' } } } },
}
local session = { id = 17, current_frame = frame }
plugin.setup { virt_text_pos = 'eol' }
local function render(path, expected)
  frame.source.path = path
  local count = #api.nvim_list_bufs()
  plugin.refresh(session)
  assert(#api.nvim_list_bufs() == count, 'created a buffer for ' .. tostring(path))
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      local values = marks(buf)
      if buf == expected then
        assert(#values == 1 and values[1][4].virt_text[1][1] == 'x = 42', tostring(path) .. vim.inspect(values))
      else
        assert(#values == 0, tostring(path) .. ' annotated ' .. api.nvim_buf_get_name(buf) .. vim.inspect(values))
      end
    end
  end
end
local other = load(file 'sample1')
local path = file 'sample[1]'
render(dir .. '/sample2.lua')
render(path)
local unloaded = vim.fn.bufadd(path)
render(path)
assert(not api.nvim_buf_is_loaded(unloaded))
local target = load(path)
api.nvim_buf_set_lines(target, 0, -1, false, { 'local x = 99' })
render(path, target)
assert(api.nvim_buf_get_lines(target, 0, 1, false)[1] == 'local x = 99')
api.nvim_set_current_buf(target)
api.nvim_win_set_cursor(0, { 1, 6 })
api.nvim_buf_set_name(target, path .. '.old')
assert(#marks(target) == 0, 'rename retained extmarks')
assert(not require('nvim-dap-virtual-text.renderer').inspect(), 'rename retained inspect data')
render(path)
local replacement = load(path)
render(path, replacement)
api.nvim_buf_delete(replacement, { force = true })
render(path)
replacement = load(path)
render(path, replacement)
local uri = require 'vim.uri'
local from_fname = uri.from_fname or uri.uri_from_fname
render(from_fname(path):gsub('^file:///', 'file://localhost/'), replacement)
local names = { 'cash$HOME %23 # 雪', 'sample[2]' }
if vim.fn.has 'win32' == 0 then
  vim.list_extend(names, { 'sample?', 'sample*' })
end
for _, name in ipairs(names) do
  local literal = file(name)
  render(literal)
  local exact = load(literal)
  render(literal, exact)
  render(from_fname(literal), exact)
end
-- A URI can carry another URL in its query. Only the leading authority
-- belongs to the source. Neither query nor fragment is part of the filename.
local short_uri = from_fname(path):gsub('^file:///', 'file:/')
assert(not source.buffer {})
assert(not source.buffer(path .. '\0junk'))
render(short_uri .. '?ref=https://example.org', replacement)
local remote = 'jdt+test://host/Foo[1].lua?x=%23#id'
render(remote)
local custom = api.nvim_create_buf(false, true)
api.nvim_buf_set_name(custom, remote)
vim.bo[custom].filetype = 'lua'
api.nvim_buf_set_lines(custom, 0, -1, false, { 'local x = 2' })
render(remote, custom)

-- A source reference belongs to one adapter session, even with a local path hint.
frame.source.sourceReference = 4
render(path)
api.nvim_buf_set_name(custom, 'dap-src://17/4/' .. path)
render(path, custom)
session.id = 18
render(path)
-- A reference without a path still has a unique nvim-dap buffer name.
api.nvim_buf_set_name(custom, 'dap-src://18/4/')
render(nil, custom)
frame.source.sourceReference = 0
-- Session restoration can suppress buffer events. Recover a live source
-- and reject stale index entries without loading a missing file.
local restored = file 'restored'
render(restored)
vim.cmd('noautocmd edit! ' .. vim.fn.fnameescape(restored))
local live = api.nvim_get_current_buf()
vim.bo[live].filetype = 'lua'
render(restored, live)
api.nvim_win_set_cursor(0, { 1, 6 })
vim.cmd('noautocmd file ' .. vim.fn.fnameescape(restored .. '.old'))
assert(not require('nvim-dap-virtual-text.renderer').inspect(), 'suppressed rename retained inspect data')
assert(not source.buffer(restored))
assert(source.buffer(restored .. '.old') == live)
local hidden = file 'hidden[1]'
vim.cmd('noautocmd edit! ' .. vim.fn.fnameescape(hidden))
local hidden_buf = api.nvim_get_current_buf()
vim.bo[hidden_buf].filetype = 'lua'
api.nvim_set_current_buf(live)
render(hidden, hidden_buf)
render(hidden, hidden_buf)
local alias = dir .. '/alias.lua'
if vim.uv.fs_symlink(path, alias) then
  render(alias, replacement)
  assert(vim.uv.fs_unlink(alias))
  assert(vim.uv.fs_symlink(api.nvim_buf_get_name(other), alias))
  render(alias, other)
  local actual = file 'actual'
  local link = dir .. '/linked.lua'
  assert(vim.uv.fs_symlink(actual, link))
  local linked = load(link)
  render(actual, linked)
  render(actual, linked)
  api.nvim_buf_delete(linked, { force = true })
  render(actual)

  -- Resolve '..' after traversing the link. A lexical collapse would pick sample1.lua above.
  vim.fn.mkdir(dir .. '/nested/inner', 'p')
  assert(vim.uv.fs_symlink(dir .. '/nested/inner', dir .. '/via', { dir = true }))
  local nested = load(file 'nested/sample1')
  render(dir .. '/via/../sample1.lua', nested)
end
if not vim.uv.fs_stat(dir .. '/Sample1.lua') then
  render(file 'Sample1')
end
assert(source.buffer(path) == replacement)
vim.fn.delete(dir, 'rf')
print 'PASS exact source identity, replacement and adapter isolation'
