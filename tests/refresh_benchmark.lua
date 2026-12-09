-- nvim --headless -u NONE --cmd "set rtp+=.,/path/to/nvim-dap" -l tests/refresh_benchmark.lua
local api = vim.api
local dap = require 'dap'
local plugin = require 'nvim-dap-virtual-text'
local function source()
  local buf = api.nvim_create_buf(true, false)
  local path = vim.fn.tempname() .. '.lua'
  api.nvim_buf_set_name(buf, path)
  vim.bo[buf].filetype = 'lua'
  api.nvim_buf_set_lines(buf, 0, -1, false, { 'local a = 1', 'local b = 2', 'local c = 3' })
  return buf, path
end

local buf, path = source()
-- Most open buffers have no marks. Clearing their namespaces would inflate the clear count below.
while #api.nvim_list_bufs() < 100 do
  api.nvim_create_buf(false, true)
end
vim.treesitter.query.set('lua', 'locals', '(identifier) @local.definition')
local frames = {}
for i, name in ipairs { 'a', 'b', 'c' } do
  frames[i] = {
    id = i,
    line = i,
    source = { path = path },
    scopes = { { variables = { { name = name, value = tostring(i) } } } },
  }
end
local session = {
  id = 1,
  config = { name = 'bench' },
  current_frame = frames[1],
  stopped_thread_id = 1,
  threads = { { frames = frames } },
}
dap.set_session(session)
local namespace = api.nvim_create_namespace 'nvim-dap-virtual-text'
local function check_marks(buffer, expected)
  local actual = {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buffer, namespace, 0, -1, { details = true })) do
    table.insert(actual, { mark[2], mark[4].virt_text[1][1], mark[4].virt_text[1][2] })
  end
  assert(vim.deep_equal(actual, expected), vim.inspect(actual))
end
local function measure(all_frames, replies)
  plugin.setup { all_frames = all_frames, virt_text_pos = 'eol' }
  local listener = dap.listeners.after.variables['nvim-dap-virtual-text']
  local function run()
    for seq = 1, replies do
      listener(session, nil, { variables = {} }, { variablesReference = seq }, seq)
    end
    vim.wait(0) -- Include the queued render in timing and operation counts.
  end
  for _ = 1, 10 do
    run()
  end
  local samples = {}
  for i = 1, 101 do
    local start = vim.uv.hrtime()
    run()
    samples[i] = (vim.uv.hrtime() - start) / 1000
  end
  table.sort(samples)
  -- Instrument a separate run so the counters do not affect the timing samples. CI checks
  -- the work counts; median_us is for comparing runs on the same machine.
  local clears, scans, writes = 0, 0, 0
  local query = vim.treesitter.query.get('lua', 'locals')
  local clear, scan, write = api.nvim_buf_clear_namespace, query.iter_matches, api.nvim_buf_set_extmark
  api.nvim_buf_clear_namespace = function(...)
    clears = clears + 1
    return clear(...)
  end
  query.iter_matches = function(...)
    scans = scans + 1
    return scan(...)
  end
  api.nvim_buf_set_extmark = function(...)
    writes = writes + 1
    return write(...)
  end
  run()
  api.nvim_buf_clear_namespace, query.iter_matches, api.nvim_buf_set_extmark = clear, scan, write
  local expected = { { 0, 'a = 1', 'NvimDapVirtualText' } }
  if all_frames then
    table.insert(expected, { 1, 'b = 2', 'NvimDapVirtualText' })
    table.insert(expected, { 2, 'c = 3', 'NvimDapVirtualText' })
  end
  check_marks(buf, expected)
  assert(clears == 1 and scans == 1 and writes == #expected, 'redundant refresh work')
  print(
    ('frames=%d replies=%d clears=%d scans=%d writes=%d median_us=%.1f'):format(
      all_frames and #frames or 1,
      replies,
      clears,
      scans,
      writes,
      samples[51]
    )
  )
end
measure(false, 1)
measure(true, 1)
measure(false, 10)

api.nvim_buf_set_lines(buf, 0, 0, false, { '-- edited' })
plugin.refresh()
check_marks(buf, { { 1, 'a = 1', 'NvimDapVirtualText' } })
local other_buf, other_path = source()
local other = vim.deepcopy(session)
other.id = 2
other.current_frame.source.path = other_path
dap.set_session(other)
check_marks(buf, {})
check_marks(other_buf, { { 0, 'a = 1', 'NvimDapVirtualText' } })
api.nvim_buf_delete(other_buf, { force = true })
dap.set_session(session)
check_marks(buf, { { 1, 'a = 1', 'NvimDapVirtualText' } })

-- Clear several marked buffers together, including virtual lines.
local third_buf, third_path = source()
frames[2].source.path = third_path
plugin.setup { all_frames = true, virt_lines = true }
plugin.refresh()
for _, buffer in ipairs { buf, third_buf } do
  local marks = api.nvim_buf_get_extmarks(buffer, namespace, 0, -1, { type = 'virt_lines' })
  assert(#marks > 0)
end
plugin.disable()
check_marks(buf, {})
check_marks(third_buf, {})
