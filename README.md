# nvim-dap-virtual-text

See debugger values beside the variables in your Neovim source buffer.
When [nvim-dap](https://github.com/mfussenegger/nvim-dap) pauses, the plugin
uses Tree-sitter to match the selected frame's variables to their definitions.
The annotations leave the source file untouched.

## Install and enable

This fork requires **Neovim 0.12 or later**. Use the latest patch release of
your editor series and check nvim-dap's [supported versions](https://github.com/mfussenegger/nvim-dap#installation).
Configure an adapter and confirm you can stop at a breakpoint.

Each language needs a Tree-sitter parser and a compatible `locals.scm` query.
The examples use [nvim-treesitter](https://github.com/nvim-treesitter/nvim-treesitter#quickstart).
Omit it if another provider already supplies both.

### lazy.nvim

Add these specifications to your plugin list. The empty `opts` calls
`setup()` with the defaults.

```lua
return {
  { 'nvim-treesitter/nvim-treesitter', lazy = false, build = ':TSUpdate' },
  {
    'abhi-k9/nvim-dap-virtual-text',
    dependencies = { 'mfussenegger/nvim-dap' },
    opts = {},
  },
}
```

### Native vim.pack

Add this to `init.lua`.

```lua
vim.pack.add({
  'https://github.com/mfussenegger/nvim-dap',
  'https://github.com/nvim-treesitter/nvim-treesitter',
  'https://github.com/abhi-k9/nvim-dap-virtual-text',
})
require('nvim-dap-virtual-text').setup()
```

Other plugin managers can load the same repositories. Call
`require('nvim-dap-virtual-text').setup()` once nvim-dap is on the runtime path.

### Install a language

With nvim-treesitter's main branch, follow its build prerequisites and run
`:TSInstall python` for Python, or substitute your language. Wait for the
installation to finish. Run `:TSUpdate` after upgrading nvim-treesitter.

Run `:checkhealth nvim-dap-virtual-text` from a source buffer. Check the
filetype, parser and locals query. A message about no selected frame is normal
until you pause the debugger.

## Try it at a breakpoint

1. Stop after assigning a local variable. Look beside its definition, then
   step over another assignment to see the changed value highlighted.
2. Put the cursor on the **identifier** and run `:DapVirtualTextInspect` to
   read the full adapter value. The popup can show data hidden by a custom
   formatter or width limit. Return `nil` from the formatter to omit a variable
   from both the annotation and the popup.
3. To request a direct Python attribute such as `self.name` or a PHP property
   such as `$this->id`, place the cursor on the member name and run
   `:DapVirtualTextShowMember`. Repeat after a debugger write.
4. Use `:DapVirtualTextToggle` to hide or show annotations. If values are
   missing, check health again while paused to see the loaded variable count.

## Configure the display

By default only the selected frame is annotated. Set `all_frames = true`
to include callers in the stopped thread. The selected frame wins when
stack pages repeat an ID. Separate calls to a recursive function can
still show different values on the same line.

Pass options to your setup call. This example comments end-of-line labels,
limits each formatted value to 60 display cells and clears labels on resume.

```lua
require('nvim-dap-virtual-text').setup({
  virt_text_pos = 'eol',
  commented = true,
  max_value_width = 60,
  clear_on_continue = true,
})
```

Open `:help nvim-dap-virtual-text` or read the [help file](doc/nvim-dap-virtual-text.txt)
for all options, commands, formatting examples and troubleshooting.

## Contributing

The [contributor guide](CONTRIBUTING.md) explains how to run the local suite,
launch a real debugger and trace a variable from the adapter to the display.
