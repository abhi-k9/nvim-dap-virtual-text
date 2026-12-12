--
-- virtual_text.lua
-- Copyright (C) 2020 Stephan Seitz <stephan.seitz@fau.de>
--
-- Distributed under terms of the GPLv3 license.
--

-- Match adapter values to Tree-sitter captures and place extmarks. Inspect reads the same render's source ranges.
local M = {}

local api = vim.api

local get_node_text = vim.treesitter.get_node_text
local is_in_node_range = vim.treesitter.is_in_node_range

local hl_namespace = api.nvim_create_namespace 'nvim-dap-virtual-text'
-- set_mark records each touched buffer so cleanup scales with the displayed frames.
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

-- A PHP query may capture either the whole variable ($value) or just its name (value).
local function variable_key(name, lang)
  return lang == 'php' and name:gsub('^%$', '') or name
end

local function variables_from_scopes(scopes, lang)
  local variables, locals = {}, {}
  for _, scope in ipairs(scopes or {}) do
    for _, variable in pairs(scope.variables or {}) do
      local key = variable_key(variable.name, lang)
      -- Once a local wins, later scopes cannot shadow it. Keep the original
      -- adapter object so the formatter also sees any adapter-specific fields.
      if not locals[key] then
        variables[key] = variable
        if scope.presentationHint == 'locals' then
          locals[key] = true
        end
      end
    end
  end
  return variables
end

-- CodeLLDB can report just the innermost value of a shadowed local. Match
-- declarations and references to the same lexical binding as the stopped PC.
local function cpp_visible_nodes(tree, variables, buf, row, col)
  local scope_ids = {}
  for _, scope in ipairs(tree.scopes) do
    scope_ids[scope:id()] = true
  end
  local bindings = {}
  for name in pairs(variables) do
    local declarations = tree.definitions[name]
    if declarations and #declarations > 1 then
      local by_scope = {}
      for _, declaration in ipairs(declarations) do
        local owner = declaration:parent()
        while owner and not scope_ids[owner:id()] do
          owner = owner:parent()
        end
        if owner then
          by_scope[owner:id()] = by_scope[owner:id()] or declaration
        end
      end
      -- Without distinct captured scopes there is no lexical evidence to
      -- override the existing first-definition policy.
      local first = next(by_scope)
      if first and next(by_scope, first) then
        bindings[name] = by_scope
      end
    end
  end
  if not next(bindings) then
    return tree.nodes
  end

  -- Walk out from the use site. Before an inner declaration, the outer declaration can still be visible.
  local function binding_at(by_scope, node, point_row, point_col)
    while node do
      local decl = by_scope[node:id()]
      if decl then
        local r, c = decl:start()
        if r < point_row or (r == point_row and c <= point_col) then
          return decl
        end
      end
      node = node:parent()
    end
  end

  local pc = tree.root:descendant_for_range(row, col, row, col)
  local active = {}
  for name, by_scope in pairs(bindings) do
    active[name] = binding_at(by_scope, pc, row, col)
  end
  return vim.tbl_filter(function(node)
    local name = get_node_text(node, buf)
    local by_scope = bindings[name]
    return not by_scope or (active[name] and active[name] == binding_at(by_scope, node, node:start()))
  end, tree.nodes)
end

-- Collect syntax once, including injected language trees. C++ declarations stay grouped by tree
-- so each frame can resolve shadowing at its own stopped position during rendering.
local function collect(buf, options)
  local parser, lang = source.parser(buf)
  if not parser then
    return
  end
  local captures = { lang = lang, scopes = {}, nodes = {}, cpp = {} }
  parser:parse()
  parser:for_each_tree(function(tree, ltree)
    local query = source.locals(ltree:lang())
    if not query then
      return
    end
    local cpp = lang == 'cpp' and ltree == parser
    local nodes = cpp and {} or captures.nodes
    local scopes = cpp and {} or captures.scopes
    local definitions = {}
    for _, match in query:iter_matches(tree:root(), buf, 0, -1) do
      for id, matched in pairs(match) do
        local cap = query.captures[id]
        for _, node in ipairs(matched) do
          if cap:find('scope', 1, true) then
            table.insert(scopes, node)
          elseif cap:find('definition', 1, true) then
            table.insert(nodes, node)
            if cpp then
              local name = get_node_text(node, buf)
              definitions[name] = definitions[name] or {}
              table.insert(definitions[name], node)
            end
          elseif options.all_references and cap:find('reference', 1, true) then
            table.insert(nodes, node)
          end
        end
      end
    end
    if cpp then
      vim.list_extend(captures.scopes, scopes)
      table.insert(captures.cpp, { nodes = nodes, scopes = scopes, definitions = definitions, root = tree:root() })
    end
  end)
  return captures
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
  if data and data.tick == api.nvim_buf_get_changedtick(buf) then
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
  values_at[buf] = values_at[buf] or { tick = api.nvim_buf_get_changedtick(buf) }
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

local function draw_line(buf, row, labels, options)
  if options.virt_lines then
    local chunks = {}
    for _, label in ipairs(labels) do
      table.insert(chunks, { label.text, label.hl })
    end
    set_mark(buf, row, 0, { virt_lines = { chunks }, virt_lines_above = options.virt_lines_above })
    return
  end

  local inline = options.virt_text_pos == 'inline'
  local win_col = options.virt_text_win_col
  if win_col then
    -- Only fixed-column placement needs to read the source line to avoid covering it.
    local line = api.nvim_buf_get_lines(buf, row, row + 1, true)[1]
    win_col = math.max(win_col, #line + 1)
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
      win_col = win_col + #text + 1
    end
  end
end

---Render one frame. Only syntax captures are shared between frames in a refresh.
---@param stackframe dap.StackFrame
---@param options nvim_dap_virtual_text_options
---@param cache? table Buffer number to captures, or false when the parser was unavailable.
---@param last_scopes? table Previous stop's scopes for this session, thread and frame ID.
---@param members? table Member nodes and values saved by members.lookup for this frame.
function M.set_virtual_text(stackframe, options, cache, last_scopes, members)
  if not stackframe or not stackframe.scopes or not stackframe.source or not stackframe.source.path then
    return
  end
  local buf = vim.fn.bufnr(stackframe.source.path, false)
  if buf == -1 then
    buf = vim.uri_to_bufnr(vim.uri_from_fname(stackframe.source.path))
  end
  -- Frames in the same buffer share one locals-query scan per refresh.
  -- Cache a failed lookup too, so later frames skip the same missing parser.
  cache = cache or {}
  if cache[buf] == nil then
    cache[buf] = collect(buf, options) or false
  end
  local captures = cache[buf]
  if not captures then
    return
  end
  local lang = captures.lang
  local variables = variables_from_scopes(stackframe.scopes, lang)
  local scope_nodes = captures.scopes
  local definition_nodes = captures.nodes
  -- Stack frame lines start at one. Tree-sitter and extmark rows start at zero.
  local stop_row = (stackframe.line or 1) - 1
  local stop_col = 0
  if #captures.cpp > 0 then
    definition_nodes = vim.list_extend({}, definition_nodes)
    local line = api.nvim_buf_get_lines(buf, stop_row, stop_row + 1, false)[1] or ''
    stop_col = math.min(#line, math.max(#(line:match '^%s*'), (stackframe.column or 0) - 1))
    for _, tree in ipairs(captures.cpp) do
      vim.list_extend(definition_nodes, cpp_visible_nodes(tree, variables, buf, stop_row, stop_col))
    end
  end
  -- A field may also be captured as a reference. Use its explicit member
  -- value in both passes, without adding frame-specific nodes to the shared captures.
  local member_items = members
    and members.buf == buf
    and members.tick == api.nvim_buf_get_changedtick(buf)
    and members.items
  local last_variables = variables_from_scopes(last_scopes, lang)
  local grouped = options.all_references and (options.virt_lines or options.virt_text_pos ~= 'inline')
  local lines, ranges = {}, {}

  local function annotate(node)
    local name = variable_key(get_node_text(node, buf), lang)
    local member = member_items and member_items[node:id()]
    local variable = member and member.variable or variables[name]
    ---@diagnostic disable-next-line: deprecated
    local filter = options.filter_references_pattern
    if not variable or (filter and variable.value:find(filter)) then
      return
    end

    -- Every captured scope enclosing the identifier must also enclose the stopped position.
    local row, col, end_row, end_col = node:range()
    for _, scope in ipairs(scope_nodes) do
      if is_in_node_range(scope, row, col) and not is_in_node_range(scope, stop_row, stop_col) then
        return
      end
    end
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
    local text = options.display_callback(variable, buf, stackframe, node, options)
    if not text then
      return
    end
    text = compact(text, options.max_value_width)
    if options.commented then
      text = vim.bo[buf].commentstring:gsub('%%s', { ['%s'] = text })
    end
    text = options.text_prefix .. text
    record_value(buf, row, col, end_row, end_col, variable.value)

    local labels = lines[row] or {}
    lines[row] = labels
    if options.virt_lines and #labels > 0 then
      text = ' ' .. options.separator .. text
    end
    -- Inline labels belong to distinct source ranges, even when their text matches.
    if grouped then
      labels.seen = labels.seen or {}
      if labels.seen[text] then
        return
      end
      labels.seen[text] = true
    end
    table.insert(labels, {
      text = text,
      hl = changed and 'NvimDapVirtualTextChanged' or 'NvimDapVirtualText',
      col = col,
      end_row = end_row,
      end_col = end_col,
    })
  end

  for _, node in ipairs(definition_nodes) do
    annotate(node)
  end
  if member_items then
    for _, item in pairs(member_items) do
      annotate(item.node)
    end
  end
  for row, labels in pairs(lines) do
    draw_line(buf, row, labels, options)
  end
end

-- The focused stop has one reason mark. A later exceptionInfo reply replaces its provisional label.
function M.render_stop_reason(stop, options)
  if reason_mark and api.nvim_buf_is_valid(reason_mark.buf) then
    api.nvim_buf_del_extmark(reason_mark.buf, hl_namespace, reason_mark.id)
  end
  reason_mark = nil
  local frame = stop and stop.frame
  if not options.enabled or not options.show_stop_reason or not frame or not frame.line then
    return
  end

  local buf = vim.uri_to_bufnr(vim.uri_from_fname(frame.source.path))
  if not api.nvim_buf_is_loaded(buf) or frame.line < 1 or frame.line > api.nvim_buf_line_count(buf) then
    return
  end
  local exception = stop.reason == 'exception'
  local prefix = exception and options.error_prefix or options.info_prefix
  local message = prefix .. (stop.detail or ('Stopped due to ' .. stop.reason))
  if options.commented then
    message = vim.bo[buf].commentstring:gsub('%%s', { ['%s'] = message })
  end
  local id = set_mark(buf, frame.line - 1, 0, {
    hl_mode = 'combine',
    virt_text = { { message, exception and 'NvimDapVirtualTextError' or 'NvimDapVirtualTextInfo' } },
    virt_text_pos = options.virt_text_pos == 'inline' and 'eol' or options.virt_text_pos,
  })
  reason_mark = { buf = buf, id = id }
end

-- A refresh replaces all annotations for the focused session. Only visit buffers
-- we marked, including those with a stop reason but no variable annotations.
function M.clear_virtual_text()
  for buf in pairs(marked_buffers) do
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, hl_namespace, 0, -1)
    end
    marked_buffers[buf] = nil
    values_at[buf] = nil
  end
  reason_mark = nil
end

return M
