# nvim-dap-virtual-text

See variable values beside their names while debugging in Neovim. When execution
pauses, the plugin matches variables from the selected nvim-dap stack frame to
identifiers in the source using Tree-sitter. The annotations are virtual text
and leave the file contents untouched.

![Variable values displayed inline after their names](https://user-images.githubusercontent.com/7189118/236633778-5e18c02c-4415-46a4-b903-6ee06764ef2a.png)

## Install and enable

1. Configure [nvim-dap](https://github.com/mfussenegger/nvim-dap) and a debug
   adapter for your language. You should be able to stop at a breakpoint.
2. Install a Tree-sitter parser and a `locals.scm` query for that language.
   The query must capture variable definitions. To annotate uses too, it must
   also capture references. On Neovim 0.9 and later, any provider of the
   parser and queries works. Older versions use nvim-treesitter's Lua helpers.
3. Install the plugin with your plugin manager. For example, with vim-plug
   and [nvim-treesitter](https://github.com/nvim-treesitter/nvim-treesitter)
   as your parser and query provider, use the following declarations.

   ```vim
   Plug 'mfussenegger/nvim-dap'
   Plug 'nvim-treesitter/nvim-treesitter', {'do': ':TSUpdate'}
   Plug 'abhi-k9/nvim-dap-virtual-text'
   ```

4. Call setup after the plugins load. In `init.lua`, use the following line.

   ```lua
   require('nvim-dap-virtual-text').setup()
   ```

   In `init.vim`, use `lua require('nvim-dap-virtual-text').setup()`.

## Try it at a breakpoint

1. Set a breakpoint after a local variable receives a value. Start your
   configured nvim-dap session and open the source for the selected frame.
2. Look at the variable's definition. By default its value appears inline on
   Neovim 0.10 and later, or at the end of the line on earlier versions. Step
   over an assignment to see the changed value highlighted at the next stop.
3. Put the cursor on the annotated **identifier** and run
   `:DapVirtualTextInspect` to read the full adapter value, including line
   breaks. This also works when you shorten the displayed annotation.
4. To look up a direct Python attribute such as `self._hooks` or a PHP
   property such as `$this->id`, place the cursor on the member name and run
   `:DapVirtualTextShowMember`. The adapter must supply children for the object
   in the selected frame. Calls, dynamic names and chained lookups are unsupported.

Use `:DapVirtualTextToggle` to hide or show annotations during a session.
If values are missing, run `:checkhealth nvim-dap-virtual-text` from the source
buffer while paused. It reports the filetype, parser, locals query and number
of variables loaded for the selected frame.

## Configure the display

For end-of-line annotations that use the buffer's comment syntax and fit long
values into 60 display cells, pass these options to your setup call.

```lua
require('nvim-dap-virtual-text').setup({
  virt_text_pos = 'eol',
  commented = true,
  max_value_width = 60,
})
```

For every option and default, highlight groups, commands, Lua equivalents and
a custom formatter example, open `:help nvim-dap-virtual-text` in Neovim or
read the [help file](doc/nvim-dap-virtual-text.txt).

<details>
<summary>More display examples</summary>

Selected frame with change highlighting disabled

![Values for the selected frame](https://user-images.githubusercontent.com/7189118/81495691-5d937400-92b2-11ea-8995-17daeda593cc.gif)

All frames with change highlighting disabled

![Values across stack frames](https://user-images.githubusercontent.com/7189118/81495701-6b48f980-92b2-11ea-8df4-dd476dc825bc.gif)

Variable annotations in source buffers

![Debugger annotations alongside source code](https://user-images.githubusercontent.com/7189118/82733259-f4304e00-9d12-11ea-90da-addebada2e18.png)
![Another source buffer with variable values](https://user-images.githubusercontent.com/7189118/91160889-485c1d00-e6ca-11ea-9c70-e329c50ed1e1.png)

Comment syntax with `commented = true`

![Annotations using the filetype's comment syntax](https://user-images.githubusercontent.com/6146545/134688673-49c86368-ed51-4f16-82b4-fce05bcd9767.PNG)

Fixed window column with `virt_text_win_col = 80`

![Aligned values with the changed value of x highlighted](https://user-images.githubusercontent.com/7189118/139598856-d45e02ef-62f6-4f7e-a619-ed9b48d53cc1.png)

Exception messages at the stopped line

![An exception displayed beside the stopped line](https://user-images.githubusercontent.com/7189118/115946315-b3136180-a4c0-11eb-8d8b-980b11464448.png)
![Exception details supplied by the adapter](https://user-images.githubusercontent.com/7189118/115946346-db9b5b80-a4c0-11eb-8582-6075d818d869.png)

</details>

## Contributing

Run a first headless test and trace a variable from a debugger reply to a buffer annotation
in the [contributor guide](CONTRIBUTING.md).
