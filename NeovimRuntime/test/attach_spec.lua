-- SPDX-License-Identifier: MIT

local M = require("nimb-gui")

local channel = 7

---The calls made with one method, without the channel and method.
local function calls_to(calls, method)
  local found = {}
  for _, call in ipairs(calls) do
    if call[1] == channel and call[2] == method then
      table.insert(found, { unpack(call, 3) })
    end
  end
  return found
end

describe("attach", function()
  it("reports the document the current window shows", function()
    local calls = record_rpc()
    M.attach(channel)
    eq({ { vim.NIL } }, calls_to(calls, "nimb_document"))

    local path = write_file(vim.fn.getcwd() .. "/a.txt", { "a" })
    vim.cmd.edit(path)
    vim.cmd.edit(path)
    eq({ { vim.NIL }, { path } }, calls_to(calls, "nimb_document"))

    vim.cmd.edit("not-on-disk.txt")
    eq({ { vim.NIL }, { path }, { vim.NIL } }, calls_to(calls, "nimb_document"))
  end)

  it("says once when Neovim has started", function()
    local calls = record_rpc()
    M.attach(channel)
    if vim.v.vim_did_enter == 0 then
      vim.api.nvim_exec_autocmds("VimEnter", {})
      vim.api.nvim_exec_autocmds("VimEnter", {})
    end
    eq(1, #calls_to(calls, "nimb_vim_entered"))
  end)

  it("adds commands that reach Nimb", function()
    local calls = record_rpc()
    M.attach(channel)
    vim.cmd("NimbSettings advanced")
    vim.cmd("NimbSettings")
    vim.cmd("NimbNewWindow")
    eq({ { "advanced" }, { "" } }, calls_to(calls, "nimb_settings"))
    eq(1, #calls_to(calls, "nimb_new_window"))
  end)
end)

describe("progress", function()
  it("is passed on as it is reported", function()
    local calls = record_rpc()
    M.attach(channel)
    local function report(id, status, percent)
      local opts = { id = id, kind = "progress", source = "test", title = "Test", status = status, percent = percent }
      return vim.api.nvim_echo({ { "Working" } }, false, opts)
    end
    local id = report(nil, "running", 30)
    report(id, "running")
    report(id, "success", 100)
    eq({
      { tostring(id), true, 30 },
      { tostring(id), true, vim.NIL },
      { tostring(id), false, 100 },
    }, calls_to(calls, "nimb_progress"))
  end)
end)

describe("images", function()
  it("reach Nimb as vim.ui.img shows, moves and removes them", function()
    local calls = record_rpc()
    M.attach(channel)
    local id = vim.ui.img.set("\137PNG\0", { row = 2, col = 3, width = 4.5 })
    vim.ui.img.set(id, { height = 6, zindex = 7 })
    vim.ui.img.del(id)
    vim.ui.img.set("other")
    vim.ui.img.del(math.huge)

    local placed = calls_to(calls, "nimb_image")
    local image = placed[1][1]
    eq({ image, 2, 3, 4, vim.NIL, vim.NIL, vim.NIL, vim.base64.encode("\137PNG\0") }, placed[1])
    eq({ image, 2, 3, 4, 6, 7, vim.NIL, vim.NIL }, placed[2])
    eq({ { image }, { vim.NIL } }, calls_to(calls, "nimb_image_removed"))
  end)

  it("belong to the float they were first shown in", function()
    local calls = record_rpc()
    M.attach(channel)
    local function open(row, zindex)
      return vim.api.nvim_open_win(0, false, {
        relative = "editor",
        row = row,
        col = 2,
        width = 10,
        height = 5,
        border = "single",
        zindex = zindex,
      })
    end
    local float = open(1, 50)
    local id = vim.ui.img.set("a", { row = 3, col = 4, width = 10, height = 5 })
    vim.ui.img.set("b", { row = 3, col = 4, width = 12, height = 5 })
    vim.ui.img.set("c", { row = 1, col = 4 })
    open(1, 60)
    vim.ui.img.set(id, { row = 4 })
    vim.ui.img.del(math.huge)

    local windows = vim.tbl_map(function(call)
      return call[7]
    end, calls_to(calls, "nimb_image"))
    eq({ float, vim.NIL, vim.NIL, float }, windows)
  end)

  it("are supported while Nimb is attached", function()
    record_rpc()
    M.attach(channel)
    vim.api.nvim_list_uis = function()
      return { { chan = channel } }
    end
    eq(true, vim.ui.img._supported())
    eq(false, (vim.ui.img._supported({ chan = channel + 1 })))
  end)
end)

describe("unsaved changes", function()
  local function reported(calls, count)
    vim.wait(1000, function()
      return #calls_to(calls, "nimb_modified") >= count
    end, 5)
    vim.wait(20)
    return calls_to(calls, "nimb_modified")
  end

  it("are reported once they start and end", function()
    local calls = record_rpc()
    M.attach(channel)
    eq({}, reported(calls, 0))
    feed("ihello<Esc>")
    eq({ { true } }, reported(calls, 1))
    feed("u")
    eq({ { true }, { false } }, reported(calls, 2))
  end)

  it("last while any buffer has some", function()
    local calls = record_rpc()
    M.attach(channel)
    vim.o.hidden = true
    set_lines({ "a" })
    vim.cmd.enew()
    set_lines({ "b" })
    eq({ { true } }, reported(calls, 1))
    vim.cmd("bwipeout!")
    eq({ { true } }, reported(calls, 1))
    vim.cmd("write " .. temp_dir() .. "/a.txt")
    eq({ { true }, { false } }, reported(calls, 2))
  end)

  it("are not those of a buffer no file is behind", function()
    local calls = record_rpc()
    M.attach(channel)
    vim.bo.buftype = "nofile"
    set_lines({ "a" })
    eq({}, reported(calls, 0))
  end)
end)

describe("command line", function()
  it("is left to noice.nvim when that is installed", function()
    eq({ success = true }, M.allows_external_cmdline())

    package.loaded["lazy.core.config"] = { plugins = { ["noice.nvim"] = {} } }
    eq(nil, M.allows_external_cmdline())
    package.loaded["lazy.core.config"] = nil

    package.loaded.noice = {}
    eq(nil, M.allows_external_cmdline())
    package.loaded.noice = nil
  end)

  it("is left to ui2 once that is enabled", function()
    package.loaded["vim._core.ui2"] = { cfg = { enable = true } }
    eq({ success = true }, M.allows_external_cmdline())
    package.loaded["vim._core.ui2"] = { cfg = { enable = true }, msg = {} }
    eq(nil, M.allows_external_cmdline())
    package.loaded["vim._core.ui2"] = nil
  end)

  it("tells completion plugins where it is", function()
    M.set_cmdline_position(7, 12)
    eq({ 7, 12 }, vim.g.ui_cmdline_pos)
    M.set_cmdline_position()
    eq(nil, vim.g.ui_cmdline_pos)
  end)
end)

describe("tabline", function()
  local function attach()
    vim.api.nvim_list_uis = function()
      return { { chan = channel } }
    end
    local calls = record_rpc()
    M.attach(channel)
    return calls
  end

  local function wait_for(calls, method, count)
    vim.wait(1000, function()
      return #calls_to(calls, method) >= count
    end, 5)
    return calls_to(calls, method)
  end

  it("is left to Nimb unless the config draws one", function()
    local calls = attach()
    vim.api.nvim_exec_autocmds("UIEnter", {})
    vim.wait(20)
    eq({}, calls_to(calls, "nimb_custom_tabline"))
    eq({}, calls_to(calls, "nimb_tabline"))
  end)

  it("is the config's for as long as 'tabline' is set", function()
    local calls = attach()
    vim.o.tabline = "mine"
    eq({ { true } }, wait_for(calls, "nimb_custom_tabline", 1))
    vim.o.tabline = ""
    eq({ { true }, { false } }, wait_for(calls, "nimb_custom_tabline", 2))
  end)

  it("lists tabs and buffers while the config draws it", function()
    local calls = attach()
    vim.cmd.file("first.txt")
    local first, tabpage = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_tabpage()
    vim.o.tabline = "mine"
    local first_item = { first, "first.txt" }
    eq({ { tabpage, { { tabpage, "first.txt" } }, first, { first_item } } }, wait_for(calls, "nimb_tabline", 1))

    vim.cmd.tabnew("second.txt")
    local second, new_tabpage = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_tabpage()
    eq({
      new_tabpage,
      { { tabpage, "first.txt" }, { new_tabpage, "second.txt" } },
      second,
      { first_item, { second, "second.txt" } },
    }, wait_for(calls, "nimb_tabline", 2)[2])
  end)

  it("names buffers without a file the way Neovim does", function()
    local calls = attach()
    vim.o.tabline = "mine"
    for index, case in ipairs({
      { "enew", "[No Name]" },
      { "copen", "[Quickfix List]" },
      { "new | setlocal buftype=prompt", "[Prompt]" },
      { "new | setlocal buftype=nofile", "[Scratch]" },
    }) do
      vim.cmd(case[1])
      vim.api.nvim_exec_autocmds("BufEnter", {})
      local reported = wait_for(calls, "nimb_tabline", index)
      eq(case[2], reported[#reported][2][1][2])
    end
  end)
end)

describe("clipboard", function()
  it("goes through Nimb", function()
    local requests = {}
    vim.rpcrequest = function(...)
      table.insert(requests, { ... })
      return { { "pasted" }, "v" }
    end
    record_rpc()
    M.attach(channel)
    eq("Nimb", vim.g.clipboard.name)
    vim.g.clipboard.copy["+"]({ "copied" }, "v")
    eq({ { "pasted" }, "v" }, vim.g.clipboard.paste["+"]())
    eq({ { channel, "nimb_clipboard_set", { "copied" }, "v" }, { channel, "nimb_clipboard_get" } }, requests)
  end)

  it("falls back to Neovim's own once Nimb is gone", function()
    vim.rpcrequest = function()
      error("channel closed")
    end
    record_rpc()
    M.attach(channel)
    eq({}, vim.g.clipboard.paste["+"]())
    eq(nil, vim.g.clipboard)
  end)

  it("leaves the user's own provider alone", function()
    vim.g.clipboard = { name = "mine", copy = {}, paste = {} }
    record_rpc()
    M.attach(channel)
    eq("mine", vim.g.clipboard.name)
  end)
end)

describe("notifications", function()
  it("are forwarded only while Nimb is in the background", function()
    local calls = record_rpc()
    vim.notify = function() end
    local original = vim.notify
    M.attach(channel)

    vim.notify("before")
    vim.api.nvim_exec_autocmds("FocusLost", {})
    vim.notify("shown", vim.log.levels.WARN, { title = "Title" })
    vim.notify("quiet", vim.log.levels.DEBUG)
    vim.api.nvim_exec_autocmds("FocusGained", {})
    vim.notify("after")

    eq({ { { "shown", vim.log.levels.WARN, { title = "Title" } } } }, calls_to(calls, "nimb_notify"))
    eq(original, vim.notify)
  end)

  it("leave a notifier installed meanwhile in place", function()
    record_rpc()
    M.attach(channel)
    vim.api.nvim_exec_autocmds("FocusLost", {})
    local replacement = function() end
    vim.notify = replacement
    vim.api.nvim_exec_autocmds("FocusGained", {})
    eq(replacement, vim.notify)
  end)
end)
