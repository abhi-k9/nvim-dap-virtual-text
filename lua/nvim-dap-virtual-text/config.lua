-- Copyright (C) 2020 Stephan Seitz
-- SPDX-License-Identifier: GPL-3.0-only

-- One options table is shared by the public commands and listeners. Validate
-- a whole update before publishing any of its fields.
local M = {}

---@alias DapVirtualTextPosition 'inline'|'eol'|'eol_right_align'|'overlay'|'right_align'
---@alias DapVirtualTextFormatter fun(variable: dap.Variable, buf: integer, frame: dap.StackFrame, node: TSNode,
---    options: nvim_dap_virtual_text_options): string?

---@class nvim_dap_virtual_text_options
---@field enabled? boolean
---@field enable_commands? boolean
---@field all_frames? boolean
---@field commented? boolean
---@field highlight_changed_variables? boolean
---@field highlight_new_as_changed? boolean
---@field show_stop_reason? boolean
---@field only_first_definition? boolean
---@field all_references? boolean
---@field clear_on_continue? boolean
---@field max_value_width? integer|false
---@field text_prefix? string
---@field separator? string
---@field error_prefix? string
---@field info_prefix? string
---@field virt_text_pos? DapVirtualTextPosition
---@field virt_lines? boolean
---@field virt_lines_above? boolean
---@field virt_text_win_col? integer|false
---@field filter_references_pattern? string|false
---@field display_callback? DapVirtualTextFormatter
M.options = {
  enabled = true,
  enable_commands = true,
  -- Other frames require extra adapter requests. Selection alone uses
  -- the scopes nvim-dap has already requested.
  all_frames = false,
  commented = false,
  highlight_changed_variables = true,
  highlight_new_as_changed = false,
  show_stop_reason = true,
  only_first_definition = true,
  -- References include repeated identifiers, overriding only_first_definition.
  all_references = false,
  clear_on_continue = false,
  max_value_width = nil,
  text_prefix = '',
  separator = ',',
  error_prefix = '  ',
  info_prefix = '  ',
  -- Virtual lines take precedence over a fixed column and virt_text_pos.
  virt_text_pos = 'inline',
  virt_lines = false,
  virt_lines_above = true,
  virt_text_win_col = nil,
  ---@deprecated Return nil from display_callback to omit an annotation.
  filter_references_pattern = '<module',
  ---Return nil to omit a variable. nvim-dap defines the protocol types, including the
  ---scopes and variables it adds to a frame as replies arrive.
  ---@param variable dap.Variable
  ---@param _buf integer
  ---@param _stackframe dap.StackFrame
  ---@param _node TSNode Identifier being annotated
  ---@param opts nvim_dap_virtual_text_options
  ---@return string|nil
  display_callback = function(variable, _buf, _stackframe, _node, opts)
    -- Inline placement already puts the value beside its name.
    local inline = opts.virt_text_pos == 'inline' and not opts.virt_text_win_col and not opts.virt_lines
    local name = inline and '' or variable.name
    return name .. ' = ' .. variable.value:gsub('%s+', ' ')
  end,
}

local positions = { inline = true, eol = true, eol_right_align = true, overlay = true, right_align = true }

-- Width and column accept false to undo a previous setting. Nil cannot
-- express a reset because omitted keys survive repeated setup calls.
local function validate(key, value)
  if key == 'max_value_width' or key == 'virt_text_win_col' then
    local min = key == 'max_value_width' and 1 or 0
    assert(
      value == false or (type(value) == 'number' and value >= min and value < math.huge and value == math.floor(value)),
      key .. ' must be an integer >= ' .. min .. ' or false'
    )
  elseif key == 'virt_text_pos' then
    assert(positions[value], 'unsupported virt_text_pos: ' .. tostring(value))
  elseif key == 'filter_references_pattern' then
    assert(
      value == false or (type(value) == 'string' and pcall(string.find, '', value)),
      'expected a Lua pattern or false'
    )
  elseif M.options[key] ~= nil then
    vim.validate(key, value, type(M.options[key]))
  end
end

---@param opts? nvim_dap_virtual_text_options
function M.update(opts)
  if opts == nil then
    return
  end
  vim.validate('options', opts, 'table')
  for key, value in pairs(opts) do
    validate(key, value)
  end
  for key, value in pairs(opts) do
    M.options[key] = value
  end
end

return M
