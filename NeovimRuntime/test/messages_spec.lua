-- SPDX-License-Identifier: MIT

local M = require("nimb-gui")

local function message(text, highlight, appends)
  return { "echo", { { 0, text, highlight or 0 } }, appends or false }
end

describe("messages", function()
  it("open below the other windows, at the latest one", function()
    vim.cmd.vsplit()
    M.show_messages({ message("one"), message("two\nthree"), message("four\n"), message("five") }, false)

    eq({ "one", "two", "three", "four", "five" }, lines())
    eq({ 5, 0 }, vim.api.nvim_win_get_cursor(0))
    eq(5, vim.api.nvim_win_get_height(0))
    eq(vim.o.columns, vim.api.nvim_win_get_width(0))
    eq("pager", vim.bo.filetype)
    eq(false, vim.bo.modifiable)

    feed("q", "mx")
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
  end)

  it("reuse their window", function()
    M.show_messages({ message("one") }, false)
    vim.cmd.wincmd("p")
    M.show_messages({ message("two"), message("three") }, true)
    eq({ "two", "three" }, lines())
    eq({ 1, 0 }, vim.api.nvim_win_get_cursor(0))
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
  end)

  it("leave alone a file opened in their window", function()
    M.show_messages({ message("one") }, false)
    vim.cmd.only()
    vim.cmd.edit("notes.txt")
    M.show_messages({ message("two") }, false)
    eq({ "two" }, lines())
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
  end)

  it("keep their highlights, and join what was printed together", function()
    local group = vim.api.nvim_get_hl_id_by_name("ErrorMsg")
    M.show_messages({ message(":!make\r\n"), message("a\nb", group, true), message("c", nil, true) }, true)
    eq({ ":!make", "a", "bc" }, lines())

    local namespace = vim.api.nvim_get_namespaces()["nimb-messages"]
    local marks = vim.api.nvim_buf_get_extmarks(0, namespace, 0, -1, { details = true })
    eq(1, #marks)
    eq({ 1, 0 }, { marks[1][2], marks[1][3] })
    eq({ 2, 1, "ErrorMsg" }, { marks[1][4].end_row, marks[1][4].end_col, marks[1][4].hl_group })
  end)

  it("take up to half the screen", function()
    local entries = {}
    for index = 1, vim.o.lines * 2 do
      table.insert(entries, message(tostring(index)))
    end
    M.show_messages(entries, false)
    eq(math.floor(vim.o.lines / 2), vim.api.nvim_win_get_height(0))
  end)

  it("open nothing when there are none", function()
    M.show_messages({}, true)
    eq(1, #vim.api.nvim_tabpage_list_wins(0))
  end)
end)
