-- SPDX-License-Identifier: MIT

-- The Find menu, and the find pasteboard it shares with other apps.

local selection = require("nimb-gui.selection")

local M = {}

local nimb_channel
---The search pattern the find pasteboard was last in step with.
local shared_pattern
---The pasteboard's change count at that time. Another one means another app wrote to it.
local change_count

---What a pattern finds, unless that varies.
---@param pattern string
local function text_of(pattern)
  local is_very_nomagic = false
  local text = {}
  local index = 1
  while index <= #pattern do
    local char = pattern:sub(index, index)
    if char == "\\" then
      index = index + 1
      char = pattern:sub(index, index)
      if char == "V" or char == "m" then
        is_very_nomagic = char == "V"
      elseif char == "n" or char == "t" then
        table.insert(text, char == "n" and "\n" or "\t")
      elseif char == "\\" or char == "/" or (not is_very_nomagic and char:find("^[].*[~^$]$")) then
        table.insert(text, char)
      elseif not char:find("^[<>cC]$") then
        return
      end
    elseif
      not is_very_nomagic
      and (char:find("^[.*[~]$") or (char == "^" and index == 1) or (char == "$" and index == #pattern))
    then
      return
    else
      table.insert(text, char)
    end
    index = index + 1
  end
  return table.concat(text)
end

---@param text string
local function search_for(text)
  vim.fn.setreg("/", "\\V" .. vim.fn.escape(text, "\\"):gsub("\n", "\\n"))
end

local function request(method, ...)
  local ok, result = pcall(vim.rpcrequest, nimb_channel, method, ...)
  return ok and result or nil
end

---Hands a new search pattern to other apps. One that finds no fixed text only
---becomes newer than what the pasteboard has.
local function share_pattern()
  local pattern = vim.fn.getreg("/")
  if pattern ~= shared_pattern then
    shared_pattern = pattern
    change_count = request("nimb_find_set", text_of(pattern) or vim.NIL)
  end
end

---Takes over what another app searched for since.
local function take_shared_text()
  share_pattern()
  local count, text = unpack(request("nimb_find_get") or {})
  if not count or count == change_count then
    return
  end
  change_count = count
  if type(text) == "string" and text ~= "" and text ~= text_of(shared_pattern) then
    search_for(text)
    shared_pattern = vim.fn.getreg("/")
  end
end

---A shortcut the config maps is the config's, though the menu gets it first.
---@param key string
local function run_mapping(key)
  local mode = vim.fn.mode()
  local mapping = vim.fn.maparg(key, selection.modes[mode] and "x" or mode, false, true)
  if vim.tbl_isempty(mapping) then
    return false
  end
  vim.api.nvim_input(key)
  return true
end

---Types a normal mode command from any mode but the command line.
---@param keys string
local function type_command(keys)
  local mode = vim.fn.mode()
  local prefix = ""
  if mode == "t" then
    prefix = "<C-\\><C-n>"
  elseif mode == "i" or mode == "R" then
    prefix = "<C-o>"
  elseif mode ~= "n" and not selection.modes[mode] then
    prefix = "<Esc>"
  end
  vim.api.nvim_feedkeys(vim.keycode(prefix .. keys), "nt", false)
end

function M.prompt()
  if not run_mapping("<D-f>") and vim.fn.mode() ~= "c" then
    type_command("/")
  end
end

---Goes on down or up the buffer, whichever way the search was typed.
---@param is_backwards boolean
function M.next(is_backwards)
  if run_mapping(is_backwards and "<D-G>" or "<D-g>") then
    return
  end
  if vim.fn.mode() == "c" then
    if vim.list_contains({ "/", "?" }, vim.fn.getcmdtype()) then
      vim.api.nvim_feedkeys(vim.keycode(is_backwards and "<C-t>" or "<C-g>"), "nt", false)
    end
    return
  end
  take_shared_text()
  local is_same_way = (vim.v.searchforward == 1) ~= is_backwards
  type_command(is_same_way and "n" or "N")
end

---Searches for the selection, or the word under the cursor, without moving.
function M.use_selection()
  if run_mapping("<D-e>") then
    return
  end
  local text = (selection.text() or vim.fn.expand("<cword>")):gsub("\n$", "")
  if text ~= "" then
    search_for(text)
    vim.v.hlsearch = 1
    share_pattern()
  end
end

---@param channel integer
---@param group integer
function M.attach(channel, group)
  nimb_channel = channel

  -- What shada brings back is older than what other apps searched for.
  local function skip_restored_pattern()
    shared_pattern = vim.fn.getreg("/")
  end
  if vim.v.vim_did_enter == 1 then
    skip_restored_pattern()
  else
    vim.api.nvim_create_autocmd("VimEnter", { group = group, once = true, callback = skip_restored_pattern })
  end

  vim.api.nvim_create_autocmd("CmdlineLeave", {
    group = group,
    pattern = { "/", "\\?" },
    callback = function()
      if not vim.v.event.abort then
        -- The pattern changes only after the event.
        vim.schedule(share_pattern)
      end
    end,
  })
  -- Catches the searches that need no command line, such as *.
  vim.api.nvim_create_autocmd("FocusLost", { group = group, callback = share_pattern })
end

return M
