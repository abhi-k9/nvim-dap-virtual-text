#!/usr/bin/env bash
# Use a fresh directory per installation. Nothing is installed system-wide.
set -euo pipefail
: "${DAP_TEST_DEPS:?Set DAP_TEST_DEPS to a fresh directory}"
cd "$DAP_TEST_DEPS"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# Verify downloads before unpacking, compiling or executing anything.
download() {
  local url=$1 dest=$2 digest=$3
  curl --proto '=https' --retry 3 -fsSL "$url" -o "$dest"
  printf '%s  %s\n' "$digest" "$dest" | sha256sum --check
}

source_archive() {
  local repo=$1 revision=$2 dest=$3
  download "https://codeload.github.com/$repo/tar.gz/$revision" "$tmp/archive.tar.gz" "$4"
  mkdir "$dest"
  tar xzf "$tmp/archive.tar.gz" --strip-components=1 -C "$dest"
}

grammar() {
  local lang=$1
  source_archive "tree-sitter/tree-sitter-$lang" "$2" "$tmp/$lang" "$3"
  local src="$tmp/$lang/${4:-src}"
  cc -O1 -shared -fPIC -I "$src" "$src/parser.c" "$src/scanner.c" -o "parsers/parser/$lang.so"
}

fixtures() {
  source_archive mfussenegger/nvim-dap 844fb68fb8716fb85e68e133668f4f195ac7aa5f dap \
    251dfe981f921b4a29cdb5fe27e897d3e6529d228a99fecd148c3d6ecfedd745
  source_archive nvim-treesitter/nvim-treesitter ac130d8d0b6bbcd7e1bb77c350790739557b224b treesitter \
    dfc58a2e5941e25f339f3b14b96a2e34bb406bb347496ef2e35279960a04aa43

  # Match lua/nvim-treesitter/parsers.lua in the query checkout above.
  # Use Neovim's bundled Lua parser to exercise each editor release.
  mkdir -p parsers/parser
  grammar cpp c009222808634c1014f82438d4883753516a2c24 \
    6c6efaf024f5c02fee0403e4e2373346eeadc40828587bcfad9351df2f0a7986
  grammar php v0.25.2 3278e2454581261adea5c27bdbc41f7051deaf748a44d6436545b50ce5c70794 php/src
  grammar python v0.25.0 4609a3665a620e117acf795ff01b9e965880f81745f287a16336f4ca86cf270c
}

editor() {
  local tag="v$1" digest
  case "$1" in
    0.12.0) digest=160b69125defb16e60b283b69be112fd4850d67ac8f9a752328c20ad43ec34af ;;
    0.12.7) digest=bb488a65a18b75c4bf35f128ac91b962eab845ba0e89685f33609b70f6090a12 ;;
    0.13.0) digest=c5729f72f4e1928b5a986237f6b9e0751471724734389c3d6110dab857a805a0 ;;
    nightly)
      # Only nightly moves. Refuse to run an asset without its release digest.
      tag=nightly
      digest=$(curl --proto '=https' --retry 3 -fsSL https://api.github.com/repos/neovim/neovim/releases/tags/nightly |
        jq -er '.assets[] | select(.name == "nvim-linux-x86_64.tar.gz") | .digest | capture("^sha256:(?<hash>[0-9a-f]{64})$").hash')
      ;;
    *) echo "Unknown Neovim release: $1" >&2; exit 2 ;;
  esac
  download "https://github.com/neovim/neovim/releases/download/$tag/nvim-linux-x86_64.tar.gz" \
    "$tmp/nvim.tar.gz" "$digest"
  mkdir nvim
  tar xzf "$tmp/nvim.tar.gz" --strip-components=1 -C nvim
}

# Published Linux x86-64 binaries let CI use the same tools without sudo.
tools() {
  mkdir bin luals
  download https://github.com/lunarmodules/luacheck/releases/download/v1.2.0/luacheck \
    bin/luacheck d68da17fca0697d9e2fb04201f3884abd259fa558b3a449bccaed47f1390defc
  download https://github.com/JohnnyMorganz/StyLua/releases/download/v2.7.0/stylua-linux-x86_64.zip \
    "$tmp/stylua.zip" 0614b17b21f02f8ac6f39723c5a2f1920c3421ecefa4e5a79e0e7a871d821849
  unzip -q "$tmp/stylua.zip" -d bin
  chmod +x bin/luacheck bin/stylua

  local version=3.19.4
  download "https://github.com/LuaLS/lua-language-server/releases/download/$version/lua-language-server-$version-linux-x64.tar.gz" \
    "$tmp/luals.tar.gz" a43117ea088ff99c5b312e57c2d491d5fe4d31c9014550778d95aee1e356a558
  tar xzf "$tmp/luals.tar.gz" -C luals
}

for target in "${@:-fixtures}"; do
  case "$target" in
    fixtures) fixtures ;;
    tools) tools ;;
    *) editor "$target" ;;
  esac
done
