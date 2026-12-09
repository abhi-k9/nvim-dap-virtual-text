--
-- nvim-dap-virtual-text.lua
-- Copyright (C) 2020 Stephan Seitz <stephan.seitz@fau.de>
--
-- Distributed under terms of the GPLv3 license.
--
-- Public entry point. setup() installs nvim-dap listeners here; virtual_text.lua owns the buffer annotations.
local M = {}

local dap = require 'dap'

local plugin_id = 'nvim-dap-virtual-text'

---@class VariablePresentationHint
---@field kind 'property' | 'method' | 'class' | 'data' | 'event' | 'baseClass' | 'innerClass' | 'interface'
--- | 'mostDerivedClass'
--- | 'virtual'
--- | 'dataBreakpoint'
--- | string
--- | nil
---@field attributes ('static' | 'constant' | 'readOnly' | 'rawString' | 'hasObjectId' | 'canHaveObjectId'
--- | 'hasSideEffects'
--- | 'hasDataBreakpoint'
--- | string)[] | nil
---@field visibility 'public' | 'private' | 'protected' | 'internal' | 'final' | string | nil
---@field lazy boolean|nil

--- @class Variable
--- @field name string
--- @field value string
--- @field type string|nil
--- @field presentationHint VariablePresentationHint|nil
--- @field evaluateName string|nil
--- @field variablesReference number
--- @field namedVariables number|nil
--- @field indexedVariables number|nil
--- @field memoryReference string|nil

---@class nvim_dap_virtual_text_options
---@field max_value_width? integer|false
local options = {
  -- enable this plugin (the default)
  enabled = true,
  -- Register the Ex commands listed in :help dap-virtual-text-commands.
  enable_commands = true,
  -- Request scopes for additional frames in the stopped thread (adapter dependent).
  all_frames = false,
  -- prefix virtual text with comment string
  commented = false,
  -- highlight changed values with `NvimDapVirtualTextChanged`, else always `NvimDapVirtualText`
  highlight_changed_variables = true,
  -- highlight new variables in the same way as changed variables (if highlight_changed_variables)
  highlight_new_as_changed = false,
  -- Show the reason for exception and data breakpoint stops.
  show_stop_reason = true,
  -- only show virtual text at first definition (if there are multiple)
  only_first_definition = true,
  -- Include captured references and bypass the first-definition limit.
  all_references = false,
  -- clear virtual text on "continue" (might cause flickering when stepping)
  clear_on_continue = false,
  -- Maximum display cells for the formatted value (unlimited by default).
  max_value_width = nil,
  text_prefix = '',
  separator = ',',
  error_prefix = '  ',
  info_prefix = '  ',
  -- position of virtual text, see `:h nvim_buf_set_extmark()`
  virt_text_pos = vim.fn.has 'nvim-0.10' == 1 and 'inline' or 'eol',
  -- show virtual lines instead of virtual text (will flicker!)
  virt_lines = false,
  virt_lines_above = true,
  -- position the virtual text at a fixed window column (starting from the first text column) ,
  -- e.g. `80` to position at column `80`, see `:h nvim_buf_set_extmark()`
  virt_text_win_col = nil,
  -- Skip adapter values matching this Lua pattern before invoking the formatter.
  --- @deprecated Return nil from display_callback to omit an annotation.
  filter_references_pattern = '<module',
  --- A callback that determines how a variable is displayed or whether it should be omitted
  --- @param variable Variable https://microsoft.github.io/debug-adapter-protocol/specification#Types_Variable
  --- @param buf number
  --- @param stackframe dap.StackFrame https://microsoft.github.io/debug-adapter-protocol/specification#Types_StackFrame
  --- @param node userdata Tree-sitter node for the annotated identifier (see `:h tsnode`)
  --- @param options nvim_dap_virtual_text_options Current options for nvim-dap-virtual-text
  --- @return string|nil Formatted annotation, or nil to omit this variable.
  --- @diagnostic disable-next-line: unused-local
  display_callback = function(variable, buf, stackframe, node, options)
    -- Inline placement already puts the value beside its name.
    if options.virt_text_pos == 'inline' then
      return ' = ' .. variable.value:gsub('%s+', ' ')
    else
      return variable.name .. ' = ' .. variable.value:gsub('%s+', ' ')
    end
  end,
}

-- nvim-dap assigns outgoing requests increasing session-local sequence numbers.
-- Snapshot its next sequence before it handles a stop and sends stackTrace.
-- A missing entry allows setup midway through a pause. A false entry records a known resume or exit
-- and blocks late replies until the next stop. Weak keys let closed sessions be collected.
local stops = setmetatable({}, { __mode = 'k' })

-- Keep a copy of the previous values before nvim-dap replaces the thread's frames.
-- Frame IDs are looked up within the session and thread that supplied them.
local history = setmetatable({}, { __mode = 'k' })
local pending
local members = require 'nvim-dap-virtual-text.members'

local function snapshot_thread(session, thread_id)
  if not thread_id then
    return
  end
  local frames = {}
  local thread = session.threads and session.threads[thread_id]
  for _, frame in ipairs(thread and thread.frames or {}) do
    if frame.id then
      local scopes = {}
      for _, scope in ipairs(frame.scopes or {}) do
        local variables = {}
        for _, v in pairs(scope.variables or {}) do
          table.insert(variables, { name = v.name, value = v.value })
        end
        table.insert(scopes, { presentationHint = scope.presentationHint, variables = variables })
      end
      frames[frame.id] = scopes
    end
  end
  history[session] = history[session] or {}
  history[session][thread_id] = frames
end

local function invalidate(session)
  if pending and pending.session == session then
    pending = nil
  end
  members.clear(session)
end

local function matches_stop(stop, request, seq)
  return stop and request and request.threadId == stop.thread and seq and seq >= stop.first_seq
end

---Redraw immediately from the supplied session's loaded scopes, or from the focused session.
---Calling this with no active session clears annotations left by the previous one.
---@param session? dap.Session
function M.refresh(session)
  session = session or dap.session()
  local virtual_text = require 'nvim-dap-virtual-text/virtual_text'

  pending = nil
  virtual_text.clear_virtual_text()

  if not options.enabled then
    return
  end
  if not session then
    return
  end

  local captures = {}
  local previous = (history[session] or {})[session.stopped_thread_id] or {}
  local function render(frame)
    if frame then
      virtual_text.set_virtual_text(frame, options, captures, previous[frame.id], members.annotations(session, frame))
    end
  end
  if options.all_frames and session.threads and session.threads[session.stopped_thread_id] then
    local frames = session.threads[session.stopped_thread_id].frames
    -- When source ranges overlap, the value inspector prefers the selected frame.
    render(session.current_frame)
    for _, f in ipairs(frames or {}) do
      if f ~= session.current_frame then
        render(f)
      end
    end
  else
    render(session.current_frame)
  end
  virtual_text.render_stop_reason(stops[session], options)
end

local function queue_refresh(session, seq)
  local stop = stops[session]
  if
    not options.enabled
    or session ~= dap.session()
    or not session.stopped_thread_id
    or stop == false
    or (stop and seq and seq < stop.first_seq)
  then
    return
  end
  if
    pending
    and pending.frame == session.current_frame
    and pending.session == session
    and pending.thread == session.stopped_thread_id
  then
    return
  end
  -- Several scope and variable replies can arrive before the next redraw.
  -- Replacing or clearing pending makes an older scheduled callback a no-op.
  local job = { session = session, frame = session.current_frame, thread = session.stopped_thread_id }
  pending = job
  vim.schedule(function()
    if pending ~= job then
      return
    end
    pending = nil
    if
      options.enabled
      and dap.session() == session
      and session.current_frame == job.frame
      and session.stopped_thread_id == job.thread
    then
      M.refresh(session)
    end
  end)
end

function M.inspect()
  return require('nvim-dap-virtual-text/virtual_text').inspect()
end

function M.show_member()
  local session = dap.session()
  if options.enabled and session and session.stopped_thread_id and stops[session] ~= false then
    return members.lookup(session, queue_refresh)
  end
  vim.notify 'Stop in a debug session and enable virtual text to inspect a member.'
end

function M.is_enabled()
  return options.enabled
end

function M.enable()
  options.enabled = true
  M.refresh()
end

function M.toggle()
  if options.enabled then
    M.disable()
  else
    M.enable()
  end
end

function M.disable()
  options.enabled = false
  if dap.session() then
    invalidate(dap.session())
  end
  M.refresh()
end

---Merge overrides with the current options. Listener keys are stable across repeated setup calls.
---@param opts? nvim_dap_virtual_text_options
function M.setup(opts)
  if opts and opts.max_value_width ~= nil and opts.max_value_width ~= false then
    local width = opts.max_value_width
    assert(
      type(width) == 'number' and width >= 1 and width < math.huge and width == math.floor(width),
      'max_value_width must be a positive integer or false'
    )
  end
  ---@type nvim_dap_virtual_text_options
  options = vim.tbl_deep_extend('force', options, opts or {})

  vim.cmd [[
  highlight default link NvimDapVirtualText Comment
  highlight default link NvimDapVirtualTextChanged DiagnosticVirtualTextWarn
  highlight default link NvimDapVirtualTextError DiagnosticVirtualTextError
  highlight default link NvimDapVirtualTextInfo DiagnosticVirtualTextInfo
  ]]

  if options.enable_commands then
    vim.cmd [[
    command! DapVirtualTextInspect :lua require'nvim-dap-virtual-text'.inspect()
    command! DapVirtualTextShowMember :lua require'nvim-dap-virtual-text'.show_member()
    command! DapVirtualTextEnable :lua require'nvim-dap-virtual-text'.enable()
    command! DapVirtualTextDisable :lua require'nvim-dap-virtual-text'.disable()
    command! DapVirtualTextToggle :lua require'nvim-dap-virtual-text'.toggle()
    command! DapVirtualTextForceRefresh :lua require'nvim-dap-virtual-text'.refresh()
    ]]
  end

  -- Continuing invalidates child references immediately. Keep the value history for the next stop,
  -- even when clear_on_continue asks us to remove the visible annotations.
  local function on_continue(session)
    invalidate(session)
    stops[session] = false
    if session == dap.session() then
      local virtual_text = require 'nvim-dap-virtual-text/virtual_text'
      virtual_text.render_stop_reason(nil, options)
      if options.clear_on_continue then
        virtual_text.clear_virtual_text()
      end
    end
  end

  local function on_exit(session)
    history[session] = nil
    invalidate(session)
    stops[session] = false
    if session == dap.session() then
      local virtual_text = require 'nvim-dap-virtual-text/virtual_text'
      virtual_text.clear_virtual_text()
    end
  end

  if dap.listeners.on_session then
    dap.listeners.on_session[plugin_id] = function(previous, focused)
      if previous == focused then
        return
      end
      local function refresh_focus()
        if dap.session() == focused then
          M.refresh(focused)
        end
      end
      -- A transport close can change focus inside a libuv callback.
      if vim.in_fast_event() then
        vim.schedule(refresh_focus)
      else
        refresh_focus()
      end
    end
  end

  dap.listeners.after.event_thread[plugin_id] = function(session, event)
    if event.reason == 'exited' and history[session] then
      history[session][event.threadId] = nil
    end
  end
  dap.listeners.after.event_terminated[plugin_id] = on_exit
  dap.listeners.after.event_exited[plugin_id] = on_exit
  -- A continue response and a continued event can both report the same resume. A single-thread
  -- resume in a different thread leaves the focused thread's stop intact.
  dap.listeners.before.event_continued[plugin_id] = function(session, event)
    local stop = stops[session]
    if event.allThreadsContinued ~= false or (stop and stop.thread or session.stopped_thread_id) == event.threadId then
      on_continue(session)
    end
  end
  dap.listeners.before.continue[plugin_id] = function(session, err, response, request, seq)
    local stop = stops[session]
    if err or (stop and seq and seq < stop.first_seq) then
      return
    end
    if
      response
      and response.allThreadsContinued == false
      and request.threadId ~= (stop and stop.thread or session.stopped_thread_id)
    then
      return
    end
    on_continue(session)
  end

  dap.listeners.before.event_stopped[plugin_id] = function(session, event)
    local virtual_text = require 'nvim-dap-virtual-text/virtual_text'
    -- This before-listener can still read the old frames, including those of a background thread.
    snapshot_thread(session, event.threadId or session.stopped_thread_id)
    if session.stopped_thread_id and event.threadId and event.threadId ~= session.stopped_thread_id then
      return
    end
    invalidate(session)
    local reason = event.reason
    stops[session] = {
      thread = event.threadId or session.stopped_thread_id,
      first_seq = session.seq or 0,
      reason = (reason == 'exception' or reason == 'data breakpoint') and reason or nil,
    }
    if session == dap.session() then
      virtual_text.render_stop_reason(nil, options)
    end
  end

  dap.listeners.after.variables[plugin_id] = function(session, _, _, _, seq)
    queue_refresh(session, seq)
  end
  dap.listeners.after.scopes[plugin_id] = function(session, err, body, request, seq)
    local frame = session.current_frame
    if err or not body or not frame or not request or frame.id ~= request.frameId then
      return
    end
    for _, scope in ipairs(body.scopes or {}) do
      if not scope.expensive then
        return -- nvim-dap will request variables for this scope.
      end
    end
    -- Empty and expensive-only scopes have no automatic variables reply to trigger a redraw.
    queue_refresh(session, seq)
  end

  -- The stopped callback between these listeners adopts a frame from this response
  -- and requests its scopes. Frame IDs alone cannot distinguish adjacent stops.
  local previous_frames = setmetatable({}, { __mode = 'k' })
  dap.listeners.before.stackTrace[plugin_id] = function(session, _, body)
    if body and options.enabled and options.all_frames then
      previous_frames[body] = session.current_frame or false
    end
  end

  dap.listeners.after.stackTrace[plugin_id] = function(session, _, body, request, seq)
    if not options.enabled then
      return
    end

    local stop = stops[session]
    if body and stop and stop.reason and matches_stop(stop, request, seq) and (request.startFrame or 0) == 0 then
      stop.frame = nil
      for _, frame in ipairs(body.stackFrames) do
        if frame.source and frame.source.path then
          stop.frame = frame
          break
        end
      end
      if session == dap.session() then
        require('nvim-dap-virtual-text/virtual_text').render_stop_reason(stop, options)
      end
    end

    if options.all_frames and body then
      local previous = previous_frames[body]
      previous_frames[body] = nil
      local selected = session.current_frame
      -- Limit extra scope requests to one frame per function name in this response. The selected
      -- frame may already have a request in flight from nvim-dap's stackTrace callback.
      local requested_functions = {}
      for _, frame in ipairs(body.stackFrames) do
        local dap_requests_scopes = previous ~= nil and selected ~= previous and frame == selected
        if not requested_functions[frame.name] then
          if not dap_requests_scopes and (not frame.scopes or #frame.scopes == 0) then
            pcall(session._request_scopes, session, frame)
          end
          requested_functions[frame.name] = true
        end
      end
    end
  end

  -- Detail and source location arrive in separate replies. Either can complete the same reason mark.
  dap.listeners.after.exceptionInfo[plugin_id] = function(session, _, response, request, seq)
    local stop = stops[session]
    if response and matches_stop(stop, request, seq) and stop.reason == 'exception' then
      local kind = response.details and response.details.typeName
      stop.detail = kind and response.description and (kind .. ': ' .. response.description)
        or kind
        or response.description
        or response.exceptionId
      if session == dap.session() then
        require('nvim-dap-virtual-text/virtual_text').render_stop_reason(stop, options)
      end
    end
  end
end

return M
