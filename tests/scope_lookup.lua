-- Run with nvim-dap and the chosen parser on the runtime path:
-- nvim --headless -u NONE --cmd "set rtp+=.,/path/to/nvim-dap" -l tests/scope_lookup.lua lua
-- Use "php" to check both name-only and whole-variable PHP captures.
local lang = assert(arg[1], 'expected lua or php')
assert(lang == 'lua' or lang == 'php')
local plugin = require 'nvim-dap-virtual-text'
local dap = require 'dap'
local buf = vim.api.nvim_get_current_buf()
local path = vim.fn.tempname() .. '.' .. lang
local name = lang == 'php' and '$value' or 'value'
vim.api.nvim_buf_set_name(buf, path)
vim.bo[buf].filetype = lang
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { lang == 'php' and '<?php $value = 1;' or 'local value = 1' })
assert(vim.treesitter.get_parser(buf, lang))
plugin.setup { virt_text_pos = 'eol' }

-- Reverse scope order between stops. A global with the same name must never supply the
-- local's displayed value or its change-highlighting baseline.
local function frame(local_value, global_value, locals_first)
  local locals = { presentationHint = 'locals', variables = { { name = name, value = local_value } } }
  local globals = { presentationHint = 'globals', variables = { { name = name, value = global_value } } }
  return {
    id = 41,
    line = 1,
    source = { path = path },
    scopes = locals_first and { locals, globals } or { globals, locals },
  }
end

local function check(query)
  vim.treesitter.query.set(lang, 'locals', query .. ' @local.definition')
  local s = { threads = { { frames = { frame('1', '2', false) } } }, stopped_thread_id = 1 }
  dap.listeners.before.event_stopped['nvim-dap-virtual-text'](s, { reason = 'step', threadId = 1 })
  for _, value in ipairs { '1', '2' } do
    s.current_frame = frame(value, 'other', true)
    plugin.refresh(s)
    local marks = vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true, type = 'virt_text' })
    assert(#marks == 1, vim.inspect(marks))
    local expected = { name .. ' = ' .. value, value == '1' and 'NvimDapVirtualText' or 'NvimDapVirtualTextChanged' }
    assert(vim.deep_equal(marks[1][4].virt_text[1], expected), vim.inspect(marks[1][4].virt_text))
  end
  print('PASS ' .. lang .. ' ' .. query)
end

if lang == 'php' then
  check '(variable_name)'
  check '(name)'
else
  check '(identifier)'
end
