# Changelog

## Unreleased

### Debugger behavior

- Keep values, stop reasons and member inspection on the exact loaded
  source. Renaming a buffer clears stale annotations. A debugger source
  reference can no longer annotate a local file with the same path hint.

- Successful step and continue responses invalidate the old stop even when
  the adapter omits a continued event. Forced refresh cannot restore running
  frames. A failed scope request clears values from the previous frame.
- Recursive calls get separate scope requests. Old stack traces cannot
  trigger new requests after resume or a subsequent stop.
- Successful debugger writes discard cached member values and outstanding
  lookups. Run `:DapVirtualTextShowMember` again to fetch the updated value.

### Rendering and performance

- Match shadowed locals to the active lexical scope when the query identifies
  the competing definitions. Skip invalid queries and unavailable source files.
- Fixed columns account for tabs and wide characters. Fixed-column and
  virtual-line labels include names with the default formatter. Repeated
  virtual-line labels are grouped before inserting separators.
- Frames sharing a buffer reuse identifier text for a single redraw.
  Empty scopes skip syntax collection, and unrelated variable responses
  no longer redraw the selected frame.

### Migration

- Keep calling `require('nvim-dap-virtual-text').setup()`. Public commands,
  defaults and the Neovim 0.12 minimum are unchanged. Use the public module
  if you previously called internal renderer functions directly.
- Invalid option values now fail during setup. Repeating setup preserves
  omitted options, clears marks when disabled and removes commands when
  `enable_commands = false`. Use `false` to reset `virt_text_win_col` or
  `max_value_width`.
- The deprecated `filter_references_pattern` remains available. To replace
  it, set it to `false` and return `nil` from `display_callback` for values
  you want to omit.

## Earlier fork changes

- Added full-value inspection, on-demand Python and PHP member lookups,
  width limits, health diagnostics and C++ loop shadowing support.
- Raised the minimum to Neovim 0.12. Install a parser and a compatible
  `locals.scm` for each language. See the [setup guide](README.md#install-and-enable).
