--
-- nvim-dap-virtual-text.lua
-- Copyright (C) 2020 Stephan Seitz <stephan.seitz@fau.de>
--
-- Distributed under terms of the GPLv3 license.
--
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
local options = {
  -- enable this plugin (the default)
  enabled = true,
  -- create commands `DapVirtualTextEnable`, `DapVirtualTextDisable`, `DapVirtualTextToggle`,
  -- (`DapVirtualTextForceRefresh` for refreshing when debug adapter did not notify its termination)
  enable_commands = true,
  -- show virtual text for all stack frames not only current. Only works for debugpy on my machine.
  all_frames = false,
  -- prefix virtual text with comment string
  commented = false,
  -- highlight changed values with `NvimDapVirtualTextChanged`, else always `NvimDapVirtualText`
  highlight_changed_variables = true,
  -- highlight new variables in the same way as changed variables (if highlight_changed_variables)
  highlight_new_as_changed = false,
  -- show stop reason when stopped for exceptions
  show_stop_reason = true,
  -- only show virtual text at first definition (if there are multiple)
  only_first_definition = true,
  -- show virtual text on all all references of the variable (not only definitions)
  all_references = false,
  -- clear virtual text on "continue" (might cause flickering when stepping)
  clear_on_continue = false,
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
  -- filter references (not definitions) pattern when `all_references` is activated
  -- (Lua gmatch pattern, default filters out Python modules)
  --- @deprecated Use display_callback instead with nil return value instead!
  filter_references_pattern = '<module',
  --- A callback that determines how a variable is displayed or whether it should be omitted
  --- @param variable Variable https://microsoft.github.io/debug-adapter-protocol/specification#Types_Variable
  --- @param buf number
  --- @param stackframe dap.StackFrame https://microsoft.github.io/debug-adapter-protocol/specification#Types_StackFrame
  --- @param node userdata tree-sitter node identified as variable definition of reference (see `:h tsnode`)
  --- @param options nvim_dap_virtual_text_options Current options for nvim-dap-virtual-text
  --- @return string|nil text how the virtual text should be displayed or nil, if this variable shouldn't be displayed
  --- @diagnostic disable-next-line: unused-local
  display_callback = function(variable, buf, stackframe, node, options)
    -- by default, strip out new line characters
    if options.virt_text_pos == 'inline' then
      return ' = ' .. variable.value:gsub('%s+', ' ')
    else
      return variable.name .. ' = ' .. variable.value:gsub('%s+', ' ')
    end
  end,
}

-- nvim-dap assigns outgoing requests increasing session-local sequence numbers.
-- Snapshot its next sequence before it handles a stop and sends stackTrace.
local stops = setmetatable({}, { __mode = 'k' })

local function matches_stop(stop, request, seq)
  return stop and request and request.threadId == stop.thread and seq and seq >= stop.first_seq
end

function M.refresh(session)
  session = session or dap.session()
  local virtual_text = require 'nvim-dap-virtual-text/virtual_text'

  virtual_text.clear_virtual_text()

  if not options.enabled then
    return
  end
  if not session then
    return
  end

  if options.all_frames and session.threads and session.threads[session.stopped_thread_id] then
    local frames = session.threads[session.stopped_thread_id].frames
    for _, f in pairs(frames or {}) do
      virtual_text.set_virtual_text(f, options)
    end
  else
    virtual_text.set_virtual_text(session.current_frame, options)
  end
  virtual_text.render_stop_reason(stops[session], options)
end

function M.is_enabled()
  return options.enabled
end

function M.enable()
  options.enabled = true
  M.refresh()
end

function M.toggle()
  options.enabled = not options.enabled
  M.refresh()
end

function M.disable()
  options.enabled = false
  M.refresh()
end

---@param opts? nvim_dap_virtual_text_options
function M.setup(opts)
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
    command! DapVirtualTextEnable :lua require'nvim-dap-virtual-text'.enable()
    command! DapVirtualTextDisable :lua require'nvim-dap-virtual-text'.disable()
    command! DapVirtualTextToggle :lua require'nvim-dap-virtual-text'.toggle()
    command! DapVirtualTextForceRefresh :lua require'nvim-dap-virtual-text'.refresh()
    ]]
  end

  local function on_continue(session)
    stops[session] = nil
    if session == dap.session() then
      local virtual_text = require 'nvim-dap-virtual-text/virtual_text'
      virtual_text.render_stop_reason(nil, options)
      if options.clear_on_continue then
        virtual_text.clear_virtual_text()
      end
    end
  end

  local function on_exit(session)
    stops[session] = nil
    if session == dap.session() then
      local virtual_text = require 'nvim-dap-virtual-text/virtual_text'
      virtual_text.clear_session_state()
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
          local virtual_text = require 'nvim-dap-virtual-text/virtual_text'
          virtual_text.clear_session_state()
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

  dap.listeners.after.event_terminated[plugin_id] = on_exit
  dap.listeners.after.event_exited[plugin_id] = on_exit
  dap.listeners.before.event_continued[plugin_id] = function(session, event)
    local stop = stops[session]
    if not stop or event.allThreadsContinued ~= false or stop.thread == event.threadId then
      on_continue(session)
    end
  end
  dap.listeners.before.continue[plugin_id] = function(session, err, response, request, seq)
    local stop = stops[session]
    if err or (stop and seq < stop.first_seq) then
      return
    end
    if stop and response and response.allThreadsContinued == false and request.threadId ~= stop.thread then
      return
    end
    on_continue(session)
  end

  dap.listeners.before.event_stopped[plugin_id] = function(session, event)
    local virtual_text = require 'nvim-dap-virtual-text/virtual_text'
    virtual_text.set_last_frames(session.threads)
    if session.stopped_thread_id and event.threadId and event.threadId ~= session.stopped_thread_id then
      return
    end
    local reason = event.reason
    if reason == 'exception' or reason == 'data breakpoint' then
      stops[session] = { reason = reason, thread = event.threadId, first_seq = session.seq }
    else
      stops[session] = nil
    end
    if session == dap.session() then
      virtual_text.render_stop_reason(nil, options)
    end
  end

  dap.listeners.after.variables[plugin_id] = function(session)
    if options.enabled and session == dap.session() then
      M.refresh(session)
    end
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
    if body and matches_stop(stop, request, seq) and (request.startFrame or 0) == 0 then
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
