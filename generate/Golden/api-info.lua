-- SPDX-License-Identifier: MIT

-- A cross-section of nvim --api-info, for the generator's golden test:
-- nvim --clean -l generate/Golden/api-info.lua > generate/Golden/api-info.json

local functions = {
  nvim_buf_get_name = true,
  nvim_buf_set_lines = true,
  nvim_exec_lua = true,
  nvim_get_mode = true,
  nvim_input = true,
  nvim_list_wins = true,
  nvim_tabpage_list_wins = true,
  nvim_ui_attach = true,
  nvim_win_get_cursor = true,
  nvim_win_set_hl_ns = true,
  nvim_get_hl_by_name = true,
  nvim_get_option = true,
}
local ui_events = {
  flush = true,
  grid_line = true,
  grid_resize = true,
  mode_info_set = true,
  tabline_update = true,
  win_float_pos = true,
  win_pos = true,
  win_viewport = true,
}

local info = vim.fn.api_info()
local subset = {
  version = info.version,
  types = info.types,
  error_types = info.error_types,
  ui_options = info.ui_options,
  functions = vim.tbl_filter(function(f)
    return functions[f.name]
  end, info.functions),
  ui_events = vim.tbl_filter(function(e)
    return ui_events[e.name]
  end, info.ui_events),
}
io.write(vim.json.encode(subset), "\n")
