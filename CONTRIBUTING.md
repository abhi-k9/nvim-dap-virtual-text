# Developing nvim-dap-virtual-text

## Run the tests

Use Neovim 0.12 or later. From the repository root on Linux, run the following
in Bash with curl, tar, sha256sum and a C compiler on your path.

```bash
export DAP_TEST_DEPS
DAP_TEST_DEPS=$(mktemp -d)
./scripts/install-test-deps.sh
./scripts/test.sh tests/listeners.lua
./scripts/test.sh
```

Keep the same shell for the commands below. The installer downloads verified
copies of nvim-dap and nvim-treesitter and compiles the C++, PHP and Python
parsers. Neovim supplies Lua. Use a fresh directory when updating dependencies.
The runner starts a clean editor for each case with disposable XDG directories.
The default suite needs no debug adapter or network access after installation.

For a single language case, pass the test path and its language argument.

```bash
./scripts/test.sh tests/scope_lookup.lua php
./scripts/test.sh tests/members.lua python
```

The member tests deliberately simulate a failed request and retry it. A
`Could not retrieve members` message followed by `PASS` is expected.

### Optional live debugger

With Python 3 and venv available, exercise actual nvim-dap commands against
debugpy. The [fixture](tests/fixtures/stepping.py) stops before the increment.
The [test](tests/debugpy.lua) checks the initial and stepped values, a direct
member lookup, and cleanup when the process exits.

```bash
python3 -m venv "$DAP_TEST_DEPS/py"
"$DAP_TEST_DEPS/py/bin/python" -m pip install debugpy
./scripts/test.sh tests/debugpy.lua "$DAP_TEST_DEPS/py/bin/python"
```

## Follow a variable through the plugin

Suppose the debugger pauses inside `f(x)` with `x = 42`.

1. The [public module](lua/nvim-dap-virtual-text.lua) validates settings
   through [config](lua/nvim-dap-virtual-text/config.lua), reconciles commands
   and registers [listeners](lua/nvim-dap-virtual-text/listeners.lua) once.
   nvim-dap runs before-listeners, its own callback, then after-listeners.
2. Before nvim-dap replaces the frames, [session](lua/nvim-dap-virtual-text/session.lua)
   saves previous values for change highlighting. It records the next request
   sequence so a delayed reply from an earlier stop cannot redraw this one.
3. nvim-dap requests the stack and the selected frame's scopes. With
   `all_frames`, only `load_extra_scopes` calls nvim-dap's private
   `_request_scopes` method. A failure there leaves the selection usable.
4. Variables replies for the same selection share one queued refresh. Empty,
   expensive-only and failed scope replies trigger a refresh themselves
   because no automatic variables reply will follow.
5. [Source](lua/nvim-dap-virtual-text/source.lua) resolves the exact loaded
   buffer. [Scopes](lua/nvim-dap-virtual-text/scopes.lua) collects identifiers
   from the locals query and finds the declarations enclosing the stopped
   instruction. A parameter named `x` takes precedence over an outer `x`.
6. The [renderer](lua/nvim-dap-virtual-text/renderer.lua) formats the label,
   saves the raw value and source range for Inspect and places an extmark.
   Returning `nil` from the formatter skips both the mark and the saved value.

## State and regression coverage

Run `./scripts/test.sh tests/lifecycle.lua` for overlapping stack pages and
a nested refresh. Run `./scripts/test.sh tests/rendering.lua` for source
edits inside a formatter. A superseded pass must stop before placing marks.

| Area | Invariant | Tests |
| --- | --- | --- |
| Session | Compare values within a session, thread and frame ID. Drop pending work on resume, exit or a new stop. | [Dispatcher](tests/lifecycle.lua), [listeners](tests/listeners.lua) |
| Source | Never create buffers for missing sources. Check aliases after symlink changes. Test nested URLs in file URI queries and buffers restored with `:noautocmd`. A positive reference identifies a session-specific `dap-src://` buffer. | [Source identity](tests/source.lua), [lookup benchmark](tests/source_benchmark.lua) |
| Visibility | Share captures and names within one refresh. Resolve bindings separately for each frame. | [Scope order](tests/scope_lookup.lua), [C++](tests/cpp_shadowing.lua), [Lua and Python](tests/rendering.lua) |
| [Members](lua/nvim-dap-virtual-text/members.lua) | Share children by handle for one stop. Check frame and buffer revision before applying a reply. A successful write invalidates cached and pending lookups. | [Python and PHP](tests/members.lua) |
| Display and [health](lua/nvim-dap-virtual-text/health.lua) | Clear only marked buffers. Discard source ranges on rename or unload. Health reads loaded scopes without sending requests. | [Annotations](tests/annotations.lua), [rendering](tests/rendering.lua), [refresh benchmark](tests/refresh_benchmark.lua) |

Keep assertions on work counts. Ten replies for one selection should cause
one clear and one query scan. Five frames sharing 1,000 definitions should read
1,000 names. Unique top-level Lua locals need no scope walks. Unrelated
replies and empty scopes should read no names. Compare
`median_us` only on the same machine with the same editor and dependencies.

## Run CI checks locally

The [workflow](.github/workflows/regressions.yml) lists the tested versions.
Released editors are required and nightly is advisory. The same
[installer](scripts/install-test-deps.sh) pins the exact fixtures and tools.
On Linux x86-64 with jq and unzip, reproduce the stable job in your temporary
directory with these commands.

```bash
./scripts/install-test-deps.sh 0.13.0 tools
export PATH="$DAP_TEST_DEPS/nvim/bin:$DAP_TEST_DEPS/bin:$DAP_TEST_DEPS/luals/bin:$PATH"
./scripts/test.sh
./scripts/style-check.sh
./scripts/check-types.sh
```

The type check uses Neovim and nvim-dap's Lua definitions and a temporary
LuaLS configuration. When updating the Tree-sitter revision, match grammar
versions to its `lua/nvim-treesitter/parsers.lua`, verify the archive digests
and rerun all versions. Dependabot tracks action updates separately.

For public behavior changes, update the [Neovim help](doc/nvim-dap-virtual-text.txt).
Keep generated tags, compiled parsers and tool downloads out of the checkout.
