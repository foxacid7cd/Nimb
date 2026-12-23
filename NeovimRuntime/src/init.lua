local background = ...

vim.g.nimb = true
if background then
  require("nimb-gui").set_background(background)
end

-- The newest channel whose client is Nimb is the one running this.
local channel
for _, info in ipairs(vim.api.nvim_list_chans()) do
  if info.client and info.client.name == "Nimb" then
    channel = info.id
  end
end
if channel then
  require("nimb-gui").attach(channel)
end
