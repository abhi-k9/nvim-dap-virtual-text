-- Copyright (C) 2020 Stephan Seitz
-- SPDX-License-Identifier: GPL-3.0-only

-- This module owns the lifetime of a pause. A debugger may keep current_frame
-- while running, so automatic and manual redraws must consult the same state.
local dap = require 'dap'
local options = require('nvim-dap-virtual-text.config').options
local members = require 'nvim-dap-virtual-text.members'
local renderer = require 'nvim-dap-virtual-text.renderer'
local M = {}
local generation = 0

---@class DapVirtualTextStop
---@field thread? integer
---@field first_seq integer
---@field reason? string
---@field frame? dap.StackFrame
---@field detail? string
---@field stack_failed? boolean

-- nvim-dap assigns outgoing requests increasing session-local sequence numbers.
-- Snapshot its next sequence before it handles a stop and sends stackTrace.
-- A missing entry allows setup midway through a pause. A false entry records a known resume or exit
-- and blocks late replies until the next stop. Weak keys let closed sessions be collected.
---@type table<dap.Session, DapVirtualTextStop|false>
local stops = setmetatable({}, { __mode = 'k' })

-- Keep a copy of the previous values before nvim-dap replaces the thread's frames.
-- Frame IDs are looked up within the session and thread that supplied them.
---@alias DapVirtualTextSnapshot {presentationHint?: string, variables: {name:string, value:string}[]}
---@alias DapVirtualTextHistory table<integer, table<integer, DapVirtualTextSnapshot[]>>
---@type table<dap.Session, DapVirtualTextHistory>
local history = setmetatable({}, { __mode = 'k' })
---@type {session: dap.Session, frame: dap.StackFrame?, thread: integer}?
local pending

local function snapshot_thread(session, thread_id)
  if not thread_id then
    return
  end
  -- Avoid copying or retaining debugger values when no comparison is needed.
  if not options.enabled or not options.highlight_changed_variables then
    history[session] = nil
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

function M.invalidate(session)
  if pending and pending.session == session then
    pending = nil
  end
  members.clear(session)
end

-- Disabling is global. Keep stop identities to reject delayed replies after
-- re-enabling, but release adapter values from background sessions as well.
function M.clear_values()
  pending = nil
  for session in pairs(history) do
    history[session] = nil
  end
  members.clear_all()
  renderer.clear_virtual_text()
end

-- A nil entry lets users enable the plugin during an existing pause.
function M.current(session, seq)
  local stop = stops[session]
  return stop ~= false and (not stop or not seq or seq >= stop.first_seq)
end

function M.stop(session)
  return stops[session]
end

function M.start(session, event)
  local thread = event.threadId or session.stopped_thread_id
  snapshot_thread(session, thread)
  if session.stopped_thread_id and thread ~= session.stopped_thread_id then
    return -- A background thread cannot replace the focused stop.
  end
  M.invalidate(session)
  local reason = event.reason
  stops[session] = {
    thread = thread,
    first_seq = session.seq or 0,
    reason = (reason == 'exception' or reason == 'data breakpoint') and reason or nil,
  }
  if session == dap.session() then
    renderer.render_stop_reason(nil, options)
  end
end

-- Closing a thread ends its display even if values would normally be kept
-- between steps. Keep other threads' comparison baselines in the same session.
local function end_stop(session, clear)
  M.invalidate(session)
  stops[session] = false
  if session == dap.session() then
    if clear then
      renderer.clear_virtual_text()
    else
      renderer.render_stop_reason(nil, options)
    end
  end
end

function M.resume(session, exited)
  if exited then
    history[session] = nil
  end
  end_stop(session, exited or options.clear_on_continue)
end

function M.forget_thread(session, thread)
  if history[session] then
    history[session][thread] = nil
  end
  local stop = stops[session]
  if thread == (stop and stop.thread or session.stopped_thread_id) then
    end_stop(session, true)
  end
end

-- Remember a failed reload independently of the last scopes still on the frame.
local failed = setmetatable({}, { __mode = 'k' })
-- nvim-dap can retain a frame after a failed request or resume. Health and
-- member inspection must agree on whether that selection is still usable.
function M.selected_frame(session)
  if session and session.stopped_thread_id and M.current(session) then
    local stop = stops[session]
    if not (stop and stop.stack_failed) and not failed[session.current_frame] then
      return session.current_frame
    end
  end
end

local function extra_frames(session)
  local thread = options.all_frames and session.threads and session.threads[session.stopped_thread_id]
  return thread and thread.frames
end

-- Scope requests for a caller can finish after the selected frame's render.
-- Recover the frame by ID only within this stop's displayed thread.
function M.scope_result(session, frame_id, err)
  local frame = session.current_frame
  if not frame or frame.id ~= frame_id then
    frame = nil
    for _, candidate in ipairs(extra_frames(session) or {}) do
      if candidate.id == frame_id then
        frame = candidate
        break
      end
    end
  end
  if frame then
    failed[frame] = err and true or nil
    return true
  end
  return false
end

-- Variable replies also come from the REPL and other extensions. A child
-- lookup schedules its own refresh once it has validated the source range.
local function uses_reference(session, ref)
  local function matches(frame)
    if not frame or not frame.scopes then
      return false
    end
    for _, scope in ipairs(frame.scopes) do
      if scope.variablesReference == ref or not scope.variablesReference then
        return true
      end
    end
    return false
  end
  if matches(session.current_frame) then
    return true
  end
  local frames = extra_frames(session)
  if frames then
    for _, frame in ipairs(frames) do
      if matches(frame) then
        return true
      end
    end
  end
  return false
end

---Redraw immediately from the supplied session's loaded scopes, or from the focused session.
---Calling this with no active session clears annotations left by the previous one.
---@param session? dap.Session
function M.refresh(session)
  local focused = dap.session()
  session = session or focused
  generation = generation + 1

  pending = nil
  renderer.clear_virtual_text()

  if not options.enabled or not session or not M.current(session) then
    return
  end

  -- nvim-dap clears the thread before a step response arrives. Explicit
  -- frame-only fixtures passed to refresh do not have a focused thread.
  if session == focused and not session.stopped_thread_id then
    return
  end
  local stop = stops[session]
  if stop and stop.stack_failed then
    return
  end
  local captures = {}
  local baseline = options.highlight_changed_variables and history[session] or nil
  local previous = baseline and baseline[session.stopped_thread_id]
  local owner, selected, thread = generation, session.current_frame, session.stopped_thread_id
  local function current()
    return owner == generation
      and dap.session() == focused
      and options.enabled
      and stops[session] == stop
      and session.current_frame == selected
      and session.stopped_thread_id == thread
  end
  local function render(frame)
    if frame and not failed[frame] and current() then
      renderer.set_virtual_text(
        frame,
        options,
        captures,
        previous and previous[frame.id],
        members.annotations(session, frame),
        session.id,
        current
      )
    end
  end

  -- When source ranges overlap, the value inspector prefers the selected frame.
  render(selected)
  local frames = extra_frames(session)
  if frames then
    -- Stack pages may contain new tables for an ID we already rendered.
    -- Only deduplicate within this stop. Recursive calls have distinct IDs.
    local seen = {}
    if selected then
      seen[selected.id or selected] = true
    end
    for _, frame in ipairs(frames) do
      local key = frame.id or frame
      if not seen[key] then
        seen[key] = true
        render(frame)
      end
    end
  end
  if current() then
    renderer.render_stop_reason(stop, options, session.id)
  end
end

function M.queue(session, seq, ref)
  if
    not options.enabled
    or session ~= dap.session()
    or not session.stopped_thread_id
    or not M.current(session, seq)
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
  -- Searching every frame can be costly. Check the handle only if the
  -- reply could actually schedule a new redraw for this selection.
  if ref and not uses_reference(session, ref) then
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

return M
