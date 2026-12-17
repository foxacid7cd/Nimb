-- SPDX-License-Identifier: MIT

local M = {}

local function nimb_channel()
  local found
  for _, info in ipairs(vim.api.nvim_list_chans()) do
    if info.client and info.client.name == "Nimb" then
      found = info
    end
  end
  return found
end

function M.check()
  local health = vim.health

  health.start("Nimb")
  local channel = nimb_channel()
  if channel then
    local version = channel.client.version or {}
    health.ok(
      ("Attached on channel %d, Nimb %s.%s.%s"):format(
        channel.id,
        version.major or "?",
        version.minor or "?",
        version.patch or "?"
      )
    )
  else
    health.warn("No Nimb UI is attached to this server")
  end
  if #vim.api.nvim_get_runtime_file("lua/nimb-gui/init.lua", false) > 0 then
    local bundled = vim.env.VIMRUNTIME and vim.env.VIMRUNTIME:find("Nimb", 1, true)
    health.ok(bundled and "nimb-gui comes from Nimb's own runtime" or "nimb-gui was installed by Nimb on attach")
  else
    health.warn("nimb-gui is not on 'runtimepath'")
  end

  health.start("Clipboard")
  local clipboard = vim.g.clipboard
  if type(clipboard) == "table" and clipboard.name == "Nimb" then
    health.ok("Nimb provides the clipboard, through this Mac's pasteboard")
  elseif clipboard ~= nil then
    health.info(("Left to the configured provider: %s"):format(type(clipboard) == "table" and clipboard.name or tostring(clipboard)))
  else
    health.info("Left to Neovim's own provider detection")
  end

  health.start("Options")
  for _, name in ipairs({ "guifont", "linespace", "mousemoveevent", "mouse" }) do
    health.info(("'%s' is %s"):format(name, vim.inspect(vim.o[name])))
  end
end

return M
