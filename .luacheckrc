cache = true

-- Neovim supplies vim to the plugin and the headless tests.
read_globals = { "vim", "vim.api" }

-- Fixtures set buffer options and instrument these API calls to count redraw work.
files["tests"].globals = { "vim.bo", "vim.api.nvim_buf_clear_namespace", "vim.api.nvim_buf_set_extmark" }

-- Rendering tests verify that callback and query failures only notify once.
files["tests/rendering.lua"].globals = { "vim.notify" }
files["tests/refresh_benchmark.lua"].read_globals = { "vim.treesitter" }
files["tests/refresh_benchmark.lua"].globals = { "vim.treesitter.get_node_text" }
