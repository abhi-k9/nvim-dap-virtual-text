-- Use real nvim-dap session code and the same stub transport as tests/listeners.lua.
local api = vim.api
local dap = require 'dap'
local Session = require 'dap.session'
local id = 'nvim-dap-virtual-text'
local plugin = require(id)
local buf = api.nvim_get_current_buf()
local path = vim.fn.tempname() .. '.lua'
api.nvim_buf_set_name(buf, path)
vim.bo[buf].filetype = 'lua'
api.nvim_buf_set_lines(buf, 0, -1, false, { 'local value = 123' })
vim.treesitter.query.set('lua', 'locals', '(identifier) @local.definition')
local function marks()
  local result = {}
  for _, m in ipairs(api.nvim_buf_get_extmarks(buf, api.nvim_get_namespaces()[id], 0, -1, { details = true })) do
    result[#result + 1] = m[4].virt_text[1][1]
  end
  return result
end
local function frame(n, name)
  return { id = n or 1, name = name or 'foo', line = 1, column = 1, source = { path = path } }
end
local next_id = 0
local function paused(opts)
  next_id = next_id + 1
  local sent = {}
  local f = frame()
  f.scopes = {
    {
      name = 'Locals',
      variablesReference = 101,
      variables = {
        { name = 'value', value = 'old', variablesReference = 0 },
      },
    },
  }
  local s = setmetatable({
    id = next_id,
    config = { name = 'simulated', type = 'test' },
    capabilities = {},
    stopped_thread_id = 1,
    threads = { { id = 1, stopped = true, frames = { f } } },
    current_frame = f,
    sign_group = 'dap_test',
    dirty = {},
    message_callbacks = {},
    message_requests = {},
    seq = 1,
    client = {
      write = function(packet)
        sent[#sent + 1] = vim.json.decode(assert(packet:match '\r\n\r\n(.*)$'))
      end,
    },
  }, { __index = Session })
  plugin.setup(
    vim.tbl_extend(
      'force',
      { enabled = true, all_frames = false, virt_text_pos = 'eol', clear_on_continue = true },
      opts or {}
    )
  )
  dap.set_session(s)
  plugin.refresh()
  assert(marks()[1] == 'value = old')
  return s, sent
end
-- The real dispatcher schedules listeners, and those listeners can queue one redraw.
local function receive(s, message)
  Session.handle_body(s, vim.json.encode(message))
  local done = false
  vim.schedule(function()
    done = true
  end)
  assert(vim.wait(1000, function()
    return done
  end, 5))
  vim.wait(0)
end
local function response(s, req, body, err)
  receive(
    s,
    { type = 'response', command = req.command, request_seq = req.seq, success = not err, body = body, message = err }
  )
end
local function event(s, name, body)
  receive(s, { type = 'event', event = name, body = body })
end
for _, cmd in ipairs { 'continue', 'next', 'stepIn', 'stepOut', 'stepBack', 'reverseContinue' } do
  local s, sent = paused()
  Session._step(s, cmd)
  response(s, sent[1], cmd == 'continue' and { allThreadsContinued = true } or nil)
  assert(#marks() == 0, cmd .. ' left values on screen')
  -- nvim-dap can retain current_frame until it gets another event.
  vim.cmd 'DapVirtualTextForceRefresh'
  plugin.disable()
  plugin.enable()
  assert(#marks() == 0, cmd .. ' resurrected a running frame')
end

local function stop(s)
  event(s, 'stopped', { threadId = 1, reason = 'breakpoint', preserveFocusHint = true })
end

-- Neither a successful resume nor another stop permits querying an old frame.
for _, resumed in ipairs { true, false } do
  local s, sent = paused { all_frames = true }
  s:request('stackTrace', { threadId = 1, startFrame = 0 }, function() end)
  if resumed then
    s:_step 'continue'
    response(s, sent[2], { allThreadsContinued = true })
  else
    stop(s)
  end
  response(s, sent[1], { stackFrames = { frame(77, 'old_frame') } })
  assert(#sent == 2, 'issued stale scopes request')
end

do
  local s, sent = paused { all_frames = true }
  stop(s)
  response(s, sent[1], { stackFrames = { frame(7, 'recur'), frame(8, 'recur'), frame(9, 'wrapper') } })
  local ids = vim.tbl_map(function(packet)
    assert(packet.command == 'scopes')
    return packet.arguments.frameId
  end, vim.list_slice(sent, 2))
  assert(vim.deep_equal(ids, { 7, 8, 9 }), vim.inspect(ids))
end

do
  local s, sent = paused { clear_on_continue = false }
  stop(s)
  response(s, sent[1], { stackFrames = { frame(10, 'newframe') } })
  assert(sent[2].command == 'scopes')
  response(s, sent[2], nil, 'scopes unavailable')
  assert(#marks() == 0, 'failed scopes retained previous values')
  s:_request_scopes(s.current_frame)
  response(s, sent[3], { scopes = { { name = 'Locals', variablesReference = 2 } } })
  response(s, sent[4], { variables = { { name = 'value', value = 'recovered' } } })
  assert(marks()[1] == 'value = recovered')
end

-- nvim-dap removes the exiting thread but can leave current_frame pointing
-- at it. No queued or manual redraw may bring that thread's values back.
do
  local s = paused { clear_on_continue = false }
  s.threads[2] = { id = 2, stopped = false }
  event(s, 'thread', { reason = 'exited', threadId = 2 })
  assert(marks()[1] == 'value = old', 'another thread cleared the selected frame')
  event(s, 'thread', { reason = 'exited', threadId = 1 })
  assert(#marks() == 0, 'exited thread retained annotations')
  plugin.refresh()
  assert(#marks() == 0, 'manual refresh restored an exited thread')
end

-- An adapter can return a fresh table for a frame already selected by
-- nvim-dap. Repeated IDs belong to one stop, even when paged replies overlap.
do
  local s = paused { all_frames = true }
  local copy = vim.deepcopy(s.current_frame)
  copy.scopes[1].variables[1].value = 'stale'
  local caller = vim.deepcopy(copy)
  caller.id = 2
  caller.scopes[1].variables[1].value = 'caller'
  s.threads[1].frames = { copy, caller, vim.deepcopy(caller) }
  plugin.refresh()
  local labels = marks()
  table.sort(labels)
  assert(vim.deep_equal(labels, { 'value = caller', 'value = old' }), vim.inspect(labels))
end

-- The callback can synchronously trigger another refresh. Its old pass
-- must not append a label after the replacement has finished.
do
  local s = paused()
  local config = require('nvim-dap-virtual-text.config').options
  local default = config.display_callback
  config.display_callback = function()
    config.display_callback = default
    s.current_frame = vim.deepcopy(s.current_frame)
    s.current_frame.scopes[1].variables[1].value = 'new'
    plugin.refresh()
    return 'stale'
  end
  plugin.refresh()
  assert(vim.deep_equal(marks(), { 'value = new' }))
end

-- Older DAP clients may change focus without an on_session notification.
do
  paused()
  local config = require('nvim-dap-virtual-text.config').options
  local default, focused = config.display_callback, dap.session
  config.display_callback = function()
    dap.session = function()
      return nil
    end
    return 'stale'
  end
  plugin.refresh()
  config.display_callback, dap.session = default, focused
  assert(#marks() == 0, 'a formatter outlived the focused session')
end

-- A failed reload leaves nvim-dap's old scopes on that frame. Hide only the
-- affected frame and accept fresh values when its next request succeeds.
do
  local s, sent = paused { all_frames = true }
  local extra = frame(2, 'caller')
  extra.scopes = { { variablesReference = 102, variables = { { name = 'value', value = 'caller' } } } }
  s.threads[1].frames[2] = extra
  plugin.refresh()
  assert(#marks() == 2)
  s:_request_scopes(extra)
  response(s, sent[1], nil, 'caller unavailable')
  assert(vim.deep_equal(marks(), { 'value = old' }), 'stale caller survived failed reload')
  s:_request_scopes(extra)
  response(s, sent[2], { scopes = { { name = 'Locals', variablesReference = 102 } } })
  response(s, sent[3], { variables = { { name = 'value', value = 'new caller' } } })
  assert(#marks() == 2 and vim.tbl_contains(marks(), 'value = new caller'))
end

paused()
plugin.setup { enabled = false, enable_commands = false }
assert(not plugin.is_enabled() and #marks() == 0)
assert(vim.fn.exists ':DapVirtualTextInspect' == 0)
plugin.setup { enabled = true, enable_commands = true }
assert(vim.fn.exists ':DapVirtualTextInspect' == 2 and marks()[1] == 'value = old')
for _, bad in ipairs {
  { virt_text_pos = 'float' },
  { virt_text_win_col = -1 },
  { filter_references_pattern = '[' },
  { all_frames = 'yes' },
  { display_callback = 42 },
  { separator = false },
  { max_value_width = 1.2 },
} do
  assert(not pcall(plugin.setup, bad), vim.inspect(bad))
end
plugin.refresh()
assert(marks()[1] == 'value = old', 'bad options leaked into active configuration')
print 'PASS resume, stale replies, recursive frames, failed scopes and reconfiguration'
