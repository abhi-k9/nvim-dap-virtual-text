-- Copyright (C) 2020 Stephan Seitz
-- SPDX-License-Identifier: GPL-3.0-only

-- Format matched values and place extmarks. Inspect reads the same render's source ranges.
local M = {}

local api = vim.api

local scopes = require 'nvim-dap-virtual-text.scopes'

local hl_namespace = api.nvim_create_namespace 'nvim-dap-virtual-text'
-- Track touched buffers so cleanup scales with the displayed frames.
local marked_buffers = {}
local reason_mark
-- Inspect uses source byte ranges and the raw adapter value even when the
-- visible annotation is truncated. An edit invalidates those saved ranges.
local values_at = {}
local source = require 'nvim-dap-virtual-text.source'

local function set_mark(buf, row, col, options)
  local id = api.nvim_buf_set_extmark(buf, hl_namespace, row, col, options)
  marked_buffers[buf] = true
  return id
end

local function compact(text, width)
  if not width or vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  -- Search by character count but measure in screen cells. Keep combining marks with their base
  -- and reserve room for the ellipsis before choosing the longest prefix.
  local low, high = 0, vim.fn.strchars(text, 1)
  local room = width - vim.fn.strdisplaywidth '…'
  if room < 0 then
    return '.'
  end
  while low < high do
    local mid = math.ceil((low + high) / 2)
    if vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, mid, 1)) <= room then
      low = mid
    else
      high = mid - 1
    end
  end
  return vim.fn.strcharpart(text, 0, low, 1) .. '…'
end

function M.inspect()
  local buf = api.nvim_get_current_buf()
  local data = values_at[buf]
  local pos = api.nvim_win_get_cursor(0)
  if data and data.tick == api.nvim_buf_get_changedtick(buf) and data.name == api.nvim_buf_get_name(buf) then
    for _, value in ipairs(data[pos[1] - 1] or {}) do
      if value.start_col <= pos[2] and pos[2] < value.end_col then
        return vim.lsp.util.open_floating_preview(vim.split(value.raw, '\n', { plain = true }), '', {
          border = 'single',
          focus_id = 'nvim-dap-virtual-text-value',
        })
      end
    end
  end
  vim.notify 'No annotated variable under the cursor.'
end

-- Record the original value before grouping labels. Two identical labels can
-- share one end-of-line annotation, but Inspect must work at either identifier.
local function record_value(buf, row, col, end_row, end_col, raw)
  -- Register before drawing so interrupted passes also clear inspection data.
  marked_buffers[buf] = true
  values_at[buf] = values_at[buf] or { tick = api.nvim_buf_get_changedtick(buf), name = api.nvim_buf_get_name(buf) }
  local locations = values_at[buf]
  for line = row, end_row do
    locations[line] = locations[line] or {}
    table.insert(locations[line], {
      start_col = line == row and col or 0,
      end_col = line == end_row and end_col or math.huge,
      raw = raw,
    })
  end
end

-- A filetype plugin may leave commentstring unset. Keep the label visible
-- in that case, and treat percent signs in the value as literal text.
local function comment(buf, text, options)
  local template = options.commented and vim.bo[buf].commentstring
  if template and template ~= '' then
    return (template:gsub('%%s', { ['%s'] = text }))
  end
  return text
end

-- Never print a formatter exception or fall back to the raw value. The
-- callback may be deliberately hiding sensitive variables.
local function format_value(variable, buf, frame, node, options)
  local ok, text = pcall(options.display_callback, variable, buf, frame, node, options)
  if not ok or (text ~= nil and type(text) ~= 'string') then
    vim.notify_once('display_callback failed or returned a value other than a string or nil.', vim.log.levels.WARN)
    return
  end
  return text
end

local function draw_line(buf, row, labels, options)
  if options.virt_lines then
    local chunks = {}
    for _, label in ipairs(labels) do
      table.insert(chunks, { label.text, label.hl })
    end
    set_mark(buf, row, 0, { virt_lines = { chunks }, virt_lines_above = options.virt_lines_above })
    return
  end

  local win_col = options.virt_text_win_col or nil
  local inline = options.virt_text_pos == 'inline' and not win_col
  if win_col then
    -- Only fixed-column placement needs to read the source line to avoid covering it.
    local line = api.nvim_buf_get_lines(buf, row, row + 1, true)[1]
    win_col = math.max(win_col, vim.fn.strdisplaywidth(line) + 1)
  end
  for i, label in ipairs(labels) do
    local text = label.text
    if i < #labels and not inline then
      text = text .. options.separator
    end
    -- Inline values follow the identifier's exclusive end. Other placements use its start.
    set_mark(buf, inline and label.end_row or row, inline and label.end_col or label.col, {
      end_row = label.end_row,
      end_col = label.end_col,
      hl_mode = 'combine',
      virt_text = { { text, label.hl } },
      virt_text_pos = options.virt_text_pos,
      virt_text_win_col = win_col,
    })
    if win_col then
      win_col = win_col + vim.fn.strdisplaywidth(text, win_col) + 1
    end
  end
end

---Render one frame. Only syntax captures are shared between frames in a refresh.
---@param stackframe dap.StackFrame
---@param options nvim_dap_virtual_text_options
---@param cache? table Buffer number to captures, or false when the parser was unavailable.
---@param last_scopes? table Previous stop's scopes for this session, thread and frame ID.
---@param members? DapVirtualTextMembers Member nodes and values saved by members.lookup for this frame.
---@param session_id? integer
---@param current fun(): boolean Is this still the active refresh?
function M.set_virtual_text(stackframe, options, cache, last_scopes, members, session_id, current)
  if not stackframe or not stackframe.scopes then
    return
  end
  -- An empty reply still clears the previous annotations in session.refresh,
  -- but needs neither a source lookup nor a syntax scan.
  if not members and not scopes.has_variables(stackframe.scopes) then
    return
  end
  local buf = source.frame_buffer(stackframe, session_id)
  if not buf then
    return
  end
  cache = cache or {}
  if cache[buf] == nil then
    cache[buf] = scopes.collect(buf, options) or false
  end
  local captures = cache[buf]
  if not captures then
    return
  end

  local variables = scopes.variables(stackframe.scopes, captures.lang)
  local last_variables = last_scopes and scopes.variables(last_scopes, captures.lang) or {}
  local member_items = members
      and members.buf == buf
      and members.tick == api.nvim_buf_get_changedtick(buf)
      and members.items
    or nil
  local grouped = options.all_references
    and (options.virt_lines or options.virt_text_win_col or options.virt_text_pos ~= 'inline')
  local lines, ranges = {}, {}
  local tick, name_before = api.nvim_buf_get_changedtick(buf), api.nvim_buf_get_name(buf)

  local function annotate(node, name, member)
    local variable = member and member.variable or variables[name]
    local filter = options.filter_references_pattern
    if not variable then
      return
    end
    if filter then
      -- Lua can accept a pattern on the empty setup probe and only report
      -- a malformed suffix when a particular adapter value matches its prefix.
      local ok, match = pcall(string.find, variable.value, filter)
      if not ok then
        vim.notify_once('Invalid filter_references_pattern. Check the Lua pattern or disable it.', vim.log.levels.WARN)
        return
      end
      if match then
        return
      end
    end
    local row, col, end_row, end_col = node:range()
    if not member and options.only_first_definition and not options.all_references then
      variables[name] = nil
    end
    -- A query can capture the same identifier as both a definition and a reference.
    local key = table.concat({ row, col, end_row, end_col }, ',')
    if ranges[key] then
      return
    end
    ranges[key] = true

    local previous = not member and last_variables[name]
    local changed = options.highlight_changed_variables
      and variable.value ~= (previous and previous.value)
      and (options.highlight_new_as_changed or previous)
    local text = format_value(variable, buf, stackframe, node, options)
    -- A custom formatter can edit the source, disable the plugin or trigger
    -- a nested refresh. Never publish captured offsets in the new context.
    if
      not current()
      or not api.nvim_buf_is_loaded(buf)
      or api.nvim_buf_get_changedtick(buf) ~= tick
      or api.nvim_buf_get_name(buf) ~= name_before
    then
      cache[buf] = false
      return false
    end
    if not text then
      return
    end
    text = options.text_prefix .. comment(buf, compact(text, options.max_value_width), options)
    record_value(buf, row, col, end_row, end_col, variable.value)

    local labels = lines[row] or {}
    lines[row] = labels
    -- Inline labels belong to distinct source ranges, even when their text matches.
    if grouped then
      labels.seen = labels.seen or {}
      if labels.seen[text] then
        return
      end
      labels.seen[text] = true
    end
    -- Compare undecorated labels first so the first repeat is also suppressed.
    if options.virt_lines and #labels > 0 then
      text = options.separator .. ' ' .. text
    end
    table.insert(labels, {
      text = text,
      hl = changed and 'NvimDapVirtualTextChanged' or 'NvimDapVirtualText',
      col = col,
      end_row = end_row,
      end_col = end_col,
    })
  end

  if scopes.each(captures, buf, stackframe, variables, member_items, annotate) == false then
    return
  end
  local function draw()
    for row, labels in pairs(lines) do
      draw_line(buf, row, labels, options)
    end
  end
  -- strdisplaywidth uses the current buffer's tab settings. Switch context
  -- once per background frame, only when positioning labels by screen column.
  if options.virt_text_win_col and not options.virt_lines and buf ~= api.nvim_get_current_buf() then
    api.nvim_buf_call(buf, draw)
  else
    draw()
  end
end

-- The focused stop has one reason mark. A later exceptionInfo reply replaces its provisional label.
function M.render_stop_reason(stop, options, session_id)
  if reason_mark and api.nvim_buf_is_valid(reason_mark.buf) then
    api.nvim_buf_del_extmark(reason_mark.buf, hl_namespace, reason_mark.id)
  end
  reason_mark = nil
  local frame = stop and stop.frame
  if not options.enabled or not options.show_stop_reason or not frame or not frame.line then
    return
  end

  local buf = source.frame_buffer(frame, session_id)
  if not buf or frame.line < 1 or frame.line > api.nvim_buf_line_count(buf) then
    return
  end
  local exception = stop.reason == 'exception'
  local prefix = exception and options.error_prefix or options.info_prefix
  local detail = stop.detail and stop.detail:gsub('[\r\n]+', ' ') or ('Stopped due to ' .. stop.reason)
  local message = comment(buf, prefix .. detail, options)
  local id = set_mark(buf, frame.line - 1, 0, {
    hl_mode = 'combine',
    virt_text = { { message, exception and 'NvimDapVirtualTextError' or 'NvimDapVirtualTextInfo' } },
    virt_text_pos = options.virt_text_pos == 'inline' and 'eol' or options.virt_text_pos,
  })
  reason_mark = { buf = buf, id = id }
end

local function clear_buffer(buf)
  if not marked_buffers[buf] then
    return
  end
  if api.nvim_buf_is_loaded(buf) then
    api.nvim_buf_clear_namespace(buf, hl_namespace, 0, -1)
  end
  marked_buffers[buf], values_at[buf] = nil, nil
  if reason_mark and reason_mark.buf == buf then
    reason_mark = nil
  end
end

-- Renaming keeps both the buffer number and changedtick. Discard the old
-- file's marks and inspection ranges immediately, even while still paused.
api.nvim_create_autocmd({ 'BufFilePost', 'BufUnload', 'BufWipeout' }, {
  group = api.nvim_create_augroup('DapVirtualTextAnnotations', {}),
  callback = function(event)
    clear_buffer(event.buf)
  end,
})

-- Refresh work scales with the number of annotated buffers.
function M.clear_virtual_text()
  for buf in pairs(marked_buffers) do
    clear_buffer(buf)
  end
end

return M
