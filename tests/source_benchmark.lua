-- Compare warm lookups and full refreshes. Keep timing informational across machines.
local api = vim.api
local source = require 'nvim-dap-virtual-text.source'
local plugin = require 'nvim-dap-virtual-text'
local path = vim.fn.tempname() .. '.lua'
local buf = api.nvim_get_current_buf()
api.nvim_buf_set_name(buf, path)
vim.bo[buf].filetype = 'lua'
api.nvim_buf_set_lines(buf, 0, -1, false, { 'local x = 1' })
local session = {
  current_frame = {
    id = 1,
    line = 1,
    column = 8,
    source = { path = path },
    scopes = { { variables = { { name = 'x', value = '42' } } } },
  },
}
plugin.setup { virt_text_pos = 'eol' }
local function median(run)
  local samples = {}
  for i = 1, 101 do
    local start = vim.uv.hrtime()
    for _ = 1, 10 do
      run()
    end
    samples[i] = (vim.uv.hrtime() - start) / 10000
  end
  table.sort(samples)
  return samples[51]
end
for _, count in ipairs { 10, 2000 } do
  for i = #api.nvim_list_bufs() + 1, count do
    api.nvim_buf_set_name(api.nvim_create_buf(false, true), path .. i)
  end
  plugin.refresh(session)
  local lookup = median(function()
    assert(source.buffer(path) == buf)
  end)
  local missing = median(function()
    assert(not source.buffer(path .. '.absent'))
  end)
  local refresh = median(function()
    plugin.refresh(session)
  end)
  local ns = api.nvim_get_namespaces()['nvim-dap-virtual-text']
  assert(#api.nvim_list_bufs() == count and #api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) == 1)
  print(('buffers=%d median_us lookup=%.2f miss=%.2f refresh=%.2f'):format(count, lookup, missing, refresh))
end
