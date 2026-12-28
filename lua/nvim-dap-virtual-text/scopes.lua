-- Copyright (C) 2020 Stephan Seitz
-- SPDX-License-Identifier: GPL-3.0-only

-- A refresh shares syntax between frames. Visibility and adapter values
-- depend on the selected instruction and must be resolved per frame.
local source = require 'nvim-dap-virtual-text.source'
local M = {}

-- A PHP query may capture either the whole variable ($value) or just its name (value).
function M.key(name, lang)
  return lang == 'php' and name:gsub('^%$', '') or name
end

function M.variables(scopes, lang)
  local variables, locals = {}, {}
  for _, scope in ipairs(scopes or {}) do
    for _, variable in pairs(scope.variables or {}) do
      local key = M.key(variable.name, lang)
      -- Once a local wins, later scopes cannot shadow it. Keep the original
      -- adapter object so the formatter also sees any adapter-specific fields.
      if not locals[key] then
        variables[key] = variable
        if scope.presentationHint == 'locals' then
          locals[key] = true
        end
      end
    end
  end
  return variables
end

function M.has_variables(scopes)
  for _, scope in ipairs(scopes) do
    if scope.variables and next(scope.variables) then
      return true
    end
  end
  return false
end

---@class DapVirtualTextTree
---@field root TSNode
---@field nodes TSNode[]
---@field definitions table<integer, boolean>
---@field owners table<string, boolean>
---@field scoped boolean
---@field names? string[] Identifier text for this refresh only.

---@class DapVirtualTextCaptures
---@field lang string
---@field trees DapVirtualTextTree[]

-- Multiple frames reuse identifier text. In a flat Lua chunk, the same
-- pass tells us whether we need binding resolution at all. Unique names
-- can go straight to the renderer without walking their syntax ancestors.
local function index_names(buf, lang, nodes, definitions, flat_lua)
  local names, seen = {}, {}
  local repeated = false
  for i, node in ipairs(nodes) do
    local name = M.key(vim.treesitter.get_node_text(node, buf), lang)
    names[i] = name
    if flat_lua and definitions[i] then
      repeated = repeated or seen[name] == true
      seen[name] = true
    end
  end
  return names, repeated
end

---Index scope IDs once per syntax tree, including injected languages. Use
---parallel arrays to avoid a separate Lua object for every identifier.
---@param buf integer
---@param options nvim_dap_virtual_text_options
---@return DapVirtualTextCaptures?
function M.collect(buf, options)
  local parser, lang = source.parser(buf)
  if not parser then
    return
  end
  local captures = { lang = lang, trees = {} }
  parser:parse()
  parser:for_each_tree(function(tree, ltree)
    local query = source.locals(ltree:lang())
    if not query then
      return
    end
    local root = tree:root()
    local nodes, definitions, owners = {}, {}, {}
    local kinds = {}
    for id, cap in ipairs(query.captures) do
      if cap:find('scope', 1, true) then
        kinds[id] = 'scope'
      elseif cap:find('definition', 1, true) then
        kinds[id] = 'definition'
      elseif options.all_references and cap:find('reference', 1, true) then
        kinds[id] = 'reference'
      end
    end
    for _, match in query:iter_matches(root, buf, 0, -1) do
      for id, matched in pairs(match) do
        local kind = kinds[id]
        if kind == 'scope' then
          for _, node in ipairs(matched) do
            owners[node:id()] = true
          end
        elseif kind then
          for _, node in ipairs(matched) do
            nodes[#nodes + 1] = node
            if kind == 'definition' then
              definitions[#nodes] = true
            end
          end
        end
      end
    end
    -- The root is the implicit outer scope, even when a query omits it.
    local lua_chunk = lang == 'lua' and owners[root:id()]
    owners[root:id()] = nil
    local scoped = next(owners) ~= nil
    local flat_lua = lua_chunk and not scoped
    local names, repeated
    if options.all_frames or flat_lua then
      names, repeated = index_names(buf, lang, nodes, definitions, flat_lua)
    end
    captures.trees[#captures.trees + 1] = {
      root = root,
      nodes = nodes,
      definitions = definitions,
      owners = owners,
      scoped = scoped or repeated == true,
      names = names,
    }
  end)
  return captures
end

-- Rank only scopes enclosing the stopped instruction. The nearest one has
-- rank 1. A candidate in a sibling function has no rank and is invisible.
local function scope_ranks(tree, row, col)
  local ranks = {}
  local cursor = tree.root:descendant_for_range(row, col, row, col)
  local rank = 1
  while cursor do
    local id = cursor:id()
    if tree.owners[id] then
      ranks[id] = rank
      rank = rank + 1
    end
    cursor = cursor:parent()
  end
  ranks[tree.root:id()] = rank
  return ranks, rank
end

---Walk up the syntax tree once per matching identifier. A missing rank
---means the first enclosing scope belongs to another branch.
---@param node TSNode
---@param tree DapVirtualTextTree
---@param ranks table<string, integer>
---@return integer?
function M.scope_rank(node, tree, ranks)
  local parent = node:parent()
  while parent do
    local id = parent:id()
    if tree.owners[id] then
      return ranks[id]
    end
    parent = parent:parent()
  end
  return ranks[tree.root:id()]
end

local function before(node, row, col)
  local r, c = node:start()
  return r < row or (r == row and c <= col)
end

-- A Lua assignment can update an existing outer local. Only a local
-- declaration introduces another binding. Parameters and loop variables
-- are declarations too and do not have an assignment_statement parent.
local function declares(node, lang)
  if lang ~= 'lua' then
    return true
  end
  local list = node:parent()
  local assignment = list and list:parent()
  if not assignment or assignment:type() ~= 'assignment_statement' then
    return true
  end
  local owner = assignment:parent()
  return owner and owner:type() == 'variable_declaration'
end

-- A nested scope can use an outer variable before introducing its own
-- local. Resolve the stopped position and the use site by the same rule.
local function binding_at(declarations, depth, outer, row, col)
  if not declarations then
    return
  end
  for level = depth, outer do
    local sites = declarations[level]
    if sites then
      -- Query captures arrive in source order. A second Lua local of the
      -- same name hides the first one from this point in the block onward.
      local lo, hi = 1, #sites
      while lo < hi do
        local mid = math.ceil((lo + hi) / 2)
        if before(sites[mid], row, col) then
          lo = mid
        else
          hi = mid - 1
        end
      end
      if before(sites[lo], row, col) then
        return sites[lo]
      end
    end
  end
end

---Visit identifiers in query order. Ranks are resolved only for names the
---adapter supplied. Look up names once across frames, never across edits.
---@param captures DapVirtualTextCaptures
---@param buf integer
---@param frame dap.StackFrame
---@param variables table<string,dap.Variable>
---@param items? table<string, {node: TSNode, variable: dap.Variable}>
---@param visit function Return false to abort traversal after a source or session change.
---@return false?
function M.each(captures, buf, frame, variables, items, visit)
  local row = (frame.line or 1) - 1
  local col
  local lang = captures.lang
  for _, tree in ipairs(captures.trees) do
    local ranks, outer
    if tree.scoped then
      -- DAP lines/columns start at one. Some adapters only supply the
      -- line, so use the first nonblank byte rather than column zero.
      if not col then
        local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or ''
        col = math.min(#line, math.max(#(line:match '^%s*'), (frame.column or 1) - 1))
      end
      ranks, outer = scope_ranks(tree, row, col)
    end

    local candidates, bindings = {}, {}
    local names = tree.names
    for i, node in ipairs(tree.nodes) do
      local name = names and names[i] or M.key(vim.treesitter.get_node_text(node, buf), lang)
      local member = items and items[node:id()]
      if member or variables[name] then
        if member or not ranks then
          if visit(node, name, member) == false then
            return false
          end
        else
          local depth = M.scope_rank(node, tree, ranks)
          if depth then
            local entry = { node = node, name = name, depth = depth }
            candidates[#candidates + 1] = entry
            if tree.definitions[i] and declares(node, lang) then
              local by_depth = bindings[name] or {}
              local sites = by_depth[depth]
              if not sites then
                by_depth[depth] = { node }
              elseif lang == 'lua' then
                -- In Python, for example, repeated assignments in one scope
                -- still refer to the same local. Lua declarations are distinct.
                sites[#sites + 1] = node
              end
              bindings[name] = by_depth
            end
          end
        end
      end
    end
    -- Resolve after collecting all declarations. This also prevents an
    -- outer value from appearing on a later, as yet unexecuted inner local.
    local active = {}
    for name, by_depth in pairs(bindings) do
      active[name] = binding_at(by_depth, 1, outer, row, col)
    end
    for _, entry in ipairs(candidates) do
      local by_depth = bindings[entry.name]
      local selected = active[entry.name]
      local binding = binding_at(by_depth, entry.depth, outer, entry.node:start())
      if not selected or selected == binding then
        if visit(entry.node, entry.name) == false then
          return false
        end
      end
    end
  end
  -- Explicit member expressions may not appear in the locals query.
  for _, item in pairs(items or {}) do
    if visit(item.node, item.variable.name, item) == false then
      return false
    end
  end
end

return M
