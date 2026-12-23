-- SPDX-License-Identifier: MIT

-- In a Neovim of its own, since what counts is who set the option last, and
-- there all sets would come from the file running the specs.
local child

---@param background string what Nimb sets before the config runs
---@param config string[]
---@param colors table<string, string[]>? colorscheme files by name
local function start(background, config, colors)
  local directory = vim.fn.getcwd()
  for file, content in pairs(colors or {}) do
    write_file(directory .. "/colors/" .. file, content)
  end
  local setup = ("lua package.path = %q; vim.opt.runtimepath:prepend(%q); require('nimb-gui').set_background(%q)")
    :format(package.path, directory, background)
  child = vim.fn.jobstart({
    vim.v.progpath, "--embed", "--headless", "-n", "-i", "NONE",
    "--cmd", setup, "-u", write_file(directory .. "/init.lua", config),
  }, { rpc = true })
end

local function lua(code, ...)
  return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
end

local function set_background(value)
  lua("require('nimb-gui').set_background(...)", value)
end

---Types keys and waits for what they do.
local function type_keys(keys, condition)
  vim.rpcrequest(child, "nvim_input", keys)
  assert(vim.wait(1000, function()
    return lua(condition)
  end, 5), "nothing came of " .. keys)
end

local function shown()
  return lua("return { vim.o.background, vim.g.colors_name or '' }")
end

describe("set_background", function()
  it("comes before the config, and follows the system", function()
    start("light", { "vim.g.seen = vim.o.background" })
    eq("light", lua("return vim.g.seen"))
    set_background("dark")
    eq("dark", lua("return vim.o.background"))
    set_background("light")
    eq("light", lua("return vim.o.background"))
  end)

  it("leaves a value from the config alone, the system's own included", function()
    for _, value in ipairs({ "dark", "light" }) do
      start("dark", { ("vim.o.background = %q"):format(value) })
      set_background("light")
      set_background("dark")
      set_background("light")
      eq(value, lua("return vim.o.background"))
    end
  end)

  it("leaves a value the user typed alone", function()
    start("dark", {})
    type_keys(":set background=dark<CR>", "return vim.api.nvim_get_option_info2('background', {}).was_set")
    set_background("light")
    eq("dark", lua("return vim.o.background"))
  end)

  it("leaves a value a mapping toggled alone until the system agrees", function()
    start("dark", { "vim.keymap.set('n', 'b', function() vim.o.background = 'light' end)" })
    type_keys("b", "return vim.o.background == 'light'")
    set_background("dark")
    eq("light", lua("return vim.o.background"))
    set_background("light")
    set_background("dark")
    eq("dark", lua("return vim.o.background"))
  end)

  it("reloads a colorscheme that has both", function()
    start("dark", { "vim.cmd.colorscheme('both')" }, {
      ["both.lua"] = {
        "vim.g.colors_name = 'both'",
        "vim.api.nvim_set_hl(0, 'Normal', { bg = vim.o.background == 'dark' and 1 or 2 })",
      },
    })
    set_background("light")
    eq({ "light", "both" }, shown())
    eq(2, lua("return vim.api.nvim_get_hl(0, { name = 'Normal' }).bg"))
  end)

  it("keeps a colorscheme that is dark only", function()
    start("dark", { "vim.cmd.colorscheme('dark')" }, {
      ["dark.vim"] = {
        "lua vim.o.background = 'dark'",
        "let g:colors_name = 'dark'",
        "highlight Normal guibg=#000003",
      },
    })
    for _, background in ipairs({ "light", "dark", "light" }) do
      set_background(background)
      eq({ "dark", "dark" }, shown())
      eq(3, lua("return vim.api.nvim_get_hl(0, { name = 'Normal' }).bg"))
    end
  end)
end)
