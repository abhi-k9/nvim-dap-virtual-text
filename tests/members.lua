-- Use a real syntax tree and a simulated adapter. Retained callbacks let us step or edit
-- between requesting children and receiving them, with one fixture for both supported languages.
local lang = assert(arg[1], 'expected python or php')
local api = vim.api
local dap = require 'dap'
local id = 'nvim-dap-virtual-text'
local plugin = require(id)
plugin.setup { virt_text_pos = 'inline' }
local php = lang == 'php'
local buf = api.nvim_get_current_buf()
local path = vim.fn.tempname() .. (php and '.php' or '.py')
api.nvim_buf_set_name(buf, path)
vim.bo[buf].filetype = lang
local line = php and '<?php $this->id + $this->size;' or 'self.id + self.size'
api.nvim_buf_set_lines(buf, 0, -1, false, { line })
local root = { name = php and '$this' or 'self', value = 'Object', variablesReference = 42 }
local frame = { id = 1, source = { path = path }, line = 1, scopes = { { variables = { root } } } }
local session = {
  id = 1,
  config = { name = 'members' },
  current_frame = frame,
  stopped_thread_id = 1,
  threads = { { frames = { frame } } },
}
local requests = {}
function session:request(cmd, args, callback)
  assert(self == session)
  assert(cmd == 'variables' and args.variablesReference == 42)
  table.insert(requests, callback)
end
local function show(field)
  api.nvim_win_set_cursor(0, { 1, assert(line:find(field, 1, true)) - 1 })
  vim.cmd 'DapVirtualTextShowMember'
end
local function annotated(field, value)
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, api.nvim_get_namespaces()[id], 0, -1, { details = true })) do
    if mark[3] == line:find(field, 1, true) + #field - 1 and mark[4].virt_text[1][1] == ' = ' .. value then
      return true
    end
  end
  return false
end
dap.set_session(session)
plugin.refresh()
assert(#requests == 0)
show 'id'
show 'size'
assert(#requests == 1)
local body = { variables = { { name = 'id', value = '5' }, { name = 'size', value = '2' } } }
requests[1](nil, body)
vim.wait(0)
assert(annotated('id', '5') and annotated('size', '2'))
show 'id'
assert(#requests == 1)
local stopped = dap.listeners.before.event_stopped[id]
stopped(session, { threadId = 1, reason = 'step' })
plugin.refresh()
assert(not annotated('id', '5'))
show 'id'
assert(#requests == 2)
stopped(session, { threadId = 1, reason = 'step' })
requests[2](nil, body)
vim.wait(0)
assert(not annotated('id', '5'))
show 'id'
requests[3]({ message = 'unavailable' }, nil)
show 'id'
assert(#requests == 4)
api.nvim_buf_set_lines(buf, 0, 0, false, { ' ' })
requests[4](nil, body)
vim.wait(0)
assert(not annotated('id', '5'))

-- Editing a field can keep the same root reference. Invalidate both cached
-- children and pending lookups, but keep the cache for failed edits.
api.nvim_buf_set_lines(buf, 0, -1, false, { line })
stopped(session, { threadId = 1, reason = 'step' })
show 'id'
requests[5](nil, body)
vim.wait(0)
assert(annotated('id', '5'))
for _, cmd in ipairs { 'setVariable', 'setExpression' } do
  local count = #requests
  local listener = dap.listeners.after[cmd][id]
  listener(session, { message = 'read only' }, nil, {}, 1)
  show 'id'
  assert(#requests == count)
  listener(session, nil, { value = '9' }, {}, 2)
  vim.wait(0)
  assert(not annotated('id', '5'))
  show 'id'
  assert(#requests == count + 1)
  listener(session, nil, { value = '10' }, {}, 3)
  requests[count + 1](nil, body)
  vim.wait(0)
  assert(not annotated('id', '5'))
  show 'id'
  requests[count + 2](nil, body)
  vim.wait(0)
  assert(annotated('id', '5'))
end
-- A rename leaves the changedtick intact. Neither the delayed reply nor a
-- new lookup in a pattern-matching sibling may annotate the renamed buffer.
stopped(session, { threadId = 1, reason = 'step' })
show 'id'
local pending = #requests
api.nvim_buf_set_name(buf, path .. '1')
requests[pending](nil, body)
vim.wait(0)
assert(not require('nvim-dap-virtual-text.members').annotations(session, frame))
frame.source.path = path .. '[1]'
stopped(session, { threadId = 1, reason = 'step' })
show 'id'
assert(#requests == pending)
-- Disabling while focused on a different session must discard the original
-- session's children and callbacks too, even if the adapter reuses the ID.
frame.source.path = api.nvim_buf_get_name(buf)
show 'id'
local last = #requests
assert(last == pending + 1)
dap.set_session { id = 2, config = { name = 'other' } }
plugin.disable()
dap.set_session(session)
plugin.enable()
requests[last](nil, body)
vim.wait(0)
assert(not annotated('id', '5'), 'disabled session accepted a pending response')
show 'id'
assert(#requests == last + 1, 'disable retained cached children')
print('PASS on-demand members and mutations for ' .. lang)
