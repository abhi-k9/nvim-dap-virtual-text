--
-- nvim-dap-virtual-text.lua
-- Copyright (C) 2020 Stephan Seitz <stephan.seitz@fau.de>
--
-- Distributed under terms of the GPLv3 license.
--
-- Public commands and Lua API. Listener registration lives in listeners.lua,
-- while session.lua owns stop state, history and the scheduled redraw.
local M = {}
local dap = require 'dap'
local config = require 'nvim-dap-virtual-text.config'
local options = config.options
local state = require 'nvim-dap-virtual-text.session'
local members = require 'nvim-dap-virtual-text.members'
local renderer = require 'nvim-dap-virtual-text.renderer'

M.refresh = state.refresh

function M.inspect()
  return renderer.inspect()
end

function M.show_member()
  local session = dap.session()
  if options.enabled and session and session.stopped_thread_id and state.current(session) then
    return members.lookup(session, state.queue)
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
  local session = dap.session()
  if session then
    state.invalidate(session)
  end
  M.refresh(session)
end

local commands = {
  DapVirtualTextInspect = M.inspect,
  DapVirtualTextShowMember = M.show_member,
  DapVirtualTextEnable = M.enable,
  DapVirtualTextDisable = M.disable,
  DapVirtualTextToggle = M.toggle,
  DapVirtualTextForceRefresh = function()
    M.refresh()
  end,
}
local installed = false
local registered = false

---Merge overrides with the active settings. Reconfiguration also updates
---the existing display and commands without replacing listener state.
---@param opts? nvim_dap_virtual_text_options
function M.setup(opts)
  config.update(opts)
  vim.cmd [[
  highlight default link NvimDapVirtualText Comment
  highlight default link NvimDapVirtualTextChanged DiagnosticVirtualTextWarn
  highlight default link NvimDapVirtualTextError DiagnosticVirtualTextError
  highlight default link NvimDapVirtualTextInfo DiagnosticVirtualTextInfo
  ]]

  if options.enable_commands ~= registered then
    for name, callback in pairs(commands) do
      if options.enable_commands then
        vim.api.nvim_create_user_command(name, callback, {})
      elseif vim.fn.exists(':' .. name) == 2 then
        vim.api.nvim_del_user_command(name)
      end
    end
    registered = options.enable_commands
  end
  if not installed then
    require('nvim-dap-virtual-text.listeners').install()
    installed = true
  end
  if not options.enabled then
    M.disable()
  elseif dap.session() then
    M.refresh()
  end
end

return M
