local M = {}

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
  return vim.treesitter.query.get(lang, 'locals')
end

return M
