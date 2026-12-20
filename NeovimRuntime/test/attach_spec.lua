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
