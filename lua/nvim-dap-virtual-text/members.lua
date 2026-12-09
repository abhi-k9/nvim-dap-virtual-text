local M = {}
local api = vim.api
local source = require 'nvim-dap-virtual-text.source'
-- Keep child values and in-flight requests by variablesReference for one stop. Source nodes
-- belong to individual frames and buffer revisions. clear() drops both on resume or a new stop.
local states = setmetatable({}, { __mode = 'k' })

function M.clear(session)
  states[session] = nil
end

function M.annotations(session, frame)
  local state = states[session]
  return state and state.frames[frame]
end

-- Walk from the cursor to a direct member expression. The object must name a variable we
-- can find in the frame's scopes; this lookup never evaluates arbitrary source expressions.
local function member_at_cursor(buf)
  local parser, lang = source.parser(buf)
  if not parser or (lang ~= 'python' and lang ~= 'php') then
    return
  end
  local pos = api.nvim_win_get_cursor(0)
  local tree = parser:parse()[1]
  local node = tree and tree:root():named_descendant_for_range(pos[1] - 1, pos[2], pos[1] - 1, pos[2])
  while node do
    local kind = node:type()
    if
      (lang == 'python' and kind == 'attribute')
      or (lang == 'php' and (kind == 'member_access_expression' or kind == 'nullsafe_member_access_expression'))
    then
      local object = node:field('object')[1]
      local field = node:field(lang == 'php' and 'name' or 'attribute')[1]
      if
        object
        and object:type() == (lang == 'php' and 'variable_name' or 'identifier')
        and field
        and field:type() == (lang == 'php' and 'name' or 'identifier')
      then
        local get_text = vim.treesitter.get_node_text or vim.treesitter.query.get_node_text
        return get_text(object, buf), get_text(field, buf), field, lang
      end
      return
    end
    node = node:parent()
  end
end

local function root_variable(scopes, name, lang)
  local fallback
  for _, scope in ipairs(scopes or {}) do
    for _, var in pairs(scope.variables or {}) do
      if var.name == name or (lang == 'php' and '$' .. var.name == name) then
        if scope.presentationHint == 'locals' then
          return var
        end
        fallback = var
      end
    end
  end
  return fallback
end

function M.lookup(session, refresh)
  local frame = session.current_frame
  local buf = api.nvim_get_current_buf()
  if not frame or not frame.source or not frame.source.path or vim.fn.bufnr(frame.source.path) ~= buf then
    return vim.notify 'Open the selected stack frame to inspect a member.'
  end
  local object, name, node, lang = member_at_cursor(buf)
  if not object then
    return vim.notify 'Place the cursor on a direct Python or PHP member expression.'
  end
  local root = root_variable(frame.scopes, object, lang)
  -- DAP uses a positive variablesReference as the handle for fetching an object's children.
  local ref = root and root.variablesReference
  if not ref or ref <= 0 then
    return vim.notify('The adapter supplied no children for ' .. object)
  end

  local state = states[session] or { children = {}, pending = {}, frames = {} }
  states[session] = state
  local tick = api.nvim_buf_get_changedtick(buf)
  -- A reply may arrive after a step, frame switch or edit. Its Tree-sitter
  -- node and adapter value are meaningful only in the original context.
  local function apply(children)
    if
      states[session] ~= state
      or require('dap').session() ~= session
      or session.current_frame ~= frame
      or not session.stopped_thread_id
      or not api.nvim_buf_is_loaded(buf)
      or api.nvim_buf_get_changedtick(buf) ~= tick
    then
      return
    end
    local value = children[name] or (lang == 'php' and children['$' .. name])
    if not value then
      return vim.notify('The adapter supplied no value for ' .. name)
    end
    local entry = state.frames[frame]
    if not entry or entry.buf ~= buf or entry.tick ~= tick then
      entry = { buf = buf, tick = tick, items = {} }
      state.frames[frame] = entry
    end
    entry.items[node:id()] = { node = node, variable = value }
    refresh(session)
  end

  -- One variables request returns all children of this object. Each lookup
  -- waiting on that request still annotates its own source location.
  if state.children[ref] then
    return apply(state.children[ref])
  end
  if state.pending[ref] then
    table.insert(state.pending[ref], apply)
    return
  end
  state.pending[ref] = { apply }
  session:request('variables', { variablesReference = ref }, function(err, response)
    if states[session] ~= state then
      return
    end
    local callbacks = state.pending[ref]
    -- Release the pending request on failure as well, so another invocation can retry it.
    state.pending[ref] = nil
    if err or not response then
      if require('dap').session() == session and session.current_frame == frame then
        vim.notify('Could not retrieve members of ' .. object, vim.log.levels.WARN)
      end
      return
    end
    local children = {}
    for _, var in ipairs(response.variables or {}) do
      children[var.name] = var
    end
    state.children[ref] = children
    for _, callback in ipairs(callbacks) do
      callback(children)
    end
  end)
end

return M
