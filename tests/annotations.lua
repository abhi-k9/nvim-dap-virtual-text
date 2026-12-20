-- Exercise the public commands against real buffer extmarks. Capturing each identifier twice
-- tests that equal labels survive at distinct positions and overlapping captures render only once.
local api = vim.api
local dap = require 'dap'
local id = 'nvim-dap-virtual-text'
local plugin = require(id)
-- A blank buffer under -u NONE can reach :checkhealth before filetype detection runs.
local blank = api.nvim_create_buf(false, true)
local parser, lang, ft = require('nvim-dap-virtual-text.source').parser(blank)
assert(not parser and not lang and ft == '')
api.nvim_buf_delete(blank, {})

-- Exercise the default inline placement. The column checks below use each identifier's end.
plugin.setup { all_references = true, max_value_width = 6 }
local buf = api.nvim_get_current_buf()
local path = vim.fn.tempname() .. '.lua'
api.nvim_buf_set_name(buf, path)
vim.bo[buf].filetype = 'lua'
api.nvim_buf_set_lines(buf, 0, -1, false, { 'local a, b = 1, 1' })
vim.treesitter.query.set('lua', 'locals', '(identifier) @local.reference\n(identifier) @local.definition')
local function frame(value)
  return {
    id = 41,
    line = 1,
    source = { path = path },
    scopes = {
      { variables = { { name = 'a', value = value }, { name = 'b', value = value } } },
    },
  }
end
local function session(n, f)
  return {
    id = n,
    config = { name = 'test' },
    current_frame = f,
    stopped_thread_id = 1,
    threads = { { frames = { f } } },
  }
end
local function marks()
  return api.nvim_buf_get_extmarks(buf, api.nvim_get_namespaces()[id], 0, -1, { details = true })
end
local function check_labels(expected, hl)
  local found = marks()
  assert(#found == #expected, vim.inspect(found))
  for i, text in ipairs(expected) do
    assert(found[i][4].virt_text[1][1] == text, vim.inspect(found))
    if hl then
      assert(found[i][4].virt_text[1][2] == hl, vim.inspect(found))
    end
  end
end

-- Both sessions and both threads reuse frame ID 41. Only the focused thread's old value is a valid baseline.
local fg = session(1, frame '1')
local bg = session(2, frame '9')
dap.set_session(fg)
plugin.refresh()
check_labels { ' = 1', ' = 1' }
assert(marks()[1][3] == 7 and marks()[2][3] == 10)
local stopped = dap.listeners.before.event_stopped[id]
stopped(fg, { threadId = 1, reason = 'step' })
stopped(bg, { threadId = 1, reason = 'step' })
fg.threads[2] = { frames = { frame '2' } }
stopped(fg, { threadId = 2, reason = 'step' })
plugin.refresh()
check_labels({ ' = 1', ' = 1' }, 'NvimDapVirtualText')

-- A wide character occupies two cells. The popup must still show the original multiline adapter value.
local full = '界界界\nsecond line'
fg.current_frame.scopes[1].variables[1].value = full
plugin.refresh()
check_labels { ' = 界…', ' = 1' }
assert(marks()[1][4].virt_text[1][2] == 'NvimDapVirtualTextChanged')
api.nvim_win_set_cursor(0, { 1, 6 })
vim.cmd 'DapVirtualTextInspect'
local float = assert(vim.b[buf].lsp_floating_preview)
assert(
  vim.deep_equal(api.nvim_buf_get_lines(api.nvim_win_get_buf(float), 0, -1, false), { '界界界', 'second line' })
)
api.nvim_win_close(float, true)
assert(not pcall(plugin.setup, { max_value_width = 0 }))
plugin.setup { max_value_width = 1 }
plugin.refresh()
check_labels { '…', '…' }
plugin.setup { max_value_width = false }
plugin.refresh()
check_labels { ' = 界界界 second line', ' = 1' }

for _, scopes in ipairs { {}, { { expensive = true } } } do
  fg.current_frame = frame '2'
  plugin.refresh()
  check_labels { ' = 2', ' = 2' }
  fg.current_frame = frame 'ignored'
  fg.current_frame.scopes = scopes
  dap.listeners.after.scopes[id](fg, nil, { scopes = scopes }, { frameId = 41 }, 4)
  vim.wait(0)
  check_labels {}
end

-- A late variables response and a queued refresh must both respect the new stop.
fg.current_frame = frame 'old'
plugin.refresh()
dap.listeners.after.variables[id](fg, nil, {}, {}, 5)
fg.seq = 10
stopped(fg, { threadId = 1, reason = 'step' })
fg.current_frame = frame 'new'
dap.listeners.after.variables[id](fg, nil, {}, {}, 6)
vim.wait(0)
check_labels { ' = old', ' = old' }
dap.listeners.after.variables[id](fg, nil, {}, {}, 11)
vim.wait(0)
check_labels { ' = new', ' = new' }

-- Fixed columns advance past the preceding label and its separator. Virtual
-- lines instead put both labels in one extmark, preserving the same source order.
plugin.setup { virt_text_pos = 'eol', virt_text_win_col = 40 }
plugin.refresh()
check_labels { 'a = new,', 'b = new' }
local aligned = marks()
assert(aligned[1][4].virt_text_win_col == 40 and aligned[2][4].virt_text_win_col == 49, vim.inspect(aligned))
plugin.setup { virt_lines = true, separator = '' }
plugin.refresh()
local grouped = marks()
assert(#grouped == 1, vim.inspect(grouped))
local chunks = grouped[1][4].virt_lines[1]
assert(#chunks == 2 and chunks[1][1] == 'a = new' and chunks[2][1] == ' b = new', vim.inspect(chunks))

vim.cmd 'checkhealth nvim-dap-virtual-text'
-- Neovim 0.13 opens the report buffer before publishing the results. Poll that
-- buffer until all four checks appear, even if a partial report is already visible.
local report_buf = api.nvim_get_current_buf()
local expected_lines = {
  'filetype lua',
  'parser loaded for lua',
  'locals query loaded for lua',
  'supplied 2 variables',
}
local report, missing
local complete = vim.wait(5000, function()
  report = table.concat(api.nvim_buf_get_lines(report_buf, 0, -1, false), '\n')
  for _, expected in ipairs(expected_lines) do
    if not report:find(expected, 1, true) then
      missing = expected
      return false
    end
  end
  return true
end, 20)
if not complete then
  error(('Timed out waiting for %q in the health report. Received:\n%s'):format(missing, report))
end
assert(not report:find(path, 1, true), 'health report revealed the source path')
print 'PASS rendering, popup, history, queued replies and health'
