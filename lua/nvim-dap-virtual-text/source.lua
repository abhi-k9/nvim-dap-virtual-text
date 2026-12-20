local M = {}
local api = vim.api
local uri = require 'vim.uri'
local windows = vim.fn.has 'win32' == 1

-- Use the editor's absolute names. Expanding environment variables or simplifying
-- ".." lexically would change literal dollars or paths through symlinks.
local function filename(path)
  if path:lower():match '^file:/' then
    local host = path:match '^%a+://([^/?#]+)'
    if host and host:lower() ~= 'localhost' and not host:match '^%a:$' and not windows then
      return path -- A remote authority is not a local Unix directory.
    end
    if uri.to_fname then
      local ok, name = pcall(uri.to_fname, path)
      if not ok then
        return
      end
      path = name
    else
      -- 0.12's uri_to_fname treats the authority as a local directory.
      path = path:sub(6):gsub('[?#].*$', '')
      if host and host:lower() == 'localhost' then
        path = path:sub(#host + 3)
      end
      path = uri.uri_decode(path):gsub('^///+', '/'):gsub('^/+(%a:)', '%1')
    end
  elseif path:match '^%a[%w+.-]+:/' then
    return path -- Opaque adapter URI, including its query and fragment.
  end
  if path == '' or path:find('\0', 1, true) then
    return
  end
  if windows then
    path = path:gsub('\\', '/'):gsub('^%a:', string.upper)
  end
  if path:sub(1, 1) ~= '/' or path:find '/%.%.?/' then
    path = vim.fn.fnamemodify(path, ':p')
  end
  return windows and path:gsub('\\', '/') or path
end

-- bufnr(string) matches patterns, and bufadd() can create a buffer. Index
-- names once and follow buffer events, retaining no entries for missed paths.
local names, buffers = {}, {}
-- Cache at most one resolved alias per buffer. Verify it on every hit because
-- replacing a symlink does not trigger a Neovim buffer event.
local aliases, resolved = {}, {}
local function index(buf, remove)
  local old = names[buf]
  if old and buffers[old] == buf then
    buffers[old] = nil
  end
  names[buf] = nil
  if resolved[buf] then
    aliases[resolved[buf]], resolved[buf] = nil, nil
  end
  if not remove then
    local name = filename(api.nvim_buf_get_name(buf))
    if name then
      names[buf], buffers[name] = name, buf
    end
  end
end

local initialized = false
local function initialize()
  api.nvim_create_autocmd({ 'BufNew', 'BufFilePost', 'BufWipeout' }, {
    group = api.nvim_create_augroup('DapVirtualTextSources', {}),
    callback = function(event)
      index(event.buf, event.event == 'BufWipeout')
    end,
  })
  for _, buf in ipairs(api.nvim_list_bufs()) do
    index(buf, false)
  end
  initialized = true
end

---Resolve only loaded buffers, without loading or creating missing sources.
---@param path? string
---@return integer?
function M.buffer(path)
  if type(path) ~= 'string' or path == '' or path:find('\0', 1, true) then
    return
  end
  if not initialized then
    initialize()
  end
  local name = filename(path)
  if not name then
    return
  end
  local buf = buffers[name]
  if buf then
    local valid = api.nvim_buf_is_valid(buf)
    if valid and filename(api.nvim_buf_get_name(buf)) == name then
      return api.nvim_buf_is_loaded(buf) and buf or nil
    end
    index(buf, not valid)
  end
  -- A :noautocmd edit during session restore can bypass both index events.
  -- Check the active buffer on misses without scanning unrelated buffers.
  local current = api.nvim_get_current_buf()
  if filename(api.nvim_buf_get_name(current)) == name then
    index(current, false)
    return current
  end
  if name:match '^%a[%w+.-]+:/' then
    return
  end
  -- A link may change between stops. Ask the filesystem before accepting
  -- an alias, including when the buffer was originally opened via the link.
  local real = vim.uv.fs_realpath(name)
  if not real then
    return
  end
  buf = buffers[filename(real)] or aliases[real]
  if buf and api.nvim_buf_is_loaded(buf) and vim.uv.fs_realpath(api.nvim_buf_get_name(buf)) == real then
    return buf
  end
  if vim.fn.bufloaded(name) == 1 then
    for _, candidate in ipairs(api.nvim_list_bufs()) do
      if api.nvim_buf_is_loaded(candidate) and vim.uv.fs_realpath(api.nvim_buf_get_name(candidate)) == real then
        -- A hidden buffer can also miss the rename event. Repair its
        -- primary key before caching the alias, so later hits stay cheap.
        index(candidate, false)
        aliases[real], resolved[candidate] = candidate, real
        return candidate
      end
    end
  end
end

-- nvim-dap names adapter-owned buffers by session and handle. Their path
-- can be just a display hint and must never select a local file by itself.
function M.frame_buffer(frame, session_id)
  local source = frame and frame.source
  if not source then
    return
  end
  if (source.sourceReference or 0) > 0 then
    if session_id then
      return M.buffer(('dap-src://%d/%d/%s'):format(session_id, source.sourceReference, source.path or ''))
    end
    return
  end
  return M.buffer(source.path)
end

---Resolve the parser the renderer will use. Health also needs the detected filetype and language
---when the buffer has no parser, so keep those results separate.
---@param buf integer
---@return vim.treesitter.LanguageTree? parser
---@return string? lang
---@return string filetype
function M.parser(buf)
  local ft = vim.bo[buf].filetype
  if ft == '' then
    -- With filetype detection disabled, Neovim 0.12.0 can raise on an unknown
    -- file because g:ft_ignore_pat is unset. Treat it as an unidentified buffer.
    local ok, detected = pcall(vim.filetype.match, { buf = buf })
    ft = ok and detected or ''
  end
  local lang = vim.treesitter.language.get_lang(ft)
  if not lang then
    return nil, nil, ft
  end
  -- get_parser returns nil when the parser is missing or the frame's buffer is unloaded.
  return vim.treesitter.get_parser(buf, lang), lang, ft
end

-- Injected trees can have a different language from the buffer's main parser.
function M.locals(lang)
  local ok, query = pcall(vim.treesitter.query.get, lang, 'locals')
  if ok then
    return query
  end
  vim.notify_once(
    ('Invalid locals query for %s. Check the parser and queries on runtimepath.'):format(lang),
    vim.log.levels.WARN
  )
  return nil
end

return M
