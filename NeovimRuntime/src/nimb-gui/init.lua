-- SPDX-License-Identifier: MIT

local r = require("nimb-gui.response")
local selection = require("nimb-gui.selection")

local M = {}

M.find = require("nimb-gui.find")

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

---Columns left of the text: number, sign and fold columns.
---@param window integer
function M.text_offset(window)
  if not vim.api.nvim_win_is_valid(window) then
    return
  end
  return r.success(vim.fn.getwininfo(window)[1].textoff)
end

---What a window is for, by its filetype, or "" when it shows a file.
---@param window integer
function M.window_kind(window)
  if not vim.api.nvim_win_is_valid(window) then
    return
  end
  local buffer = vim.bo[vim.api.nvim_win_get_buf(window)]
  return r.success(buffer.buftype == "" and "" or buffer.filetype)
end

---The menus :menu made for the menu bar.
function M.menus()
  local function described(menu)
    local modes = {}
    for mode, mapping in pairs(menu.mappings or {}) do
      if mapping.enabled == 1 then
        table.insert(modes, mode)
      end
    end
    return {
      name = menu.name,
      keys = menu.actext,
      tip = menu.tooltip,
      items = menu.submenus and vim.tbl_map(described, menu.submenus),
      modes = modes,
    }
  end
  local menus = vim.tbl_filter(function(menu)
    local is_elsewhere = vim.iter({ "PopUp", "ToolBar", "WinBar" }):any(function(prefix)
      return vim.startswith(menu.name, prefix)
    end)
    return menu.hidden == 0 and not is_elsewhere
  end, vim.fn.menu_get(""))
  return r.success(vim.tbl_map(described, menus))
end

local menu_modes = {
  n = "n",
  v = "v",
  V = "v",
  ["\22"] = "v",
  s = "s",
  S = "s",
  ["\19"] = "s",
  i = "i",
  R = "i",
  c = "c",
  t = "tl",
}

---Types what a menu item stands for in the current mode.
---@param path string[]
function M.run_menu(path)
  local menus, item = vim.fn.menu_get(""), nil
  for _, name in ipairs(path) do
    item = vim.iter(menus or {}):find(function(menu)
      return menu.name == name
    end)
    if not item then
      return
    end
    menus = item.submenus
  end
  local mode = vim.api.nvim_get_mode().mode
  local key = vim.startswith(mode, "no") and "o" or menu_modes[mode:sub(1, 1)]
  local mapping = item and item.mappings and item.mappings[key]
  if mapping and mapping.enabled == 1 then
    vim.api.nvim_feedkeys(vim.keycode(mapping.rhs), mapping.noremap == 1 and "n" or "m", false)
  end
end

local visual_modes = selection.modes

---The visual selection, or the current line when nothing is selected.
function M.buf_text_for_copy()
  return r.success(selection.text() or vim.api.nvim_get_current_line() .. "\n")
end

function M.selected_text()
  return r.success(selection.text())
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
---@param cmd string
---@param key string
local function undo_redo(cmd, key)
  local mode = vim.fn.mode()
  if mode == "t" or mode == "c" then
    return
  end
  if mode ~= "n" and not visual_modes[mode] then
    -- Typed, not run here: insert mode would carry on once this call returns.
    vim.api.nvim_feedkeys(escape_key() .. vim.keycode(key), "n", false)
    return
  end
  return run({ cmd = cmd })
end

function M.undo()
  return undo_redo("undo", "u")
end

function M.redo()
  return undo_redo("redo", "<C-r>")
end

---Selects the whole buffer, linewise, whatever mode the user is in.
function M.select_all()
  local mode = vim.fn.mode()
  if mode == "t" or mode == "c" then
    return
  end
  local keys = "ggVG"
  -- From visual mode too: V there keeps the old start of the selection.
  if mode ~= "n" then
    keys = escape_key() .. keys
  end
  -- Typed from insert mode, which would otherwise carry on once this call returns.
  local flags = (mode == "n" or visual_modes[mode]) and "nx" or "n"
  vim.api.nvim_feedkeys(keys, flags, false)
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

---@param target nimb.OpenTarget
local function target_buffer(target)
  if target.stdin then
    return stdin_buffer(target.stdin)
  end
  -- The buffer API rather than :drop and :badd, which take several file
  -- arguments and so split a path on its spaces.
  local buffer = vim.fn.bufadd(target.path)
  vim.bo[buffer].buflisted = true
  return buffer
end

---Shows targets side by side in diff mode, in a tab of their own, as nvim -d
---does in a window.
---@param targets nimb.OpenTarget[]
local function open_diff(targets)
  if #vim.api.nvim_tabpage_list_wins(0) > 1 or not is_blank(vim.api.nvim_get_current_buf()) then
    vim.cmd.tabnew()
  end
  local first = vim.api.nvim_get_current_win()
  local is_horizontal = vim.list_contains(vim.opt.diffopt:get(), "horizontal")
  for index, target in ipairs(targets) do
    local buffer = target_buffer(target)
    if index > 1 then
      vim.cmd.split({ mods = { vertical = not is_horizontal, split = "belowright" } })
    end
    local previous = vim.api.nvim_get_current_buf()
    vim.api.nvim_win_set_buf(0, buffer)
    delete_if_replaced(previous, buffer)
    vim.cmd.diffthis()
    if target.wait then
      release_on_close(buffer, target.wait)
    end
    if target.line then
      set_cursor(vim.api.nvim_get_current_win(), target.line, target.column)
    end
  end
  vim.api.nvim_set_current_win(first)
end

---Opens paths handed over by the system: the first in the current window, the
---rest as buffers, a directory as the working directory. Those the nimb command
---waits on each get a tab.
---@param paths (string|nimb.OpenTarget)[]
local function open_targets(paths)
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
      local buffer = target_buffer(entry)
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

---@param paths (string|nimb.OpenTarget)[]
---@param opts { diff: boolean?, commands: string[]? }? commands as nvim takes them after a +
function M.open_paths(paths, opts)
  opts = opts or {}
  if opts.diff and #paths > 0 then
    open_diff(paths)
  else
    local failure = open_targets(paths)
    if failure then
      return failure
    end
  end
  for _, command in ipairs(opts.commands or {}) do
    local ok, err = pcall(vim.cmd, command == "" and "$" or command)
    if not ok then
      vim.notify(err, vim.log.levels.ERROR)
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

---Types paths at the cursor of the window they are dropped on, or in the command
---line, the way what is there reads them.
---@param window integer?
---@param paths string[]
function M.insert_paths(window, paths)
  local is_command_line = vim.fn.mode() == "c"
  if window and vim.api.nvim_win_is_valid(window) and not is_command_line then
    vim.api.nvim_set_current_win(window)
  end
  local text
  if is_command_line then
    text = table.concat(vim.fn.getcmdtype() == ":" and vim.tbl_map(vim.fn.fnameescape, paths) or paths, " ")
  elseif vim.bo.buftype == "terminal" then
    text = table.concat(
      vim.tbl_map(function(path)
        return path:find("[^%w/._~+=:@,-]") and vim.fn.shellescape(path) or path
      end, paths),
      " "
    ) .. " "
  else
    text = table.concat(paths, "\n")
  end
  vim.api.nvim_paste(text, false, -1)
end

local applied_background

---Sets 'background' to Nimb's appearance, as Neovim itself does to a
---terminal's, unless the config or the user set it.
---@param value "dark"|"light"
function M.set_background(value)
  local current = vim.o.background
  if current == value then
    applied_background = value
    return
  end
  local info = vim.api.nvim_get_option_info2("background", {})
  -- SID_LUA, which sets made here have and those of scripts and :set do not.
  local is_ours = info.last_set_sid == -8 and current == (applied_background or current)
  if info.was_set and not is_ours then
    return
  end
  applied_background = value
  local colorscheme = vim.g.colors_name
  local ok, err = pcall(function()
    vim.o.background = value
    -- Neovim unloads a colorscheme that sets the option back.
    if colorscheme and not vim.g.colors_name then
      vim.o.background = current
      vim.cmd.colorscheme(colorscheme)
    end
  end)
  if not ok then
    vim.notify(err, vim.log.levels.ERROR)
  end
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

---Whether Nimb may draw the command line and messages. noice.nvim draws its
---own, and gives up under a UI that does. So does ui2, once a config enables it.
function M.allows_external_cmdline()
  local lazy = package.loaded["lazy.core.config"]
  local has_noice = package.loaded.noice ~= nil
    or (lazy and lazy.plugins and lazy.plugins["noice.nvim"] ~= nil)
    or #vim.api.nvim_get_runtime_file("lua/noice/init.lua", false) > 0
  local ui2 = package.loaded["vim._core.ui2"]
  local has_ui2 = ui2 ~= nil and vim.tbl_get(ui2, "msg") ~= nil and vim.tbl_get(ui2, "cfg", "enable") == true
  return r.success(not has_noice and not has_ui2)
end

local messages_namespace = vim.api.nvim_create_namespace("nimb-messages")

---The lines of messages, and what to highlight in them.
---@param entries [string, [integer, string, integer][], boolean][]
local function message_lines(entries)
  local lines, highlights = {}, {}
  local ends_line = true
  for _, entry in ipairs(entries) do
    local _, chunks, appends = unpack(entry)
    if not appends or #lines == 0 then
      if not ends_line or #lines == 0 then
        table.insert(lines, "")
      end
      ends_line = false
    end
    for _, chunk in ipairs(chunks) do
      local _, text, highlight = unpack(chunk)
      local start = { #lines - 1, #lines[#lines] }
      for index, line in ipairs(vim.split((text:gsub("\r\n", "\n")), "\n", { plain = true })) do
        if index > 1 then
          table.insert(lines, "")
        end
        lines[#lines] = lines[#lines] .. line
      end
      if text ~= "" then
        ends_line = vim.endswith(text, "\n")
      end
      if highlight and highlight > 0 then
        table.insert(highlights, { start = start, finish = { #lines - 1, #lines[#lines] }, group = highlight })
      end
    end
  end
  if ends_line and #lines > 1 then
    table.remove(lines)
  end
  return lines, highlights
end

---Lists messages in a window below the others, where they can be searched and
---copied from.
---@param entries [string, [integer, string, integer][], boolean][] as msg_history_show has them
---@param is_last_command boolean shown from the start, unlike the history
function M.show_messages(entries, is_last_command)
  if #entries == 0 or vim.fn.getcmdwintype() ~= "" then
    return
  end
  local lines, highlights = message_lines(entries)

  local buffer = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  for _, highlight in ipairs(highlights) do
    vim.api.nvim_buf_set_extmark(buffer, messages_namespace, highlight.start[1], highlight.start[2], {
      end_row = highlight.finish[1],
      end_col = highlight.finish[2],
      hl_group = highlight.group,
      strict = false,
    })
  end
  vim.b[buffer].nimb_messages = true
  vim.bo[buffer].bufhidden = "wipe"
  vim.bo[buffer].modifiable = false
  vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = buffer, nowait = true, desc = "Close messages" })

  local window = vim.iter(vim.api.nvim_tabpage_list_wins(0)):find(function(candidate)
    return vim.b[vim.api.nvim_win_get_buf(candidate)].nimb_messages
  end)
  vim.cmd.stopinsert()
  if window then
    vim.api.nvim_win_set_buf(window, buffer)
    vim.api.nvim_set_current_win(window)
  else
    window = vim.api.nvim_open_win(buffer, true, { split = "below", win = -1 })
  end
  for option, value in pairs({
    cursorline = false,
    foldcolumn = "0",
    list = false,
    number = false,
    relativenumber = false,
    signcolumn = "no",
    spell = false,
    winfixheight = true,
    wrap = true,
  }) do
    vim.wo[window][0][option] = value
  end
  local height = vim.api.nvim_win_text_height(window, { max_height = vim.o.lines }).all
  vim.api.nvim_win_set_height(window, math.max(1, math.min(height, math.floor(vim.o.lines / 2))))
  vim.api.nvim_win_set_cursor(window, { is_last_command and 1 or #lines, 0 })
  -- Last, for a FileType autocommand to have the final say.
  vim.bo[buffer].filetype = "pager"
end

---Where completion plugins look for a command line outside the last row.
---@param row integer? 1-based; nothing once Neovim draws it again
---@param column integer?
function M.set_cmdline_position(row, column)
  vim.g.ui_cmdline_pos = row and { row, column } or nil
end

---Help tags holding every word of a query, the best first.
---@param query string
---@param limit integer
function M.help_tags(query, limit)
  local words = vim.split(query, "%s+", { trimempty = true })
  table.sort(words, function(a, b)
    return #a > #b
  end)
  local ok, tags = pcall(vim.fn.getcompletion, words[1] or "", "help")
  if not words[1] or not ok then
    return r.success({})
  end
  return r.success(vim
    .iter(tags)
    :filter(function(tag)
      return vim.iter(words):all(function(word)
        return tag:lower():find(word:lower(), 1, true) ~= nil
      end)
    end)
    :take(limit)
    :totable())
end

---@param tag string
function M.help(tag)
  return run({ cmd = "help", args = { tag } })
end

---Lists the servers running here, and hosts to reach over ssh, to pick one from.
function M.connect()
  return run({ cmd = "connect" })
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
---@param window integer? the current one by default
function M.close(window)
  if window then
    if not vim.api.nvim_win_is_valid(window) then
      return
    end
    vim.api.nvim_set_current_win(window)
  end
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

---A buffer's name the way tabline_update has it.
---@param buffer integer
local function tabline_name(buffer)
  local name = vim.fn.bufname(buffer)
  if name ~= "" then
    return vim.fn.fnamemodify(name, ":~")
  end
  local buftype = vim.bo[buffer].buftype
  if buftype == "quickfix" then
    return "[Quickfix List]"
  elseif buftype == "prompt" then
    return "[Prompt]"
  end
  return (buftype == "" or buftype == "help") and "[No Name]" or "[Scratch]"
end

---What tabline_update carries: the current tab page, all of them, the current
---buffer and the listed ones.
local function tabline_lists()
  local tabpages, buffers = {}, {}
  for _, tabpage in ipairs(vim.api.nvim_list_tabpages()) do
    local buffer = vim.api.nvim_win_get_buf(vim.api.nvim_tabpage_get_win(tabpage))
    table.insert(tabpages, { tabpage, tabline_name(buffer) })
  end
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buffer].buflisted then
      table.insert(buffers, { buffer, tabline_name(buffer) })
    end
  end
  return { vim.api.nvim_get_current_tabpage(), tabpages, vim.api.nvim_get_current_buf(), buffers }
end

---Keeps the title bar's tabs and buffers current. Neovim sends them only when it
---redraws the tabline, which a buffer added in the background does not cause, and
---not at all while it draws a 'tabline' from the config, so then they go from here.
---@param channel integer
---@param group integer
local function follow_tabline(channel, group)
  local is_custom, reported = false, nil
  local is_pending, needs_redraw = false, false

  local function update()
    is_pending = false
    local is_attached = vim.iter(vim.api.nvim_list_uis()):any(function(ui)
      return ui.chan == channel
    end)
    if not is_attached then
      return
    end
    if is_custom ~= (vim.o.tabline ~= "") then
      is_custom = not is_custom
      reported = nil
      pcall(vim.rpcnotify, channel, "nimb_custom_tabline", is_custom)
    end
    if is_custom then
      local lists = tabline_lists()
      if not vim.deep_equal(lists, reported) then
        reported = lists
        pcall(vim.rpcnotify, channel, "nimb_tabline", unpack(lists))
      end
    elseif needs_redraw then
      pcall(vim.cmd.redrawtabline)
    end
    needs_redraw = false
  end

  local function schedule()
    if not is_pending then
      is_pending = true
      vim.schedule(update)
    end
  end
  local function buffer_list_changed()
    needs_redraw = true
    schedule()
  end

  vim.api.nvim_create_autocmd({ "BufAdd", "BufDelete", "BufWipeout", "BufFilePost" }, {
    group = group,
    callback = buffer_list_changed,
  })
  vim.api.nvim_create_autocmd("OptionSet", { group = group, pattern = "buflisted", callback = buffer_list_changed })
  -- BufEnter also catches a plugin loaded by an autocommand, whose 'tabline'
  -- sets off no OptionSet.
  vim.api.nvim_create_autocmd({ "UIEnter", "BufEnter", "WinEnter", "TabEnter", "TabClosed" }, {
    group = group,
    callback = schedule,
  })
  vim.api.nvim_create_autocmd("OptionSet", { group = group, pattern = "tabline", callback = schedule })
end

---Passes on the progress of tasks, which Nimb shows below the title bar.
---@param channel integer
---@param group integer
local function forward_progress(channel, group)
  -- A server older than the bundled one may lack the event.
  if vim.fn.exists("##Progress") == 0 then
    return
  end
  vim.api.nvim_create_autocmd("Progress", {
    group = group,
    callback = function(event)
      local data = event.data
      local is_running = data.status == "running"
      pcall(vim.rpcnotify, channel, "nimb_progress", tostring(data.id), is_running, data.percent or vim.NIL)
    end,
  })
end

---Tells Nimb whether a buffer has unsaved changes, for the dot in the close
---button, whenever that changes.
---@param channel integer
---@param group integer
local function follow_modified(channel, group)
  local reported, is_pending = false, false
  local function report()
    is_pending = false
    local is_modified = vim.iter(vim.api.nvim_list_bufs()):any(function(buffer)
      return vim.bo[buffer].modified and vim.list_contains({ "", "acwrite" }, vim.bo[buffer].buftype)
    end)
    if is_modified ~= reported then
      reported = is_modified
      pcall(vim.rpcnotify, channel, "nimb_modified", is_modified)
    end
  end
  local function schedule()
    if not is_pending then
      is_pending = true
      vim.schedule(report)
    end
  end
  vim.api.nvim_create_autocmd("OptionSet", { group = group, pattern = { "modified", "buftype" }, callback = schedule })
  vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, { group = group, callback = schedule })
  schedule()
end

---The float an image is in: the topmost one it fits in.
---@param opts vim.ui.img.Opts
---@return integer?
local function image_window(opts)
  local row, column = (tonumber(opts.row) or 1) - 1, (tonumber(opts.col) or 1) - 1
  local found, zindex
  for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local config = vim.api.nvim_win_get_config(window)
    if config.relative ~= "" and not config.hide and (not zindex or config.zindex >= zindex) then
      local top, left = unpack(vim.api.nvim_win_get_position(window))
      local border = (config.border or "none") == "none" and 0 or 2
      if
        row >= top
        and column >= left
        and row + (tonumber(opts.height) or 1) <= top + config.height + border
        and column + (tonumber(opts.width) or 1) <= left + config.width + border
      then
        found, zindex = window, config.zindex
      end
    end
  end
  return found
end

---Has vim.ui.img show its images in Nimb. By itself it writes them to a terminal,
---which one attached to the same server still gets.
---@param channel integer
local function show_images(channel)
  -- A server older than the bundled one may lack it.
  local ok, backend = pcall(require, "vim.ui.img._kitty")
  if not ok then
    return
  end
  local terminal = backend.terminal or backend
  -- Settled as an image is first shown: a float opened over it later covers it.
  local windows = {}

  local function place(image, opts, data)
    local function cells(value)
      return type(value) == "number" and math.floor(value) or vim.NIL
    end
    pcall(
      vim.rpcnotify,
      channel,
      "nimb_image",
      image,
      cells(opts.row),
      cells(opts.col),
      cells(opts.width),
      cells(opts.height),
      cells(opts.zindex),
      windows[image] or vim.NIL,
      data and vim.base64.encode(data) or vim.NIL
    )
  end

  package.loaded["vim.ui.img._kitty"] = setmetatable({
    terminal = terminal,
    set = function(data, opts)
      local image, placement = terminal.set(data, opts)
      windows[image] = image_window(opts)
      place(image, opts, data)
      return image, placement
    end,
    update = function(image, placement, opts)
      terminal.update(image, placement, opts)
      place(image, opts)
    end,
    delete = function(image)
      terminal.delete(image)
      if image == math.huge then
        windows = {}
      else
        windows[image] = nil
      end
      pcall(vim.rpcnotify, channel, "nimb_image_removed", image == math.huge and vim.NIL or image)
    end,
    supported = function(opts)
      local asked = opts and opts.chan or channel
      local is_shown = asked == channel
        and vim.iter(vim.api.nvim_list_uis()):any(function(ui)
          return ui.chan == channel
        end)
      if is_shown then
        return true
      end
      return terminal.supported(opts)
    end,
  }, { __index = terminal })
end

---Has Nimb draw the cursors of a multicursor session, in the shape of the main
---one. By itself Neovim highlights their cells, as it still does with a terminal
---attached to the same server.
---@param channel integer
---@param group integer
local function show_multicursors(channel, group)
  -- A server older than the bundled one may lack them.
  local ok, mcursor = pcall(require, "vim._core.mcursor")
  if not ok or not mcursor.tty_cursors then
    return
  end
  local namespace = vim.api.nvim_create_namespace("nvim.multicursor")
  -- Where their selections end, in Visual mode.
  local visual_namespace = vim.api.nvim_create_namespace("nvim.multicursor.cursor")
  local is_shown, was_attached = false, false
  local reported = { vim.NIL, vim.NIL, {} }

  local function add_cursors(window, cursors)
    local buffer = vim.api.nvim_win_get_buf(window)
    local function has_marks(marks)
      return #vim.api.nvim_buf_get_extmarks(buffer, marks, 0, -1, { limit = 1 }) > 0
    end
    if not has_marks(namespace) then
      return
    end
    local marks = has_marks(visual_namespace) and visual_namespace or namespace
    local first, last = vim.fn.line("w0", window) - 1, vim.fn.line("w$", window) - 1
    local top, left = unpack(vim.fn.win_screenpos(window))
    local line_count = vim.api.nvim_buf_line_count(buffer)
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buffer, marks, { first, 0 }, { last, -1 }, {})) do
      if mark[2] < line_count then
        local position = vim.fn.screenpos(window, mark[2] + 1, mark[3] + 1)
        if position.row > 0 and position.col > 0 then
          table.insert(cursors, { window, position.row - top, position.col - left })
        end
      end
    end
  end

  local function report()
    local cursors = {}
    if is_shown then
      for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        add_cursors(window, cursors)
      end
    end
    local foreground, background
    if #cursors > 0 then
      local highlight = vim.api.nvim_get_hl(0, { name = "MCursor", link = false })
      foreground, background = highlight.fg, highlight.bg
      if highlight.reverse then
        foreground, background = background, foreground
      end
    end
    local current = { foreground or vim.NIL, background or vim.NIL, cursors }
    if not vim.deep_equal(current, reported) then
      reported = current
      pcall(vim.rpcnotify, channel, "nimb_cursors", unpack(current))
    end
  end

  local function update()
    local is_attached, has_terminal = false, false
    for _, ui in ipairs(vim.api.nvim_list_uis()) do
      is_attached = is_attached or ui.chan == channel
      has_terminal = has_terminal or ui.stdout_tty
    end
    is_shown = is_attached and not has_terminal
    if is_attached or was_attached then
      mcursor.tty_cursors(is_shown)
    end
    was_attached = is_attached
  end

  vim.api.nvim_set_decoration_provider(vim.api.nvim_create_namespace("nimb-multicursors"), { on_end = report })
  vim.api.nvim_create_autocmd({ "UIEnter", "UILeave" }, { group = group, callback = vim.schedule_wrap(update) })
  update()
end

---Tells Nimb while :lmap mappings apply to what is typed, for the colour
---'guicursor' can give the cursor then.
---@param channel integer
---@param group integer
local function follow_language_mapping(channel, group)
  local reported = false
  local function report()
    local mode = vim.fn.mode()
    local setting = 0
    if mode == "i" or mode == "R" then
      setting = vim.bo.iminsert
    elseif mode == "c" and vim.list_contains({ "/", "?", "@" }, vim.fn.getcmdtype()) then
      setting = vim.bo.imsearch == -1 and vim.bo.iminsert or vim.bo.imsearch
    end
    local is_on = setting == 1
    if is_on ~= reported then
      reported = is_on
      pcall(vim.rpcnotify, channel, "nimb_language_mapping", is_on)
    end
  end
  -- CTRL-^ turns them on and off without an OptionSet.
  vim.api.nvim_create_autocmd({ "ModeChanged", "SafeState" }, { group = group, callback = report })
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
  follow_tabline(channel, group)
  forward_progress(channel, group)
  follow_modified(channel, group)
  show_images(channel)
  show_multicursors(channel, group)
  follow_language_mapping(channel, group)
  M.find.attach(channel, group)
  vim.api.nvim_create_user_command("NimbSettings", function(opts)
    pcall(vim.rpcnotify, channel, "nimb_settings", opts.args)
  end, {
    nargs = "?",
    complete = function()
      return { "general", "appearance", "startup", "advanced" }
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
