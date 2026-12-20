-- SPDX-License-Identifier: MIT

local r = require("nimb-gui.response")

describe("response", function()
  it("wraps a value as a success", function()
    eq({ success = 3 }, r.success(3))
  end)

  it("gives nothing for a missing value", function()
    eq(nil, r.success(nil))
  end)

  it("puts a message in a list", function()
    eq({ failure = { "E1: nope" } }, r.failure("E1: nope"))
  end)

  it("keeps a list as it is", function()
    eq({ failure = { "a", "b" } }, r.failure({ "a", "b" }))
  end)

  it("describes anything else", function()
    eq({ failure = { "42" } }, r.failure(42))
  end)
end)
