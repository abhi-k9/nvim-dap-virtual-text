local M = {}

-- :checkhealth opens a report before invoking check(). Recover the originating source buffer
-- from the previous window, tab or alternate buffer so the parser check uses its filetype.
local function source_buffer()
  local api = vim.api
  local buf = api.nvim_get_current_buf()
  if not api.nvim_buf_get_name(buf):match '^health://' and vim.bo[buf].filetype ~= 'checkhealth' then
    return buf
  end
  local previous = vim.fn.winnr '#'
  if previous > 0 and previous ~= vim.fn.winnr() then
    return vim.fn.winbufnr(previous)
  end
  local tab = vim.fn.tabpagenr '#'
  if tab > 0 and tab ~= vim.fn.tabpagenr() then
    return vim.fn.tabpagebuflist(tab)[vim.fn.tabpagewinnr(tab)]
  end
  local alternate = vim.fn.bufnr '#'
  return alternate > 0 and alternate or buf
end

function M.check()
  local health = vim.health or require 'health'
  local start = health.start or health.report_start
  local ok = health.ok or health.report_ok
  local info = health.info or health.report_info
  local warn = health.warn or health.report_warn
  start 'Virtual text for the current source buffer'
  local buf = source_buffer()
  local source = require 'nvim-dap-virtual-text.source'
  local parser, lang, ft = source.parser(buf)
  info(('Buffer %d (%s), filetype %s'):format(buf, vim.api.nvim_buf_get_name(buf), ft ~= '' and ft or '(unset)'))
  if parser then
    ok('Tree-sitter parser loaded for ' .. lang)
    local success, query = pcall(source.locals, lang)
    if success and query then
      ok('locals query loaded for ' .. lang)
    else
      warn('Missing or invalid locals query for ' .. lang .. '. Install the language queries on runtimepath.')
    end
  else
    warn 'No Tree-sitter parser for this buffer. Check its filetype and install the corresponding parser.'
  end
  local installed, dap = pcall(require, 'dap')
  if not installed then
    return warn 'nvim-dap is unavailable on runtimepath.'
  end
  if not require('nvim-dap-virtual-text').is_enabled() then
    warn 'Virtual text is disabled.'
  end
  local session = dap.session()
  local frame = session and session.current_frame
  if not frame then
    return info 'No selected stack frame. Stop at a breakpoint to check adapter variables.'
  end
  -- Inspect the frame nvim-dap already loaded. Running a health check should issue no DAP requests.
  local count = 0
  for _, scope in ipairs(frame.scopes or {}) do
    count = count + vim.tbl_count(scope.variables or {})
  end
  if count > 0 then
    ok(('Selected frame supplied %d variables.'):format(count))
  else
    warn 'The selected frame has no loaded variables. Check the adapter scopes while paused.'
  end
end

return M
