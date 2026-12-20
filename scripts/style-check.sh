#!/usr/bin/env bash
# Use the repository's Luacheck and StyLua settings for the plugin and tests.
set -euo pipefail
luacheck . --codes
stylua --check .
