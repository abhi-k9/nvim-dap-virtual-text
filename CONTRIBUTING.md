# Developing nvim-dap-virtual-text

## Run your first test

Use Git and Neovim 0.12 or later. CI runs the suite on 0.12.0 and 0.13.0.
From the root of your clone, run these commands in a Bash shell. The listener
test uses Neovim's bundled Lua parser, a small locals query supplied by the
test, and a simulated debug session. You can run it before configuring a debugger.

```bash
export DAP_TEST_DEPS="$(mktemp -d)"
git clone -q https://github.com/mfussenegger/nvim-dap.git "$DAP_TEST_DEPS/dap"
git -C "$DAP_TEST_DEPS/dap" checkout -q cfa2d58f4537aca6ca83e2de1a0d9f1491121264

run_test() {
  nvim --headless -u NONE -i NONE --cmd 'set runtimepath^=.' \
    --cmd 'lua for _, dir in ipairs({"dap", "parsers", "treesitter"}) do vim.opt.runtimepath:append(vim.env.DAP_TEST_DEPS .. "/" .. dir) end' \
    -l "$@"
}
run_test tests/listeners.lua
```

The test prints a `PASS` line for each case and exits with status zero. Each
`run_test` starts a new editor, loads this checkout first, and leaves your
normal Neovim configuration out of the run. Keep the same shell for the
commands below.

## Follow one value from a breakpoint to the screen

Suppose the debugger stops in a function with a local named `value`.

1. Start in [the public module](lua/nvim-dap-virtual-text.lua). `setup()`
   registers nvim-dap listeners. The `before.event_stopped` listener can still
   see the previous frames, so it snapshots their values for change highlighting.
   nvim-dap then requests a stack trace, selects a frame, and loads its scopes
   and variables. A scope is an adapter-supplied group such as locals or arguments.
2. Find `after.variables` and `queue_refresh` in that module. By now nvim-dap
   has stored the reply on the scope. Replies for the focused stop share a
   scheduled redraw. If the selected frame has only expensive scopes or none
   at all, `after.scopes` schedules it because no automatic variables reply will follow.
3. Follow `refresh()` into [the renderer](lua/nvim-dap-virtual-text/virtual_text.lua).
   `collect()` uses [source.lua](lua/nvim-dap-virtual-text/source.lua) to get
   the parser and the language's `locals` query. A query **capture** is a named
   syntax node, such as a variable definition. Frames in one buffer share
   captures for this refresh. Each frame supplies its own variable values and
   stopped position for deciding which captures are in scope.
4. In `set_virtual_text()`, follow `value` from `variables_from_scopes()`
   through `display_callback` to `set_mark()`. An **extmark** attaches the
   resulting label to a buffer position. The inspector keeps the original
   adapter value and the identifier's byte range so a shortened label can
   still open the full value. Buffer edits invalidate those saved ranges.

For a concrete example, read `deliver_variables()` and the “current frame
while stepping” case in [the listener test](tests/listeners.lua). They show the
reply, the redraw and the resulting label in one place.

## Choose a starting point for a change

| If you are changing… | Start here | Exercise it with |
| --- | --- | --- |
| Stop, continue, focus or delayed replies | [Listeners and session state](lua/nvim-dap-virtual-text.lua) | [Listener tests](tests/listeners.lua) |
| Formatting, highlight history, truncation or inspection | [Renderer](lua/nvim-dap-virtual-text/virtual_text.lua) | [Annotation tests](tests/annotations.lua) |
| Matching identifiers to adapter variables | [Scope lookup and C++ binding resolution](lua/nvim-dap-virtual-text/virtual_text.lua) | [Scope ordering](tests/scope_lookup.lua) and [C++ shadowing](tests/cpp_shadowing.lua) |
| Python attributes or PHP properties | [On-demand child requests](lua/nvim-dap-virtual-text/members.lua) | [Member tests](tests/members.lua) |
| Missing parser, query or variables | [Source lookup](lua/nvim-dap-virtual-text/source.lua) and [health report](lua/nvim-dap-virtual-text/health.lua) | The `checkhealth` case in [annotation tests](tests/annotations.lua) |
| Work done per redraw | `queue_refresh()`, `collect()` and extmark cleanup | [Refresh benchmark](tests/refresh_benchmark.lua) |

For a new user-facing option or command, update the [Neovim help](doc/nvim-dap-virtual-text.txt).
For a live debugging walkthrough, see [Try it at a breakpoint](README.md#try-it-at-a-breakpoint).

## Run the rest of the suite

These cases work with the same dependencies as the first test.

```bash
run_test tests/annotations.lua
run_test tests/scope_lookup.lua lua
run_test tests/refresh_benchmark.lua
```

The benchmark verifies the final marks and asserts counts of namespace clears,
Tree-sitter scans and extmark writes. Its median timings help compare local runs.

For the language-specific cases, add parsers and queries to the temporary
runtime path. The following Linux commands use a C compiler, curl, tar and jq.
The pinned query checkout supplies the matching grammar revisions through its lockfile.

```bash
git clone -q https://github.com/nvim-treesitter/nvim-treesitter.git "$DAP_TEST_DEPS/treesitter"
git -C "$DAP_TEST_DEPS/treesitter" checkout -q cf12346a3414fa1b06af75c79faebe7f76df080a
mkdir -p "$DAP_TEST_DEPS/parsers/parser"
for lang in cpp php python; do
  rev=$(jq -r --arg lang "$lang" '.[$lang].revision' "$DAP_TEST_DEPS/treesitter/lockfile.json")
  grammar="$DAP_TEST_DEPS/$lang"
  mkdir -p "$grammar"
  curl -fsSL "https://codeload.github.com/tree-sitter/tree-sitter-$lang/tar.gz/$rev" |
    tar -xz --strip-components=1 -C "$grammar"
  src="$grammar/src"
  if [ "$lang" = php ]; then src="$grammar/php/src"; fi
  cc -O1 -shared -fPIC -I "$src" "$src/parser.c" "$src/scanner.c" -o "$DAP_TEST_DEPS/parsers/parser/$lang.so"
done

run_test tests/cpp_shadowing.lua
run_test tests/scope_lookup.lua php
run_test tests/members.lua python
run_test tests/members.lua php
```

The member tests deliberately deliver a failed adapter reply and retry. A
`Could not retrieve members` message followed by `PASS` is expected.

The [headless CI workflow](.github/workflows/regressions.yml) records the tested
versions. If a case reports a missing parser, check that its shared library is
under `parsers/parser/`. If C++ reports a missing locals query, check that the
`treesitter` checkout is on the runtime path as well.

With Luacheck and StyLua on your path, run the same style checks as CI from the repository root.

```bash
./scripts/style-check.sh
stylua --check .
```
