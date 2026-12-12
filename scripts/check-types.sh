#!/usr/bin/env bash
# Run from the repository root. Use the editor and nvim-dap types from
# the same installations as the tests, without writing a local .luarc.
set -euo pipefail
: "${DAP_TEST_DEPS:?Set DAP_TEST_DEPS to the directory containing dap/}"
runtime=$(nvim --headless -u NONE -i NONE -c 'lua io.write(vim.env.VIMRUNTIME)' -c qa)
dap=$(cd "$DAP_TEST_DEPS/dap/lua" && pwd)
test -d "$runtime/lua"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
jq -n --arg runtime "$runtime/lua" --arg dap "$dap" '{
  "runtime.version": "LuaJIT",
  "runtime.path": ["?.lua", "?/init.lua"],
  "workspace.library": [$runtime, $dap],
  "workspace.checkThirdParty": false
}' > "$tmp/luarc.json"
lua-language-server --check=lua --checklevel=Warning --check_format=pretty \
  --configpath="$tmp/luarc.json" --logpath="$tmp/logs"
