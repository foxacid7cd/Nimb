-- SPDX-License-Identifier: MIT

local M = require("nimb-gui")

local function file(name, content)
  return write_file(vim.fn.getcwd() .. "/" .. name, content or { name })
end

local function name(buffer)
  return vim.api.nvim_buf_get_name(buffer or 0)
end

local function listed_names()
  local names = {}
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.bo[buffer].buflisted then
      table.insert(names, vim.fs.basename(name(buffer)))
    end
  end
  return names
end

describe("open_paths", function()
  it("shows the first path in place of the blank buffer", function()
    local blank = vim.api.nvim_get_current_buf()
    local path = file("a.txt")
    M.open_paths({ path })
    eq(path, name())
    eq({ "a.txt" }, lines())
    eq(false, vim.api.nvim_buf_is_valid(blank))
  end)

  it("lists the other paths without showing them", function()
    local paths = { file("a.txt"), file("b.txt"), file("c.txt") }
    M.open_paths(paths)
    eq(paths[1], name())
    eq({ "a.txt", "b.txt", "c.txt" }, listed_names())
    eq(1, #vim.api.nvim_list_wins())
  end)

  it("keeps a buffer that is not blank", function()
    set_lines({ "work" })
    local previous = vim.api.nvim_get_current_buf()
    M.open_paths({ file("a.txt") })
    eq(true, vim.api.nvim_buf_is_valid(previous))
  end)

  it("goes to a window already showing the path", function()
    local path = file("a.txt")
    vim.cmd.edit(path)
    local window = vim.api.nvim_get_current_win()
    vim.cmd.vnew()
    M.open_paths({ path })
    eq(window, vim.api.nvim_get_current_win())
  end)

  it("takes a path with spaces as one file", function()
    local path = file("a b c.txt")
    M.open_paths({ path })
    eq(path, name())
    eq({ "a b c.txt" }, listed_names())
  end)

  it("puts the cursor on a line and character column", function()
    M.open_paths({ { path = file("a.txt", { "first", "aéb" }), line = 2, column = 3 } })
    eq({ 2, 3 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("clamps the cursor to the text", function()
    M.open_paths({ { path = file("a.txt", { "first", "last" }), line = 99, column = 99 } })
    eq({ 2, 3 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("makes a directory the working directory", function()
    local directory = temp_dir()
    M.open_paths({ directory })
    eq(directory, vim.fn.getcwd())
  end)

  it("reads stdin into an unnamed buffer", function()
    local path = file("stdin", { "#!/bin/sh", "echo hi" })
    M.open_paths({ { stdin = path } })
    eq("", name())
    eq({ "#!/bin/sh", "echo hi" }, lines())
    eq(false, vim.bo.modified)
    eq("sh", vim.bo.filetype)
    eq(0, vim.fn.filereadable(path))
  end)

  it("gives a waited-on path a tab and releases the marker when it closes", function()
    set_lines({ "work" })
    local path = file("a.txt")
    local marker = vim.fn.getcwd() .. "/marker"
    M.open_paths({ { path = path, wait = marker } })
    eq(2, vim.fn.tabpagenr("$"))
    eq(path, name())
    eq({ tostring(vim.fn.getpid()) }, vim.fn.readfile(marker))
    vim.cmd.tabclose()
    eq(0, vim.fn.filereadable(marker))
  end)

  it("shows a waited-on path in place of the blank buffer", function()
    local marker = vim.fn.getcwd() .. "/marker"
    M.open_paths({ { path = file("a.txt"), wait = marker } })
    eq(1, vim.fn.tabpagenr("$"))
    vim.cmd.bdelete()
    eq(0, vim.fn.filereadable(marker))
  end)
end)

describe("open_paths with options", function()
  local function shown()
    return vim.tbl_map(function(window)
      return { vim.fs.basename(name(vim.api.nvim_win_get_buf(window))), vim.wo[window].diff }
    end, vim.api.nvim_tabpage_list_wins(0))
  end

  it("shows a diff in place of the blank buffer", function()
    M.open_paths({ { path = file("a.txt") }, { path = file("b.txt") } }, { diff = true })
    eq({ { "a.txt", true }, { "b.txt", true } }, shown())
    eq("a.txt", vim.fs.basename(name()))
    eq({ "row", 2 }, { vim.fn.winlayout()[1], #vim.fn.winlayout()[2] })
    eq({ "a.txt", "b.txt" }, listed_names())
    eq(1, vim.fn.tabpagenr("$"))
  end)

  it("gives a diff a tab beside work already there, and releases its markers", function()
    set_lines({ "work" })
    local markers = { vim.fn.getcwd() .. "/first", vim.fn.getcwd() .. "/second" }
    M.open_paths({
      { path = file("a.txt"), wait = markers[1] },
      { path = file("b.txt"), wait = markers[2] },
    }, { diff = true })
    eq(2, vim.fn.tabpagenr("$"))
    eq({ { "a.txt", true }, { "b.txt", true } }, shown())
    vim.cmd.tabclose()
    eq({ 0, 0 }, vim.tbl_map(vim.fn.filereadable, markers))
    eq({ "work" }, lines())
  end)

  it("runs commands once the file is open", function()
    local path = file("a.txt", { "one", "two", "three" })
    M.open_paths({ { path = path } }, { commands = { "2" } })
    eq({ 2, 0 }, vim.api.nvim_win_get_cursor(0))
    M.open_paths({ { path = path } }, { commands = { "" } })
    eq(3, vim.fn.line("."))
    M.open_paths({}, { commands = { "/one", "set filetype=lua" } })
    eq({ 1, "lua" }, { vim.fn.line("."), vim.bo.filetype })
  end)

  it("reports a command that fails and runs the others", function()
    local notified = {}
    vim.notify = function(message)
      table.insert(notified, message)
    end
    M.open_paths({}, { commands = { "nosuchcommand", "let g:nimb_ran = 1" } })
    eq({ 1, 1 }, { #notified, vim.g.nimb_ran })
  end)
end)

describe("drop_paths", function()
  it("opens in the window dropped on", function()
    local target = vim.api.nvim_get_current_win()
    vim.cmd.vnew()
    local path = file("a.txt")
    M.drop_paths(target, { path })
    eq(target, vim.api.nvim_get_current_win())
    eq(path, name())
  end)
end)

describe("insert_paths", function()
  it("types them at the cursor of the window dropped on", function()
    set_lines({ "see " })
    feed("$")
    local target = vim.api.nvim_get_current_win()
    vim.cmd.vnew()
    M.insert_paths(target, { "/a b/c.txt", "/d.txt" })
    eq(target, vim.api.nvim_get_current_win())
    eq({ "see /a b/c.txt", "/d.txt" }, lines())
  end)

  it("escapes them in a command line", function()
    local typed
    vim.keymap.set("c", "<F2>", function()
      M.insert_paths(nil, { "/a b.txt", "/c%.txt" })
      feed("<F3><C-c>", "mt")
    end)
    vim.keymap.set("c", "<F3>", function()
      typed = vim.fn.getcmdline()
    end)
    feed(":edit <F2>", "xmt")
    vim.keymap.del("c", "<F2>")
    vim.keymap.del("c", "<F3>")
    eq([[edit /a\ b.txt /c\%.txt]], typed)
  end)

  it("quotes them for a shell where that is needed", function()
    local written = {}
    local buffer = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_open_term(buffer, {
      on_input = function(_, _, _, data)
        table.insert(written, data)
      end,
    })
    vim.api.nvim_win_set_buf(0, buffer)
    M.insert_paths(nil, { "/a-1/b.txt", "/it's here" })
    vim.wait(200, function()
      return table.concat(written):find("here") ~= nil
    end)
    eq([[/a-1/b.txt '/it'\''s here' ]], (table.concat(written):gsub("\27%[20[01]~", "")))
  end)
end)

describe("resolve_path", function()
  it("finds a path relative to the working directory", function()
    local path = file("src/main.c")
    eq({ success = path }, M.resolve_path(vim.api.nvim_get_current_win(), "src/main.c"))
  end)

  it("falls back to the buffer's directory", function()
    local header = write_file(temp_dir() .. "/include/main.h", {})
    vim.cmd.edit(vim.fs.dirname(header) .. "/main.c")
    eq({ success = header }, M.resolve_path(vim.api.nvim_get_current_win(), "main.h"))
  end)

  it("takes an absolute path as it is", function()
    local path = file("a.txt")
    eq({ success = path }, M.resolve_path(vim.api.nvim_get_current_win(), path))
  end)

  it("gives nothing for a path that is not there", function()
    eq(nil, M.resolve_path(vim.api.nvim_get_current_win(), "missing.txt"))
    eq(nil, M.resolve_path(9999, "a.txt"))
  end)
end)

describe("open_path", function()
  it("opens in the given window at a clamped position", function()
    local window = vim.api.nvim_get_current_win()
    vim.cmd.vnew()
    local path = file("a.txt", { "one", "two" })
    M.open_path(window, path, 9, 2)
    eq(window, vim.api.nvim_get_current_win())
    eq(path, name())
    eq({ 2, 1 }, vim.api.nvim_win_get_cursor(0))
  end)
end)
