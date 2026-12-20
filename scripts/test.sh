#!/usr/bin/env bash
# Run from the repository root. Each invocation starts a fresh editor and
# shares only disposable XDG state with the other tests in this run.
set -euo pipefail
: "${DAP_TEST_DEPS:?Run scripts/install-test-deps.sh first}"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export XDG_CONFIG_HOME="$tmp/config" XDG_DATA_HOME="$tmp/data" XDG_CACHE_HOME="$tmp/cache"
export XDG_STATE_HOME="$tmp/state" XDG_RUNTIME_DIR="$tmp/run"
mkdir -m 700 "$XDG_RUNTIME_DIR"
unset NVIM_APPNAME VIMINIT EXINIT VIM VIMRUNTIME

run() {
  echo "Running $*"
  nvim --headless -u NONE -i NONE --cmd 'lua
    vim.opt.runtimepath:prepend(".")
    for _, dir in ipairs({"dap", "parsers", "treesitter/runtime"}) do
      vim.opt.runtimepath:append(vim.env.DAP_TEST_DEPS .. "/" .. dir)
    end' -l "$@"
}

if (( $# )); then
  run "$@"
  exit
fi

run tests/listeners.lua
run tests/lifecycle.lua
run tests/annotations.lua
run tests/rendering.lua
run tests/source.lua
run tests/source_benchmark.lua
run tests/cpp_shadowing.lua
run tests/scope_lookup.lua lua
run tests/scope_lookup.lua php
run tests/members.lua python
run tests/members.lua php
run tests/refresh_benchmark.lua
