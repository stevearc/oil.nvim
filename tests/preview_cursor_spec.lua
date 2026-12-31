local oil = require("oil")
local test_util = require("tests.test_util")

describe("oil preview of a loaded directory", function()
  local dir
  before_each(function()
    test_util.reset_editor()
    dir = vim.fn.getcwd() .. "/oil_test_preview_cursor"
    vim.fn.mkdir(dir .. "/parent", "p")
    for _, name in ipairs({ "a.txt", "b.txt", "c.txt" }) do
      vim.fn.writefile({}, dir .. "/parent/" .. name)
    end
  end)
  after_each(function()
    test_util.reset_editor()
    vim.fn.delete(dir, "rf")
  end)

  local function wait_for_entry(name)
    vim.wait(2000, function()
      local entry = oil.get_cursor_entry()
      return entry ~= nil and entry.name == name
    end)
    local entry = oil.get_cursor_entry()
    return entry and entry.name
  end

  it("keeps the cursor of the directory buffer", function()
    vim.cmd.edit({ args = { dir .. "/parent/b.txt" } })
    oil.open()
    assert.equals("b.txt", wait_for_entry("b.txt"))
    oil.open_preview()
    -- Go up. The preview window now shows the parent directory, which is already loaded.
    oil.open()
    assert.equals("parent", wait_for_entry("parent"))
    vim.wait(200)
    oil.select()
    assert.equals("b.txt", wait_for_entry("b.txt"))
  end)
end)
