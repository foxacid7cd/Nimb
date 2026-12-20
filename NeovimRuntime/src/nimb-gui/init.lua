-- SPDX-License-Identifier: MIT

local r = require("nimb-gui.response")

local M = {}

---@param window integer
---@param topline integer
function M.scroll_window(window, topline)
  if not vim.api.nvim_win_is_valid(window) then
    return
  end
  vim.api.nvim_win_call(window, function()
    local view = vim.fn.winsaveview()
    local cursor_offset = view.lnum - view.topline
    view.topline = topline + 1
    view.lnum = math.min(view.topline + cursor_offset, vim.api.nvim_buf_line_count(0))
    vim.fn.winrestview(view)
  end)
end

---'mousescroll' as Neovim reads it, defaults included.
local function mousescroll_steps()
  local steps = { ver = 3, hor = 6 }
  for axis, count in vim.o.mousescroll:gmatch("(%a+):(%d+)") do
    steps[axis] = tonumber(count)
  end
  return steps
end

local direct_modes = { n = "n", v = "x", V = "x", ["\22"] = "x" }

---Whether a scroll can skip the wheel: only where it would do nothing but
---scroll, and nothing has been mapped to it.
local function scrolls_directly(window, modifier, keys)
  if modifier ~= "" or not window or not vim.api.nvim_win_is_valid(window) then
    return false
  end
  local mode = vim.api.nvim_get_mode()
  local map_mode = direct_modes[mode.mode]
  if mode.blocking or not map_mode then
    return false
  end
  for _, key in ipairs(keys) do
    if vim.fn.maparg(key, map_mode) ~= "" then
      return false
    end
  end
  return true
end

-- Wheel notches owed by trackpad travel too short to make one.
local wheel_remainder = { ver = 0, hor = 0 }

local function send_wheel(grid, row, col, modifier, action, axis, amount, step, precise)
  local events
  if not precise then
    events = math.abs(amount)
  elseif modifier ~= "" then
    events = 1
  else
    local owed = wheel_remainder[axis]
    if (owed < 0) ~= (amount < 0) then
      owed = 0
    end
    owed = owed + amount / step
    local whole = owed < 0 and math.ceil(owed) or math.floor(owed)
    wheel_remainder[axis] = owed - whole
    events = math.abs(whole)
  end
  for _ = 1, events do
    vim.api.nvim_input_mouse("wheel", action, modifier, grid, row, col)
  end
end

---Scrolls the window under the pointer. A trackpad gives lines and columns, a
---wheel gives notches that 'mousescroll' sizes. Where a wheel event would mean
---more than a scroll, wheel events go instead.
---@param window integer?
---@param grid integer
---@param row integer
---@param col integer
---@param lines integer
---@param columns integer
---@param modifier string
---@param precise boolean
function M.scroll(window, grid, row, col, lines, columns, modifier, precise)
  if window == vim.NIL then
    window = nil
  end
  local steps = mousescroll_steps()
  local vertical = lines < 0 and "up" or "down"
  local horizontal = columns < 0 and "left" or "right"
  local keys = {}
  if lines ~= 0 then
    table.insert(keys, lines < 0 and "<ScrollWheelUp>" or "<ScrollWheelDown>")
  end
  if columns ~= 0 then
    table.insert(keys, columns < 0 and "<ScrollWheelLeft>" or "<ScrollWheelRight>")
  end

  if not scrolls_directly(window, modifier, keys) then
    if columns ~= 0 and steps.hor > 0 then
      send_wheel(grid, row, col, modifier, horizontal, "hor", columns, steps.hor, precise)
    end
    if lines ~= 0 and steps.ver > 0 then
      send_wheel(grid, row, col, modifier, vertical, "ver", lines, steps.ver, precise)
    end
    return
  end

  if not precise then
    lines = lines * steps.ver
    columns = columns * steps.hor
  elseif steps.ver == 0 then
    lines = 0
  elseif steps.hor == 0 then
    columns = 0
  end
  local normal = ""
  if lines ~= 0 then
    normal = math.abs(lines) .. (lines < 0 and "\25" or "\5")
  end
  if columns ~= 0 then
    normal = normal .. math.abs(columns) .. (columns < 0 and "zh" or "zl")
  end
  if normal ~= "" then
    vim.api.nvim_win_call(window, function()
      vim.cmd("normal! " .. normal)
    end)
  end
end

---Columns left of the text: number, sign and fold columns.
---@param window integer
function M.text_offset(window)
  if not vim.api.nvim_win_is_valid(window) then
    return
  end
  return r.success(vim.fn.getwininfo(window)[1].textoff)
end

local visual_modes = { v = true, V = true, ["\22"] = true }

---The visual selection, or the current line when nothing is selected, read
---without touching a register or leaving the mode the user is in.
function M.buf_text_for_copy()
  local mode = vim.fn.mode()
  if not visual_modes[mode] then
    return r.success(vim.api.nvim_get_current_line() .. "\n")
  end

  local lines = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode })
  local text = table.concat(lines, "\n")
  -- Linewise selections carry their final newline, the way yanking them does.
  if mode == "V" then
    text = text .. "\n"
  end
  return r.success(text)
end

---Copies, then deletes what it took. Only where deleting means something: in
---insert or terminal mode there is nothing selected to cut.
function M.cut()
  local mode = vim.fn.mode()
  if visual_modes[mode] then
    local result = M.buf_text_for_copy()
    vim.api.nvim_feedkeys("d", "nx", false)
    return result
  elseif mode == "n" then
    local result = M.buf_text_for_copy()
    vim.api.nvim_feedkeys("dd", "nx", false)
    return result
  end
end

local function escape_key()
  return vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
end

---Runs an Ex command given as a dict. Arguments are passed through rather than
---spliced into a command line, so a path needs no escaping. Most callers do not
---wait for the reply, so a failure is also reported in the message area.
---@param cmd table
local function run(cmd)
  -- No file magic: a path holding % or # is a path, not a reference to the
  -- current or alternate file.
  cmd.magic = { file = false, bar = false }
  local ok, err = pcall(vim.api.nvim_cmd, cmd, {})
  if not ok then
    vim.notify(err, vim.log.levels.ERROR)
    return r.failure(err)
  end
end

---Leaves insert or replace mode first, so an undo takes the whole insert with
---it rather than whatever came before it.
local function undo_redo(cmd)
  local mode = vim.fn.mode()
  if mode == "t" or mode == "c" then
    return
  end
  if mode ~= "n" and not visual_modes[mode] then
    vim.api.nvim_feedkeys(escape_key(), "nx", false)
  end
  return run({ cmd = cmd })
end

function M.undo()
  return undo_redo("undo")
end

function M.redo()
  return undo_redo("redo")
end

---Selects the whole buffer, linewise, whatever mode the user is in.
function M.select_all()
  local mode = vim.fn.mode()
  if mode == "t" or mode == "c" then
    return
  end
  local keys = ""
  if mode ~= "n" and not visual_modes[mode] then
    keys = escape_key()
  end
  vim.api.nvim_feedkeys(keys .. "ggVG", "nx", false)
end

function M.edit(path)
  return run({ cmd = "edit", args = { path } })
end

---Opens a directory and makes it the working directory, which is what opening
---a project folder is expected to mean.
---@param path string
function M.open_folder(path)
  local failure = run({ cmd = "cd", args = { path } })
  if failure then
    return failure
  end
  return run({ cmd = "edit", args = { path } })
end

---Puts the cursor on a 1-based line and character column, clamped to the text.
---@param window integer
---@param line integer
---@param column integer?
local function set_cursor(window, line, column)
  local buffer = vim.api.nvim_win_get_buf(window)
  local row = math.max(1, math.min(line, vim.api.nvim_buf_line_count(buffer)))
  local text = vim.api.nvim_buf_get_lines(buffer, row - 1, row, false)[1]
  local byte = vim.fn.byteidx(text, math.max((column or 1) - 1, 0))
  if byte < 0 then
    byte = #text
  end
  vim.api.nvim_win_set_cursor(window, { row, byte })
end

---Whether a buffer is the empty one Neovim starts with, which a file replaces
---rather than opens beside.
---@param buffer integer
local function is_blank(buffer)
  return vim.api.nvim_buf_get_name(buffer) == ""
    and vim.bo[buffer].buftype == ""
    and not vim.bo[buffer].modified
    and vim.api.nvim_buf_line_count(buffer) == 1
    and vim.api.nvim_buf_get_lines(buffer, 0, 1, false)[1] == ""
end

---Deletes the blank buffer a file was shown over, as `nvim file` never makes one.
---@param previous integer
---@param buffer integer
local function delete_if_replaced(previous, buffer)
  if
    previous ~= buffer
    and vim.api.nvim_buf_is_valid(previous)
    and is_blank(previous)
    and #vim.fn.win_findbuf(previous) == 0
  then
    pcall(vim.api.nvim_buf_delete, previous, {})
  end
end

---A tab of its own, so :wq closes the tab rather than quitting Neovim.
---@param buffer integer
local function show_in_tab(buffer)
  local window = vim.fn.win_findbuf(buffer)[1]
  if window then
    vim.api.nvim_set_current_win(window)
  elseif is_blank(vim.api.nvim_get_current_buf()) then
    local previous = vim.api.nvim_get_current_buf()
    vim.api.nvim_win_set_buf(0, buffer)
    delete_if_replaced(previous, buffer)
  else
    vim.cmd.sbuffer({ args = { tostring(buffer) }, mods = { tab = vim.fn.tabpagenr() } })
  end
end

---Removes the marker file `nimb --wait` polls once the buffer leaves its last
---window, is deleted, or Neovim exits. The pid lets it notice a crash.
---@param buffer integer
---@param marker string
local function release_on_close(buffer, marker)
  vim.fn.writefile({ tostring(vim.fn.getpid()) }, marker)
  local group = vim.api.nvim_create_augroup("nimb-wait:" .. marker, { clear = true })
  local function release()
    os.remove(marker)
    vim.api.nvim_del_augroup_by_id(group)
  end
  vim.api.nvim_create_autocmd(
    { "BufWinLeave", "BufDelete", "BufWipeout" },
    { group = group, buffer = buffer, callback = release }
  )
  vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = release })
end

---What `nimb -` read from its stdin, in an unnamed buffer, the way `nvim -` has it.
---@param path string
local function stdin_buffer(path)
  local lines = vim.fn.readfile(path)
  os.remove(path)
  local buffer = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  vim.bo[buffer].modified = false
  local filetype = vim.filetype.match({ buf = buffer, contents = lines })
  if filetype then
    vim.bo[buffer].filetype = filetype
  end
  return buffer
end

---@class nimb.OpenTarget
---@field path string?
---@field stdin string?
---@field line integer?
---@field column integer?
---@field wait string?

---Opens paths handed over by the system: the first in the current window, the
---rest as buffers, a directory as the working directory. Those the nimb command
---waits on each get a tab.
---@param paths (string|nimb.OpenTarget)[]
function M.open_paths(paths)
  for index, entry in ipairs(paths) do
    if type(entry) == "string" then
      entry = { path = entry }
    end
    if entry.path and vim.fn.isdirectory(entry.path) == 1 then
      local failure = M.open_folder(entry.path)
      if failure then
        return failure
      end
    else
      local buffer
      if entry.stdin then
        buffer = stdin_buffer(entry.stdin)
      else
        -- The buffer API rather than :drop and :badd, which take several file
        -- arguments and so split a path on its spaces.
        buffer = vim.fn.bufadd(entry.path)
        vim.bo[buffer].buflisted = true
      end
      local is_shown = entry.wait or index == 1
      if entry.wait then
        show_in_tab(buffer)
        release_on_close(buffer, entry.wait)
      elseif index == 1 then
        local window = vim.fn.win_findbuf(buffer)[1]
        if window then
          vim.api.nvim_set_current_win(window)
        else
          local previous = vim.api.nvim_get_current_buf()
          vim.api.nvim_win_set_buf(0, buffer)
          delete_if_replaced(previous, buffer)
        end
      end
      if is_shown and entry.line then
        set_cursor(vim.api.nvim_get_current_win(), entry.line, entry.column)
      end
    end
  end
end

---Opens paths dropped on a window, there rather than in the current one.
---@param window integer?
---@param paths string[]
function M.drop_paths(window, paths)
  if window and vim.api.nvim_win_is_valid(window) then
    vim.api.nvim_set_current_win(window)
  end
  return M.open_paths(paths)
end

---Sets 'langmap' to what Nimb derived from the keyboard layout, unless the
---user set one of their own.
---@param value string
function M.set_langmap(value)
  local current = vim.o.langmap
  if current ~= "" and current ~= vim.g.nimb_langmap then
    return
  end
  vim.o.langmap = value
  vim.g.nimb_langmap = value
end

function M.write()
  return run({ cmd = "write" })
end

function M.save_as(path)
  -- bang: the save panel already asked about replacing an existing file.
  return run({ cmd = "saveas", bang = true, args = { path } })
end

-- confirm: quitting is where unsaved work is lost, so Neovim asks rather than
-- refusing with an error the user has no way to answer.
function M.close()
  return run({ cmd = "quit", mods = { confirm = true } })
end

function M.quit_all()
  return run({ cmd = "qall", mods = { confirm = true } })
end

---Resolves a path seen in a window's text against the window's working
---directory, then its buffer's directory.
---@param window integer
---@param path string
function M.resolve_path(window, path)
  if not vim.api.nvim_win_is_valid(window) then
    return
  end
  local candidates = { path }
  if not vim.startswith(path, "/") and not vim.startswith(path, "~") then
    candidates = { vim.fn.getcwd(window) .. "/" .. path }
    local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(window))
    if name ~= "" then
      table.insert(candidates, vim.fs.dirname(name) .. "/" .. path)
    end
  end
  for _, candidate in ipairs(candidates) do
    candidate = vim.fs.normalize(candidate)
    if vim.uv.fs_stat(candidate) then
      return r.success(candidate)
    end
  end
end

---Opens a path in the window it was clicked in, at a line and column if given.
---@param window integer
---@param path string
---@param line integer?
---@param column integer?
function M.open_path(window, path, line, column)
  if vim.api.nvim_win_is_valid(window) then
    vim.api.nvim_set_current_win(window)
  end
  local failure = run({ cmd = "edit", args = { path } })
  if failure or not line then
    return failure
  end
  local last_line = vim.api.nvim_buf_line_count(0)
  vim.api.nvim_win_set_cursor(0, { math.min(line, last_line), math.max((column or 1) - 1, 0) })
end

local reported_document = false

---The file the current window shows, if it is one on disk.
local function current_document()
  if vim.bo.buftype ~= "" then
    return nil
  end
  local name = vim.api.nvim_buf_get_name(0)
  if name == "" then
    return nil
  end
  local path = vim.fs.normalize(vim.fn.fnamemodify(name, ":p"))
  return vim.uv.fs_stat(path) and path or nil
end

local function reload_clipboard_provider()
  if vim.g.loaded_clipboard_provider ~= nil then
    vim.g.loaded_clipboard_provider = nil
    vim.cmd.runtime("autoload/provider/clipboard.vim")
  end
end

---Makes Nimb the clipboard provider, so yanks reach this Mac's pasteboard
---even from a remote server. A provider the user configured is left alone.
---@param channel integer
local function provide_clipboard(channel)
  if vim.g.clipboard ~= nil and not (type(vim.g.clipboard) == "table" and vim.g.clipboard.name == "Nimb") then
    return
  end
  -- Once Nimb is gone, Neovim falls back to its own detection.
  local function request(method, ...)
    local ok, result = pcall(vim.rpcrequest, channel, method, ...)
    if not ok then
      vim.g.clipboard = nil
      reload_clipboard_provider()
      return nil
    end
    return result
  end
  local function copy(lines, regtype)
    request("nimb_clipboard_set", lines, regtype)
  end
  local function paste()
    return request("nimb_clipboard_get") or {}
  end
  vim.g.clipboard = {
    name = "Nimb",
    copy = { ["+"] = copy, ["*"] = copy },
    paste = { ["+"] = paste, ["*"] = paste },
  }
  reload_clipboard_provider()
end

---While Nimb is in the background, where Neovim's messages cannot be seen,
---whatever vim.notify is then also posts them as system notifications.
---@param channel integer
---@param group integer
local function forward_notifications(channel, group)
  local original, forwarding
  vim.api.nvim_create_autocmd("FocusLost", {
    group = group,
    callback = function()
      if forwarding then
        return
      end
      original = vim.notify
      forwarding = function(msg, level, opts)
        level = level or vim.log.levels.INFO
        if level >= vim.log.levels.INFO then
          local title = type(opts) == "table" and opts.title or nil
          pcall(vim.rpcnotify, channel, "nimb_notify", { tostring(msg), level, { title = title } })
        end
        return original(msg, level, opts)
      end
      vim.notify = forwarding
    end,
  })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      -- Left alone if something replaced it meanwhile, such as a notifier
      -- plugin loading late.
      if forwarding and vim.notify == forwarding then
        vim.notify = original
      end
      original, forwarding = nil, nil
    end,
  })
end

---Tells Nimb which file the current window shows, for the title bar icon and
---Open Recent, whenever that changes.
---@param channel integer
function M.attach(channel)
  provide_clipboard(channel)
  reported_document = false
  local function report()
    local document = current_document()
    if document == reported_document then
      return
    end
    reported_document = document
    pcall(vim.rpcnotify, channel, "nimb_document", document or vim.NIL)
  end
  local group = vim.api.nvim_create_augroup("nimb-gui", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "BufFilePost", "BufWritePost", "WinEnter" }, {
    group = group,
    callback = report,
  })
  forward_notifications(channel, group)
  vim.api.nvim_create_user_command("NimbSettings", function(opts)
    pcall(vim.rpcnotify, channel, "nimb_settings", opts.args)
  end, {
    nargs = "?",
    complete = function()
      return { "general", "startup", "advanced" }
    end,
    desc = "Open the Nimb Settings window, at a tab if one is given",
  })
  vim.api.nvim_create_user_command("NimbNewWindow", function()
    pcall(vim.rpcnotify, channel, "nimb_new_window")
  end, { desc = "Open another Nimb window with its own Neovim" })
  -- Options set during startup are defaults the config may replace, so Nimb
  -- waits for this before applying 'guifont' and 'linespace'.
  if vim.v.vim_did_enter == 1 then
    pcall(vim.rpcnotify, channel, "nimb_vim_entered")
  else
    vim.api.nvim_create_autocmd("VimEnter", {
      group = group,
      once = true,
      callback = function()
        pcall(vim.rpcnotify, channel, "nimb_vim_entered")
      end,
    })
  end
  report()
end

return M
