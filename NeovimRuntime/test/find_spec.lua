-- SPDX-License-Identifier: MIT

local M = require("nimb-gui")

local channel = 7

---A find pasteboard for Nimb to answer from.
local function attach()
  local pasteboard = { count = 1, writes = {} }
  function pasteboard.copy(text)
    pasteboard.count = pasteboard.count + 1
    pasteboard.text = text
  end
  vim.rpcrequest = function(_, method, text)
    if method == "nimb_find_set" then
      table.insert(pasteboard.writes, text)
      if text ~= vim.NIL then
        pasteboard.copy(text)
      end
      return pasteboard.count
    elseif method == "nimb_find_get" then
      return { pasteboard.count, pasteboard.text or vim.NIL }
    end
  end
  record_rpc()
  package.loaded["nimb-gui"] = M
  vim.fn.setreg("/", "")
  M.attach(channel)
  if vim.v.vim_did_enter == 0 then
    vim.api.nvim_exec_autocmds("VimEnter", {})
  end
  return pasteboard
end

local function search(pattern)
  feed("/" .. pattern .. "<CR>")
  vim.wait(20)
end

local function next_match(is_backwards)
  M.find.next(is_backwards or false)
  feed("", "x")
  return vim.api.nvim_win_get_cursor(0)
end

describe("find pasteboard", function()
  it("gets the text of a search", function()
    local pasteboard = attach()
    set_lines({ "a foo.bar/baz" })
    for _, case in ipairs({
      { "foo", "foo" },
      { [[\<foo\>\C]], "foo" },
      { [[foo\.bar]], "foo.bar" },
      { [[\Vfoo.bar]], "foo.bar" },
      { [[bar\/baz]], "bar/baz" },
    }) do
      search(case[1])
      eq(case[2], pasteboard.text, case[1])
    end
  end)

  it("keeps its text when a search has no fixed one", function()
    local pasteboard = attach()
    set_lines({ "foo.bar" })
    for _, pattern in ipairs({ "fo*", "^foo", "bar$", "f.o", [[\vfoo]], [[foo\|bar]], "[f]oo", [[\V\.oo]] }) do
      search(pattern)
      eq(nil, pasteboard.text, pattern)
    end
  end)

  it("is left alone by a search given up", function()
    local pasteboard = attach()
    set_lines({ "foo" })
    feed("/foo<Esc>", "xt")
    vim.wait(20)
    eq({}, pasteboard.writes)
  end)

  it("gets a search made without typing one when Nimb loses focus", function()
    local pasteboard = attach()
    set_lines({ "foo bar foo" })
    feed("*")
    vim.api.nvim_exec_autocmds("FocusLost", {})
    vim.api.nvim_exec_autocmds("FocusLost", {})
    eq({ "foo" }, pasteboard.writes)
  end)

  it("gives what another app searched for to Find Next only", function()
    local pasteboard = attach()
    set_lines({ "foo", "a.b\\c", "axb", "foo" })
    search("foo")
    pasteboard.copy("a.b\\c")
    eq("foo", vim.fn.getreg("/"))
    eq({ 2, 0 }, next_match())
    eq({ "foo" }, pasteboard.writes)
  end)

  it("gives way to a newer search in Neovim", function()
    local pasteboard = attach()
    set_lines({ "foo", "bar", "fooo" })
    pasteboard.copy("bar")
    search("fo*")
    eq({ 1, 0 }, next_match())
  end)
end)

describe("Find", function()
  ---The command line after opening the prompt and typing keys, which is then left.
  local function prompt(keys)
    local typed
    vim.keymap.set("c", "<F3>", function()
      typed = vim.fn.getcmdline()
    end)
    M.find.prompt()
    feed(keys .. "<F3><C-c>", "xmt")
    vim.keymap.del("c", "<F3>")
    return typed
  end

  it("starts with what another app searched for, and leaves it at that", function()
    local pasteboard = attach()
    search("foo")
    pasteboard.copy("a.b/c")
    eq([[\Va.b\/c]], prompt(""))
    eq("foo", vim.fn.getreg("/"))
    eq([[\Va.b\/c]], prompt(""))
    eq({ "foo" }, pasteboard.writes)
  end)

  it("starts empty once that is searched for, or something else is", function()
    local pasteboard = attach()
    set_lines({ "foo bar" })
    eq("", prompt(""))
    pasteboard.copy("bar")
    next_match()
    eq("", prompt(""))
    pasteboard.copy("bar")
    search("foo")
    eq("", prompt(""))
  end)

  it("finds the text on Return", function()
    local pasteboard = attach()
    set_lines({ "foo", "axb/c", "a.b/c" })
    pasteboard.copy("a.b/c")
    M.find.prompt()
    feed("<CR>", "xt")
    eq({ 3, 0 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("has its text edited like any other", function()
    local pasteboard = attach()
    pasteboard.copy("foo")
    eq("foobar", prompt("bar"))
    eq("fo", prompt("<BS>"))
    eq("bar", prompt("<C-u>bar"))
  end)
end)

describe("Find Next", function()
  it("goes down the buffer, and Find Previous up, however the search was typed", function()
    attach()
    set_lines({ "foo", "foo", "foo" })
    for _, key in ipairs({ "/", "?" }) do
      feed("2G0" .. key .. "foo<CR>2G0")
      vim.wait(20)
      eq({ 3, 0 }, next_match())
      eq({ 2, 0 }, next_match(true))
    end
  end)

  it("extends a selection", function()
    attach()
    set_lines({ "foo bar foo" })
    vim.fn.setreg("/", "bar")
    feed("0v")
    eq({ 1, 4 }, next_match())
    eq("v", vim.fn.mode())
  end)
end)

describe("Use Selection for Find", function()
  it("takes the selection literally and stays where it is", function()
    local pasteboard = attach()
    set_lines({ "a.b*c", "axbbc", "a.b*c" })
    feed("0v$h")
    M.find.use_selection()
    eq("v", vim.fn.mode())
    eq("a.b*c", pasteboard.text)
    feed("<Esc>0")
    eq({ 3, 0 }, next_match())
  end)

  it("takes the word under the cursor without one", function()
    local pasteboard = attach()
    set_lines({ "foo bar" })
    feed("0")
    M.find.use_selection()
    eq("foo", pasteboard.text)
    set_lines({ "" })
    M.find.use_selection()
    eq("foo", pasteboard.text)
  end)

  it("takes whole lines with the break between them", function()
    local pasteboard = attach()
    set_lines({ "one", "two", "one", "two" })
    feed("ggVj")
    M.find.use_selection()
    eq("one\ntwo", pasteboard.text)
    feed("<Esc>gg")
    eq({ 3, 0 }, next_match())
  end)
end)

describe("a Find shortcut", function()
  it("is the config's when it maps it", function()
    attach()
    set_lines({ "foo", "foo" })
    vim.fn.setreg("/", "foo")
    local inputs = {}
    local original = vim.api.nvim_input
    vim.api.nvim_input = function(keys)
      table.insert(inputs, keys)
    end
    for _, key in ipairs({ "<D-f>", "<D-g>", "<D-S-g>", "<D-e>" }) do
      vim.keymap.set("n", key, function() end)
    end
    M.find.prompt()
    M.find.next(false)
    M.find.next(true)
    M.find.use_selection()
    for _, key in ipairs({ "<D-f>", "<D-g>", "<D-S-g>", "<D-e>" }) do
      vim.keymap.del("n", key)
    end
    vim.api.nvim_input = original
    eq({ "<D-f>", "<D-g>", "<D-G>", "<D-e>" }, inputs)
    eq({ 1, 0 }, vim.api.nvim_win_get_cursor(0))
  end)
end)
