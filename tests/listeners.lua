-- Drive the plugin's listeners directly to vary response order and session focus.
local dap = require 'dap'
local Session = require 'dap.session'
local plugin_id = 'nvim-dap-virtual-text'
local plugin = require(plugin_id)
local buf = vim.api.nvim_get_current_buf()
local path = vim.fn.tempname() .. '.lua'
vim.api.nvim_buf_set_name(buf, path)
vim.bo[buf].filetype = 'lua'
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'local value = 1' })
vim.treesitter.query.set('lua', 'locals', '(identifier) @local.definition')

-- Keep nvim-dap's scope loader but record its outgoing requests. Tests deliver callbacks in a
-- chosen order to exercise late replies, focus changes and cleanup without launching an adapter.
local next_id = 0
local function session()
  next_id = next_id + 1
  local frames = {
    { id = 41, name = 'inner', source = { path = path }, line = 1 },
    { id = 73, name = 'outer', source = { path = path }, line = 1 },
  }
  local s = {
    id = next_id,
    config = { name = 'simulated' },
    stopped_thread_id = 1,
    threads = { { frames = frames } },
    current_frame = frames[1],
    requests = {},
    _request_scopes = Session._request_scopes,
  }
  function s:request(command, args, callback)
    table.insert(self.requests, { command = command, args = args, callback = callback })
  end
  function s:close()
    -- Mirror the registry update in nvim-dap's dap.session on_close hook.
    dap.sessions()[self.id] = nil
    dap.set_session(nil)
  end
  dap.set_session(s)
  return s
end

local function stack_trace(s, err, body)
  dap.listeners.before.stackTrace[plugin_id](s, err, body, { threadId = 1 }, 1)
  dap.listeners.after.stackTrace[plugin_id](s, err, body, { threadId = 1 }, 1)
end

local function test(name, all_frames, run)
  plugin.setup { enabled = true, all_frames = all_frames, virt_text_pos = 'eol' }
  while dap.session() do
    dap.close()
  end
  local ok, err = pcall(run, session())
  if ok then
    print('PASS ' .. name)
  else
    io.stderr:write('FAIL ' .. name .. ': ' .. tostring(err) .. '\n')
  end
  return ok
end

local function rendered_values()
  local marks = vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true, type = 'virt_text' })
  return vim.tbl_map(function(mark)
    return mark[4].virt_text[1][1]
  end, marks)
end

local function equal(actual, expected)
  assert(vim.deep_equal(actual, expected), 'expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual))
end

local function deliver_variables(s, request, value)
  local response = { variables = { { name = 'value', value = value } } }
  equal(request.command, 'variables')
  -- Match nvim-dap dispatch order: the request callback populates the scope before after.variables runs.
  request.callback(nil, response)
  dap.listeners.after.variables[plugin_id](s, nil, response, request.args, 3)
  vim.wait(0) -- Drain the scheduled automatic refresh.
end

local results = {}
results[#results + 1] = test('all frames request scopes', true, function(s)
  stack_trace(s, nil, { stackFrames = s.threads[1].frames })
  local ids = {}
  for _, request in ipairs(s.requests) do
    equal(request.command, 'scopes')
    table.insert(ids, request.args.frameId)
  end
  table.sort(ids)
  equal(ids, { 41, 73 })
end)
results[#results + 1] = test('stopped dispatcher requests scopes once per frame', true, function(s)
  local sent = {}
  s.client = {
    write = function(packet)
      table.insert(sent, vim.json.decode(assert(packet:match '\r\n\r\n(.*)$')))
    end,
  }
  s.seq = 1
  s.message_callbacks = {}
  s.message_requests = {}
  s.dirty = {}
  s.sign_group = 'listener_test'
  s.request = Session.request
  Session.event_stopped(s, { threadId = 1, reason = 'step', preserveFocusHint = true })
  equal(sent[1].command, 'stackTrace')
  Session.handle_body(
    s,
    vim.json.encode {
      type = 'response',
      command = 'stackTrace',
      request_seq = sent[1].seq,
      success = true,
      body = { stackFrames = s.threads[1].frames },
    }
  )
  assert(vim.wait(1000, function()
    return #sent >= 3
  end))
  local ids = {}
  for i = 2, #sent do
    equal(sent[i].command, 'scopes')
    table.insert(ids, sent[i].arguments.frameId)
  end
  equal(ids, { 41, 73 })
end)
results[#results + 1] = test('adapter error', true, function(s)
  stack_trace(s, { message = 'unknown thread' }, nil)
  equal(s.requests, {})
end)
results[#results + 1] = test('empty stack', true, function(s)
  stack_trace(s, nil, { stackFrames = {} })
  equal(s.requests, {})
end)
results[#results + 1] = test('current frame while stepping', false, function(s)
  for i, frame in ipairs(s.threads[1].frames) do
    s.current_frame = frame
    s:_request_scopes(frame) -- nvim-dap requests the selected frame before after.stackTrace
    stack_trace(s, nil, { stackFrames = s.threads[1].frames })
    equal(#s.requests, 1)
    equal(s.requests[1].args, { frameId = frame.id })
    s.requests[1].callback(nil, { scopes = { { variablesReference = i } } })
    deliver_variables(s, s.requests[2], tostring(i))
    equal(rendered_values(), { 'value = ' .. i })
    s.requests = {}
  end
end)
results[#results + 1] = test('toggle disables all frames', true, function(s)
  vim.cmd 'DapVirtualTextToggle'
  equal(plugin.is_enabled(), false)
  stack_trace(s, nil, { stackFrames = s.threads[1].frames })
  dap.listeners.after.variables[plugin_id](s, nil, { variables = {} }, { variablesReference = 1 }, 2)
  equal(s.requests, {})
  equal(rendered_values(), {})
  vim.cmd 'DapVirtualTextToggle'
  equal(plugin.is_enabled(), true)
end)

results[#results + 1] = test('late variables after session switch', false, function(previous)
  local function request_variables(s)
    s:_request_scopes(s.current_frame)
    s.requests[1].callback(nil, { scopes = { { variablesReference = 1 } } })
    return s.requests[2]
  end

  local pending = request_variables(previous)
  local focused = session()
  deliver_variables(focused, request_variables(focused), 'focused')
  equal(rendered_values(), { 'value = focused' })
  deliver_variables(previous, pending, 'previous')
  equal(rendered_values(), { 'value = focused' })
end)

local function show_value(s, value)
  s.current_frame.scopes = { { variables = { { name = 'value', value = value } } } }
  plugin.refresh(s)
  equal(rendered_values(), { 'value = ' .. value })
end

local function marks()
  return vim.api.nvim_buf_get_extmarks(buf, vim.api.nvim_get_namespaces()[plugin_id], 0, -1, { details = true })
end

results[#results + 1] = test('background exit and termination preserve focused extmarks', false, function(background)
  local focused = session()
  show_value(focused, 'focused')
  local expected = marks()
  dap.listeners.after.event_exited[plugin_id](background, { exitCode = 0 })
  equal(marks(), expected)
  Session.event_terminated(background, {})
  dap.listeners.after.event_terminated[plugin_id](background, {})
  equal(marks(), expected)
end)

results[#results + 1] = test('termination transfers display to the remaining session', false, function(remaining)
  show_value(remaining, 'remaining')
  local closing = session()
  show_value(closing, 'closing')
  dap.listeners.after.event_exited[plugin_id](closing, { exitCode = 0 })
  equal(rendered_values(), {})
  Session.event_terminated(closing, {})
  dap.listeners.after.event_terminated[plugin_id](closing, {})
  equal(dap.session(), remaining)
  equal(rendered_values(), { 'value = remaining' })
end)

results[#results + 1] = test('direct close clears the last session', false, function(s)
  show_value(s, 'closing')
  dap.close()
  equal(dap.session(), nil)
  equal(rendered_values(), {})
end)

results[#results + 1] = test('transport close clears marks outside the fast event', false, function(s)
  show_value(s, 'closing')
  local timer = assert(vim.uv.new_timer())
  local failure
  timer:start(0, 0, function()
    timer:close()
    local ok, err = pcall(s.close, s)
    if not ok then
      failure = err
    end
  end)
  assert(vim.wait(1000, function()
    return failure or (dap.session() == nil and #rendered_values() == 0)
  end))
  assert(not failure, failure)
end)

local function stop(s, reason, seq)
  s.seq = seq
  dap.listeners.before.event_stopped[plugin_id](s, { reason = reason, threadId = 1 })
  dap.listeners.after.stackTrace[plugin_id](s, nil, { stackFrames = s.threads[1].frames }, { threadId = 1 }, seq)
end

local function details(s, seq)
  local response = { details = { typeName = 'RangeError' }, description = 'bad index' }
  dap.listeners.after.exceptionInfo[plugin_id](s, nil, response, { threadId = 1 }, seq)
end

for _, pos in ipairs { 'inline', 'eol' } do
  results[#results + 1] = test('one stop reason in ' .. pos, true, function(s)
    plugin.setup { virt_text_pos = pos }
    for _, frame in ipairs(s.threads[1].frames) do
      frame.scopes = {}
    end
    stop(s, 'exception', 1)
    plugin.refresh(s)
    equal(rendered_values(), { '  Stopped due to exception' })
    equal(marks()[1][4].virt_text_pos, 'eol')
    equal(marks()[1][4].virt_text[1][2], 'NvimDapVirtualTextError')
    details(s, 2)
    equal(rendered_values(), { '  RangeError: bad index' })
    -- Adapter descriptions may include a traceback. Keep the extmark on one line.
    dap.listeners.after.exceptionInfo[plugin_id](s, nil, { description = 'bad\r\nindex' }, { threadId = 1 }, 2)
    equal(rendered_values(), { '  bad index' })
    stop(s, 'data breakpoint', 3)
    plugin.refresh(s)
    equal(rendered_values(), { '  Stopped due to data breakpoint' })
    equal(marks()[1][4].virt_text[1][2], 'NvimDapVirtualTextInfo')
  end)
end

results[#results + 1] = test('resume always clears the reason and optionally clears values', false, function(s)
  for seq, clear in ipairs { true, false } do
    plugin.setup { clear_on_continue = clear }
    -- Start a fresh pause before showing values from the next iteration.
    stop(s, 'step', seq)
    show_value(s, 'paused')
    stop(s, 'exception', seq)
    equal(#marks(), 2)
    dap.listeners.before.event_continued[plugin_id](s, { threadId = 1 })
    equal(rendered_values(), clear and {} or { 'value = paused' })
  end
end)

results[#results + 1] = test('old exception replies cannot label a later stop', false, function(s)
  stop(s, 'exception', 1)
  dap.listeners.before.event_continued[plugin_id](s, { threadId = 1 })
  details(s, 2)
  plugin.refresh(s)
  equal(rendered_values(), {})
  stop(s, 'exception', 5)
  details(s, 2)
  dap.listeners.before.continue[plugin_id](s, nil, {}, { threadId = 1 }, 3)
  equal(rendered_values(), { '  Stopped due to exception' })
  local focused = session()
  stop(focused, 'data breakpoint', 1)
  details(s, 6)
  equal(rendered_values(), { '  Stopped due to data breakpoint' })
  plugin.setup { show_stop_reason = false }
  stop(focused, 'exception', 7)
  details(focused, 8)
  plugin.refresh(focused)
  equal(rendered_values(), {})
  plugin.setup { show_stop_reason = true }
end)

results[#results + 1] = test('disabled variables replies skip namespace clears', false, function(s)
  show_value(s, 'initial')
  vim.cmd 'DapVirtualTextDisable'
  equal(rendered_values(), {})

  local buffers = {}
  for _ = 1, 25 do
    table.insert(buffers, vim.api.nvim_create_buf(false, true))
  end
  local clears = 0
  local clear_namespace = vim.api.nvim_buf_clear_namespace
  vim.api.nvim_buf_clear_namespace = function(...)
    clears = clears + 1
    return clear_namespace(...)
  end
  local ok, err = pcall(function()
    for i = 1, 10 do
      s:_request_scopes(s.current_frame)
      s.requests[#s.requests].callback(nil, { scopes = { { variablesReference = i } } })
      deliver_variables(s, s.requests[#s.requests], tostring(i))
    end
  end)
  vim.api.nvim_buf_clear_namespace = clear_namespace
  for _, buffer in ipairs(buffers) do
    vim.api.nvim_buf_delete(buffer, {})
  end
  assert(ok, err)
  equal(clears, 0)
  equal(rendered_values(), {})
  vim.cmd 'DapVirtualTextToggle'
  equal(rendered_values(), { 'value = 10' })
end)

assert(not vim.tbl_contains(results, false), 'listener regression failed')
