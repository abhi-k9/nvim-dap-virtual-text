-- nvim-dap runs before listeners, then the request callback, then after
-- listeners. Use that boundary to distinguish frames nvim-dap already adopted.
local dap = require 'dap'
local state = require 'nvim-dap-virtual-text.session'
local options = require('nvim-dap-virtual-text.config').options
local renderer = require 'nvim-dap-virtual-text.renderer'
local M = {}
local plugin_id = 'nvim-dap-virtual-text'

local function matches_stop(stop, request, seq)
  return stop and request and request.threadId == stop.thread and seq and seq >= stop.first_seq
end

local function on_exit(session)
  state.resume(session, true)
end

-- DAP allows adapters to omit a continued event for requests that imply
-- execution. A late response must never clear the next stop.
local function on_resume(session, err, response, request, seq)
  if err or not state.current(session, seq) then
    return
  end
  local stop = state.stop(session)
  local thread = stop and stop.thread or session.stopped_thread_id
  if
    request
    and thread
    and request.threadId ~= thread
    and (request.singleThread or (response and response.allThreadsContinued == false))
  then
    return
  end
  state.resume(session)
end

local function on_mutation(session, err, _, _, seq)
  if not err and state.current(session, seq) then
    -- nvim-dap reloads scopes after a write. A child handle may survive
    -- the write, but both cached values and outstanding replies are stale.
    state.invalidate(session)
    state.queue(session, seq)
  end
end

local function on_scopes(session, err, body, request, seq)
  local frame = session.current_frame
  if not frame or not request or frame.id ~= request.frameId or not state.current(session, seq) then
    return
  end
  state.scope_result(frame, err or not body)
  if not err and body then
    for _, scope in ipairs(body.scopes or {}) do
      if not scope.expensive then
        return -- nvim-dap will request variables for this scope.
      end
    end
  end
  -- Failed, empty and expensive-only replies have no automatic variables
  -- response to clear the previous frame's annotations.
  state.queue(session, seq)
end

-- Only this adapter boundary needs nvim-dap's private scope loader. Leave
-- selected-frame debugging usable if a future release changes the API.
local function load_extra_scopes(session, frames, previous)
  local selected = session.current_frame
  local requested = {}
  if previous ~= nil and selected and previous ~= selected then
    requested[selected.id] = true
  end
  for _, frame in ipairs(frames) do
    -- Recursive calls share a function name but each frame has its own ID.
    if not requested[frame.id] and not frame.scopes then
      requested[frame.id] = true
      local ok, err = pcall(session._request_scopes, session, frame)
      if not ok then
        vim.notify_once(
          'Could not request extra scopes. Check nvim-dap or disable all_frames. ' .. tostring(err),
          vim.log.levels.WARN
        )
        return
      end
    end
  end
end

local previous_frames = setmetatable({}, { __mode = 'k' })
local function on_stack(session, err, body, request, seq)
  local previous = body and previous_frames[body]
  if body then
    previous_frames[body] = nil
  end
  if not options.enabled or not state.current(session, seq) then
    return
  end
  local stop = state.stop(session)
  local thread = stop and stop.thread or session.stopped_thread_id
  if not request or not thread or request.threadId ~= thread then
    return
  end
  local frames = body and body.stackFrames
  if stop and (request.startFrame or 0) == 0 then
    stop.stack_failed = err ~= nil or not frames or #frames == 0
    stop.frame = nil
    if stop.stack_failed then
      state.queue(session, seq)
      return
    end
    if stop.reason then
      for _, frame in ipairs(frames) do
        if frame.source and (frame.source.path or (frame.source.sourceReference or 0) > 0) then
          stop.frame = frame
          break
        end
      end
      if session == dap.session() then
        renderer.render_stop_reason(stop, options, session.id)
      end
    end
  end
  if options.all_frames and frames and not err then
    load_extra_scopes(session, frames, previous)
  end
end

function M.install()
  if dap.listeners.on_session then
    dap.listeners.on_session[plugin_id] = function(previous, focused)
      if previous == focused then
        return
      end
      local function refresh_focus()
        if dap.session() == focused then
          state.refresh(focused)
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
    if event.reason == 'exited' then
      state.forget_thread(session, event.threadId)
    end
  end
  dap.listeners.after.event_terminated[plugin_id] = on_exit
  dap.listeners.after.event_exited[plugin_id] = on_exit
  dap.listeners.before.event_continued[plugin_id] = function(session, event)
    local stop = state.stop(session)
    if event.allThreadsContinued ~= false or (stop and stop.thread or session.stopped_thread_id) == event.threadId then
      state.resume(session)
    end
  end
  local resumes = { 'continue', 'next', 'stepIn', 'stepOut', 'stepBack', 'reverseContinue', 'restartFrame', 'goto' }
  for _, cmd in ipairs(resumes) do
    dap.listeners.before[cmd][plugin_id] = on_resume
  end
  dap.listeners.before.event_stopped[plugin_id] = state.start
  dap.listeners.after.setVariable[plugin_id] = on_mutation
  dap.listeners.after.setExpression[plugin_id] = on_mutation
  dap.listeners.after.variables[plugin_id] = function(session, _, _, request, seq)
    if options.enabled and state.uses_reference(session, request and request.variablesReference) then
      state.queue(session, seq)
    end
  end
  dap.listeners.after.scopes[plugin_id] = on_scopes
  dap.listeners.before.stackTrace[plugin_id] = function(session, _, body)
    if body and options.enabled and options.all_frames then
      previous_frames[body] = session.current_frame or false
    end
  end
  dap.listeners.after.stackTrace[plugin_id] = on_stack
  -- Detail and source location arrive in separate replies. Either can complete the same reason mark.
  dap.listeners.after.exceptionInfo[plugin_id] = function(session, _, response, request, seq)
    local stop = state.stop(session)
    if response and stop and stop.reason == 'exception' and matches_stop(stop, request, seq) then
      local kind = response.details and response.details.typeName
      stop.detail = kind and response.description and (kind .. ': ' .. response.description)
        or kind
        or response.description
        or response.exceptionId
      if session == dap.session() then
        renderer.render_stop_reason(stop, options, session.id)
      end
    end
  end
end

return M
