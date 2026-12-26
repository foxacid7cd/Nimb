-- SPDX-License-Identifier: MIT

-- nvim --clean -l NeovimRuntime/test/run.lua NeovimRuntime/test/*_spec.lua

local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
package.path = root .. "/src/?.lua;" .. root .. "/src/?/init.lua;" .. package.path

local tests = {}
local scope = {}

function _G.describe(name, body)
  table.insert(scope, name)
  body()
  table.remove(scope)
end

function _G.it(name, body)
  local path = vim.list_extend(vim.deepcopy(scope), { name })
  table.insert(tests, { name = table.concat(path, " "), body = body })
end

function _G.eq(expected, actual, context)
  if not vim.deep_equal(expected, actual) then
    local prefix = context and (context .. ": ") or ""
    error(("%sexpected %s, got %s"):format(prefix, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

---Keys as typed, run to completion.
---@param keys string
---@param flags string?
function _G.feed(keys, flags)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), flags or "nx", false)
end

function _G.set_lines(lines)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
end

function _G.lines(buffer)
  return vim.api.nvim_buf_get_lines(buffer or 0, 0, -1, false)
end

---A fresh directory, by its real path, since macOS reaches the temporary one through a symlink.
function _G.temp_dir()
  local directory = vim.fn.tempname()
  vim.fn.mkdir(directory, "p")
  return vim.uv.fs_realpath(directory)
end

---@param path string
---@param content string[]
function _G.write_file(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(content, path)
  return path
end

local originals = {
  notify = vim.notify,
  rpcnotify = vim.rpcnotify,
  rpcrequest = vim.rpcrequest,
  nvim_list_uis = vim.api.nvim_list_uis,
}

---Records the calls Nimb's channel would receive.
function _G.record_rpc()
  local calls = {}
  vim.rpcnotify = function(channel, method, ...)
    table.insert(calls, { channel, method, ... })
  end
  return calls
end

local function reset()
  for name in pairs(package.loaded) do
    if name:match("^nimb%-gui") then
      package.loaded[name] = nil
    end
  end
  package.loaded["vim.ui.img._kitty"] = nil
  vim.notify = originals.notify
  vim.rpcnotify = originals.rpcnotify
  vim.rpcrequest = originals.rpcrequest
  vim.api.nvim_list_uis = originals.nvim_list_uis
  pcall(vim.api.nvim_del_augroup_by_name, "nimb-gui")
  pcall(vim.api.nvim_del_user_command, "NimbSettings")
  pcall(vim.api.nvim_del_user_command, "NimbNewWindow")
  vim.g.clipboard = nil
  vim.g.nimb_langmap = nil
  vim.o.langmap = ""
  vim.o.tabline = ""
  feed("<Esc>")
  vim.cmd("silent! tabonly!")
  vim.cmd("silent! only!")
  vim.cmd("enew!")
  local current = vim.api.nvim_get_current_buf()
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if buffer ~= current then
      pcall(vim.api.nvim_buf_delete, buffer, { force = true })
    end
  end
  vim.cmd.cd(temp_dir())
end

for _, file in ipairs(_G.arg) do
  dofile(file)
end

local failures = 0
for _, test in ipairs(tests) do
  reset()
  local ok, err = xpcall(test.body, debug.traceback)
  if ok then
    io.write("ok   ", test.name, "\n")
  else
    failures = failures + 1
    io.write("FAIL ", test.name, "\n", tostring(err), "\n")
  end
end
io.write(("%d tests, %d failed\n"):format(#tests, failures))
os.exit(failures == 0 and 0 or 1)
