local M = {}

---Resolve only loaded buffers. DAP paths can already be URIs (for example
---jdt://), and uri_to_bufnr would create buffers for missing remote files.
---@param path? string
---@return integer?
function M.buffer(path)
  if not path or path == '' then
    return
  end
  local buf = vim.fn.bufnr(path, false)
  if buf == -1 and path:match '^file://' then
    -- Neovim 0.13 moved the URI helpers under vim.uri.
    local uri = require 'vim.uri'
    local to_fname = uri.to_fname or uri.uri_to_fname
    buf = vim.fn.bufnr(to_fname(path), false)
  end
  if buf ~= -1 and vim.api.nvim_buf_is_loaded(buf) then
    return buf
  end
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
    ('Invalid locals query for %s. Check the parser and queries on runtimepath. %s'):format(lang, tostring(query)),
    vim.log.levels.WARN
  )
  return nil
end

return M
