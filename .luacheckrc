-- Reuse lint results for Lua files that have not changed.
cache = true

-- Glorious list of warnings: https://luacheck.readthedocs.io/en/stable/warnings.html
ignore = {
  "212", -- Unused argument, In the case of callback function, _arg_name is easier to understand than _, so this option is set to off.
  "411", -- Redefining a local variable.
  "412", -- Redefining an argument.
  "421", -- Shadowing a variable
  "422", -- Shadowing an argument
  "431", -- Shadowing a variable
  "122" -- Indirectly setting a readonly global
}

-- Neovim supplies the vim global to both the plugin and the headless tests.
read_globals = {
  "vim",
}
