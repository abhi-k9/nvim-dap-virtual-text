local M = {}

function M.parser(buf)
  local ft = vim.bo[buf].filetype
  if ft == '' and vim.filetype and vim.filetype.match then
    ft = vim.filetype.match { buf = buf } or ''
  end
  if ft == '' then
    return nil, nil, ft
  end
  local ts = vim.treesitter
  local lang, ok, parser
  if ts.language and ts.language.get_lang then
    lang = ts.language.get_lang(ft)
    if lang then
      ok, parser = pcall(ts.get_parser, buf, lang)
    end
  else
    local installed, parsers = pcall(require, 'nvim-treesitter.parsers')
    if installed then
      lang = parsers.get_buf_lang(buf)
      ok, parser = pcall(parsers.get_parser, buf, lang)
    end
  end
  return ok and parser or nil, lang, ft
end

function M.locals(lang)
  local q = vim.treesitter.query
  return (q.get or q.get_query)(lang, 'locals')
end

return M
