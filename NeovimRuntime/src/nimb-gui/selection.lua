-- SPDX-License-Identifier: MIT

local M = {}

M.modes = { v = true, V = true, ["\22"] = true }

---The visual selection, if there is one, read without touching a register or
---leaving the mode the user is in.
function M.text()
  local mode = vim.fn.mode()
  if not M.modes[mode] then
    return
  end
  local lines = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode })
  local text = table.concat(lines, "\n")
  -- Linewise selections carry their final newline, the way yanking them does.
  if mode == "V" then
    text = text .. "\n"
  end
  return text
end

return M
