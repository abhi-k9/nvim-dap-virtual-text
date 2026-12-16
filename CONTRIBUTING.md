# Developing nvim-dap-virtual-text

## Run your first test

Use Git and Neovim 0.12 or later. CI runs the suite on 0.12.0 and 0.13.0.
A nightly job reports upcoming incompatibilities without blocking the release jobs.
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

Suppose the debugger pauses inside `f(x)` with `x = 42`.

1. [The public API](lua/nvim-dap-virtual-text.lua) validates the settings with
   [config.lua](lua/nvim-dap-virtual-text/config.lua) and registers
   [listeners](lua/nvim-dap-virtual-text/listeners.lua) once. nvim-dap calls
   `before` listeners, runs its own callback, then calls `after` listeners.
2. At `before.event_stopped`, [session.lua](lua/nvim-dap-virtual-text/session.lua)
   can still see the previous frames. It snapshots names and values for
   comparison, then records the next request sequence. A later reply with a
   lower sequence belongs to a previous stop, even if the frame ID matches.
3. nvim-dap requests a stack trace, selects a frame and requests its scopes.
   A scope is an adapter group such as locals or arguments. With `all_frames`,
   the stack listeners remember the previous selection and skip the frame
   nvim-dap just requested. Only `load_extra_scopes` uses nvim-dap's private
   `_request_scopes` method. A failure there leaves the selected frame usable.
4. Once the adapter has populated the local variables, `after.variables`
   schedules a refresh. Replies for the same selection share one scheduled
   job. An empty, expensive-only or failed scope reply needs its own redraw
   because no automatic variable reply will follow.
5. [scopes.lua](lua/nvim-dap-virtual-text/scopes.lua) collects named syntax
   nodes, called captures, from the language's `locals` query. It finds the
   scopes surrounding the stopped instruction. If the outer file also defines
   `x`, the nearer parameter wins. This depends on the query identifying both
   declarations and the function boundary.
6. [renderer.lua](lua/nvim-dap-virtual-text/renderer.lua) formats `x`, saves
   the original value for Inspect, then attaches the label to the identifier
   with a Neovim extmark. A later edit invalidates the saved byte ranges.

Read [the dispatcher test](tests/lifecycle.lua) to follow a real nvim-dap
request through a simulated transport. [The listener tests](tests/listeners.lua)
exercise focus changes, exception details and close callbacks.

## State ownership and invalidation

| State | Owner | Lifetime |
| --- | --- | --- |
| Validated options and commands | Public API and config | Repeated setup keeps omitted values and reconciles commands. |
| Previous values | Session | Keyed by session, thread and frame ID. Survives resume, discarded on thread or session exit. |
| Stop reason and queued redraw | Session and listeners | A new stop, resume or exit invalidates pending work. Successful steps can resume without a continued event. |
| Syntax captures and identifier text | Scopes | Shared across frames of one buffer in one refresh. Resolve visibility separately for each frame. |
| Member requests and values | [Members](lua/nvim-dap-virtual-text/members.lua) | Per session and stop, keyed by child handle. A successful write also invalidates them. Replies must match the focused frame and buffer revision. |
| Marks and inspection ranges | Renderer | Clear only buffers marked by the previous render. Save the raw value before grouping labels. |

### Source identity

Start with [the source fixture](tests/source.lua). It opens `sample1.lua`
and stops in `sample[1].lua`. Neovim interprets string arguments to
`bufnr()` as patterns. Calling `bufadd()` would create the missing target.
Instead, [source.lua](lua/nvim-dap-virtual-text/source.lua) indexes buffer
names on first use and updates the index on creation, rename and wipeout.
Each hit checks the live name and loaded state. Only a filesystem alias
can require a second search, and a cached alias is verified on each use.

The renderer, stop reasons and member requests all resolve the same frame.
A positive reference selects the session-specific `dap-src://` buffer named
by nvim-dap. Its path hint alone could identify a different local file.
Rename and unload discard inspection ranges and saved member nodes.
[The source benchmark](tests/source_benchmark.lua) compares median times
in microseconds over 101 batches of ten lookups or redraws with 10 and
2,000 named buffers. Keep timing informational and verify the marks.

## Choose a starting point for a change

| Behavior | Start here | Regression test |
| --- | --- | --- |
| Pausing, stepping or setting options | [Listeners](lua/nvim-dap-virtual-text/listeners.lua) and [session](lua/nvim-dap-virtual-text/session.lua) | [Lifecycle](tests/lifecycle.lua) |
| Placement, formatting or inspection | [Renderer](lua/nvim-dap-virtual-text/renderer.lua) | [Annotations](tests/annotations.lua) and [rendering](tests/rendering.lua) |
| Name matching or shadowing | [Scopes](lua/nvim-dap-virtual-text/scopes.lua) | [Scope order](tests/scope_lookup.lua), [C++](tests/cpp_shadowing.lua) and [Lua and Python](tests/rendering.lua) |
| Python attributes or PHP properties | [Members](lua/nvim-dap-virtual-text/members.lua) | [Member requests and edits](tests/members.lua) |
| Missing files, parsers or queries | [Source](lua/nvim-dap-virtual-text/source.lua) and [health](lua/nvim-dap-virtual-text/health.lua) | [Health report](tests/annotations.lua) and [source failures](tests/rendering.lua) |
| Work done per redraw | Session queue, capture collection and extmark cleanup | [Refresh benchmark](tests/refresh_benchmark.lua) |

For a new option or command, update the [Neovim help](doc/nvim-dap-virtual-text.txt).
For live debugging, see [Try it at a breakpoint](README.md#try-it-at-a-breakpoint).

## Run the rest of the suite

These cases work with the same dependencies as the first test.

```bash
run_test tests/lifecycle.lua
run_test tests/annotations.lua
run_test tests/scope_lookup.lua lua
run_test tests/refresh_benchmark.lua
```

The benchmark verifies the final marks and asserts counts of namespace clears,
Tree-sitter scans and extmark writes. It also measures name reads for five
recursive frames over 1,000 definitions and scope lookups for 500 sibling
functions. Empty scopes and unrelated replies should perform no name reads.
Compare `median_us` across repeated runs on the same machine with the same
editor and dependencies. Keep CI assertions on work counts so runner load
does not decide whether a test passes.

For the language-specific cases, add parsers and queries to the temporary
runtime path. The following Linux commands use a C compiler, curl, tar and jq.
The pinned checkout supplies query files and matching grammar revisions through
its lockfile. CI uses these as test data. End users can choose any compatible
query provider.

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

run_test tests/rendering.lua
run_test tests/source.lua
run_test tests/source_benchmark.lua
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

CI also checks the plugin against Neovim 0.13.0 and nvim-dap type definitions.
With `lua-language-server` (CI uses 3.19.2), `jq` and `nvim` on your path, keep
`DAP_TEST_DEPS` set from the first test and run

```bash
./scripts/check-types.sh
```

The script creates a disposable LuaLS configuration. The workflow verifies
the downloaded language server's checksum. Dependabot checks GitHub Actions
weekly. When changing the Tree-sitter fixture revision, rebuild all three
parsers and rerun the matrix together.
