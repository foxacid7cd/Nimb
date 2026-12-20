-- SPDX-License-Identifier: MIT

local M = require("nimb-gui")

describe("buf_text_for_copy", function()
  it("takes the current line in normal mode", function()
    set_lines({ "one", "two" })
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    eq({ success = "two\n" }, M.buf_text_for_copy())
  end)

  it("takes a charwise selection and stays in visual mode", function()
    set_lines({ "hello world" })
    feed("0vll")
    eq({ success = "hel" }, M.buf_text_for_copy())
    eq("v", vim.fn.mode())
  end)

  it("ends a linewise selection with a newline", function()
    set_lines({ "one", "two", "three" })
    feed("ggVj")
    eq({ success = "one\ntwo\n" }, M.buf_text_for_copy())
  end)

  it("takes a block selection", function()
    set_lines({ "abcd", "efgh" })
    feed("gg0l<C-v>jl")
    eq({ success = "bc\nfg" }, M.buf_text_for_copy())
  end)

  it("leaves the registers alone", function()
    set_lines({ "one" })
    vim.fn.setreg('"', "kept")
    M.buf_text_for_copy()
    eq("kept", vim.fn.getreg('"'))
  end)
end)

describe("cut", function()
  it("takes the current line in normal mode", function()
    set_lines({ "one", "two" })
    eq({ success = "one\n" }, M.cut())
    eq({ "two" }, lines())
  end)

  it("takes the selection in visual mode", function()
    set_lines({ "hello world" })
    feed("0vll")
    eq({ success = "hel" }, M.cut())
    eq({ "lo world" }, lines())
    eq("n", vim.fn.mode())
  end)
end)

describe("undo and redo", function()
  it("step through changes", function()
    set_lines({ "" })
    feed("ccfirst<Esc>")
    vim.o.undolevels = vim.o.undolevels
    feed("ccsecond<Esc>")
    M.undo()
    eq({ "first" }, lines())
    M.redo()
    eq({ "second" }, lines())
  end)

  it("leave visual mode as it is", function()
    set_lines({ "" })
    feed("ccfirst<Esc>")
    feed("v")
    M.undo()
    eq({ "" }, lines())
  end)
end)

describe("select_all", function()
  it("selects every line from normal mode", function()
    set_lines({ "a", "b", "c" })
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    M.select_all()
    eq("V", vim.fn.mode())
    eq({ 1, 3 }, { vim.fn.line("v"), vim.fn.line(".") })
  end)

  it("selects every line from a charwise selection", function()
    set_lines({ "a", "b", "c" })
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    feed("vl")
    M.select_all()
    eq("V", vim.fn.mode())
    eq({ 1, 3 }, { vim.fn.line("v"), vim.fn.line(".") })
  end)
end)

describe("scroll_window", function()
  local function fill()
    local content = {}
    for index = 1, 100 do
      content[index] = "line " .. index
    end
    set_lines(content)
  end

  it("moves the view and keeps the cursor where it was on screen", function()
    fill()
    vim.api.nvim_win_set_cursor(0, { 5, 0 })
    M.scroll_window(vim.api.nvim_get_current_win(), 20)
    eq({ 21, 25 }, { vim.fn.line("w0"), vim.fn.line(".") })
  end)

  it("keeps the cursor within the buffer", function()
    fill()
    vim.api.nvim_win_set_cursor(0, { 10, 0 })
    M.scroll_window(vim.api.nvim_get_current_win(), 98)
    eq(100, vim.fn.line("."))
  end)

  it("ignores a window that is gone", function()
    eq(nil, M.scroll_window(9999, 3))
  end)
end)

describe("text_offset", function()
  it("counts the columns left of the text", function()
    local window = vim.api.nvim_get_current_win()
    eq({ success = 0 }, M.text_offset(window))
    vim.wo.number = true
    eq({ success = 4 }, M.text_offset(window))
    vim.wo.signcolumn = "yes"
    eq({ success = 6 }, M.text_offset(window))
  end)
end)

describe("set_langmap", function()
  it("sets and later replaces its own value", function()
    M.set_langmap("йq,цw")
    eq("йq,цw", vim.o.langmap)
    M.set_langmap("йq")
    eq("йq", vim.o.langmap)
  end)

  it("leaves the user's own value alone", function()
    vim.o.langmap = "ab"
    M.set_langmap("йq")
    eq("ab", vim.o.langmap)
  end)
end)

describe("writing", function()
  it("saves under a new name, replacing what is there", function()
    local path = write_file(vim.fn.getcwd() .. "/notes.txt", { "old" })
    set_lines({ "new" })
    eq(nil, M.save_as(path))
    eq({ "new" }, vim.fn.readfile(path))
    eq(path, vim.api.nvim_buf_get_name(0))
  end)

  it("writes the current buffer", function()
    local path = write_file(vim.fn.getcwd() .. "/notes.txt", { "old" })
    vim.cmd.edit(path)
    set_lines({ "changed" })
    eq(nil, M.write())
    eq({ "changed" }, vim.fn.readfile(path))
  end)

  it("reports a failure, both to the caller and in the message area", function()
    local notified = {}
    vim.notify = function(message, level)
      table.insert(notified, { message, level })
    end
    local failure = M.write()
    eq("table", type(failure and failure.failure))
    eq(1, #notified)
    eq(vim.log.levels.ERROR, notified[1][2])
  end)
end)

describe("edit", function()
  it("takes a path literally", function()
    local path = vim.fn.getcwd() .. "/a %b #c.txt"
    eq(nil, M.edit(path))
    eq(path, vim.api.nvim_buf_get_name(0))
  end)
end)

describe("open_folder", function()
  it("makes the folder the working directory", function()
    local directory = temp_dir()
    eq(nil, M.open_folder(directory))
    eq(directory, vim.fn.getcwd())
  end)

  it("reports a folder that is not there", function()
    vim.notify = function() end
    local failure = M.open_folder("/nonexistent/folder")
    eq("table", type(failure and failure.failure))
  end)
end)
