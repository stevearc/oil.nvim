require("plenary.async").tests.add_to_env()
local TmpDir = require("tests.tmpdir")
local actions = require("oil.actions")
local oil = require("oil")
local test_util = require("tests.test_util")
local view = require("oil.view")

a.describe("regression tests", function()
  local tmpdir
  a.before_each(function()
    tmpdir = TmpDir.new()
  end)
  a.after_each(function()
    if tmpdir then
      tmpdir:dispose()
      tmpdir = nil
    end
    test_util.reset_editor()
  end)

  -- see https://github.com/stevearc/oil.nvim/issues/25
  a.it("can edit dirs that will be renamed to an existing buffer", function()
    vim.cmd.edit({ args = { "README.md" } })
    vim.cmd.vsplit()
    vim.cmd.edit({ args = { "%:p:h" } })
    assert.equals("oil", vim.bo.filetype)
    vim.cmd.wincmd({ args = { "p" } })
    assert.equals("markdown", vim.bo.filetype)
    vim.cmd.edit({ args = { "%:p:h" } })
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    assert.equals("oil", vim.bo.filetype)
  end)

  -- https://github.com/stevearc/oil.nvim/issues/37
  a.it("places the cursor on correct entry when opening on file", function()
    vim.cmd.edit({ args = { "." } })
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    local entry = oil.get_cursor_entry()
    assert.not_nil(entry)
    assert.not_equals("README.md", entry and entry.name)
    vim.cmd.edit({ args = { "README.md" } })
    view.delete_hidden_buffers()
    oil.open()
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    entry = oil.get_cursor_entry()
    assert.equals("README.md", entry and entry.name)
  end)

  -- https://github.com/stevearc/oil.nvim/issues/64
  a.it("doesn't close floating windows oil didn't open itself", function()
    local winid = vim.api.nvim_open_win(vim.fn.bufadd("README.md"), true, {
      relative = "editor",
      row = 1,
      col = 1,
      width = 100,
      height = 100,
    })
    oil.open()
    a.util.sleep(10)
    oil.close()
    a.util.sleep(10)
    assert.equals(winid, vim.api.nvim_get_current_win())
  end)

  -- https://github.com/stevearc/oil.nvim/issues/64
  a.it("doesn't close splits on oil.close", function()
    vim.cmd.edit({ args = { "README.md" } })
    vim.cmd.vsplit()
    local winid = vim.api.nvim_get_current_win()
    local bufnr = vim.api.nvim_get_current_buf()
    oil.open()
    a.util.sleep(10)
    oil.close()
    a.util.sleep(10)
    assert.equals(2, #vim.api.nvim_tabpage_list_wins(0))
    assert.equals(winid, vim.api.nvim_get_current_win())
    assert.equals(bufnr, vim.api.nvim_get_current_buf())
  end)

  -- https://github.com/stevearc/oil.nvim/issues/79
  a.it("Returns to empty buffer on close", function()
    oil.open()
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    oil.close()
    assert.not_equals("oil", vim.bo.filetype)
    assert.equals("", vim.api.nvim_buf_get_name(0))
  end)

  a.it("All buffers set nomodified after save", function()
    tmpdir:create({ "a.txt" })
    a.util.scheduler()
    vim.cmd.edit({ args = { "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") } })
    local first_dir = vim.api.nvim_get_current_buf()
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    test_util.feedkeys({ "dd", "itest/<esc>", "<CR>" }, 10)
    vim.wait(1000, function()
      return vim.bo.modifiable
    end, 10)
    test_util.feedkeys({ "p" }, 10)
    a.util.scheduler()
    oil.save({ confirm = false })
    vim.wait(1000, function()
      return vim.bo.modifiable
    end, 10)
    tmpdir:assert_fs({
      ["test/a.txt"] = "a.txt",
    })
    -- The first oil buffer should not be modified anymore
    assert.falsy(vim.bo[first_dir].modified)
  end)

  a.it("refreshing buffer doesn't lose track of it", function()
    vim.cmd.edit({ args = { "." } })
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    local bufnr = vim.api.nvim_get_current_buf()
    vim.cmd.edit({ bang = true })
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    assert.are.same({ bufnr }, require("oil.view").get_all_buffers())
  end)

  a.it("can copy a file multiple times", function()
    test_util.actions.open({ tmpdir.path })
    vim.api.nvim_feedkeys("ifoo.txt", "x", true)
    test_util.actions.save()
    vim.api.nvim_feedkeys("yyp$ciWbar.txt", "x", true)
    vim.api.nvim_feedkeys("yyp$ciWbaz.txt", "x", true)
    test_util.actions.save()
    assert.are.same({ "bar.txt", "baz.txt", "foo.txt" }, test_util.parse_entries(0))
    tmpdir:assert_fs({
      ["foo.txt"] = "",
      ["bar.txt"] = "",
      ["baz.txt"] = "",
    })
  end)

  -- https://github.com/stevearc/oil.nvim/issues/355
  a.it("can open files from floating window", function()
    tmpdir:create({ "a.txt" })
    a.util.scheduler()
    oil.open_float(tmpdir.path)
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    actions.select.callback()
    vim.wait(1000, function()
      return vim.fn.expand("%:t") == "a.txt"
    end, 10)
    assert.equals("a.txt", vim.fn.expand("%:t"))
  end)

  -- https://github.com/stevearc/oil.nvim/issues/782
  -- bufadd() does not list the buffer, so Oil's BufAdd hijack never runs.
  a.it("loads a directory buffer created with bufadd() after setup", function()
    tmpdir:create({ "a.txt" })
    local dir = tmpdir.path
    local bufnr = vim.fn.bufadd(dir)
    assert.falsy(vim.bo[bufnr].buflisted)
    vim.api.nvim_set_current_buf(bufnr)
    assert.truthy(vim.wait(2000, function()
      return vim.b[bufnr].oil_ready
    end, 20))
    assert.truthy(vim.startswith(vim.api.nvim_buf_get_name(bufnr), "oil://"))
    assert.equals("oil", vim.bo[bufnr].filetype)
    assert.are.same({ "a.txt" }, test_util.parse_entries(bufnr))
  end)

  -- https://github.com/stevearc/oil.nvim/issues/782
  -- Listing the buffer after it was loaded renames it to oil://, but BufReadCmd does not re-fire.
  a.it("loads a directory buffer that is listed after it was already loaded", function()
    tmpdir:create({ "a.txt" })
    local dir = tmpdir.path
    local bufnr = vim.fn.bufadd(dir)
    -- bufload() would otherwise enter the buffer. Skip that so the directory stays plain
    -- until it is listed, which is the empty oil:// case.
    vim.cmd("noautocmd call bufload(" .. bufnr .. ")")
    assert.falsy(vim.startswith(vim.api.nvim_buf_get_name(bufnr), "oil://"))
    assert.truthy(vim.api.nvim_buf_is_loaded(bufnr))
    vim.bo[bufnr].buflisted = true
    assert.truthy(vim.wait(2000, function()
      return vim.b[bufnr].oil_ready
    end, 20))
    assert.truthy(vim.startswith(vim.api.nvim_buf_get_name(bufnr), "oil://"))
    assert.equals("oil", vim.bo[bufnr].filetype)
    assert.are.same({ "a.txt" }, test_util.parse_entries(bufnr))
  end)

  a.it("cleans up the builtin directory browser when lazy-loaded", function()
    local has_dir, nvim_dir = pcall(require, "nvim.dir")
    if not has_dir then
      return
    end
    tmpdir:create({ "a.txt" })
    -- Simulate oil being set up after the builtin directory browser opened a directory
    vim.cmd.enew()
    local bufnr = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_name(bufnr, tmpdir.path)
    nvim_dir.try_open(bufnr, tmpdir.path)
    vim.wait(1000, function()
      return vim.b[bufnr].nvim_dir ~= nil and vim.fn.maparg("R", "n") ~= ""
    end, 10)
    assert.not_nil(vim.b[bufnr].nvim_dir)
    oil.setup({ prompt_save_on_select_new_entry = false })
    -- Reloading should be handled by oil, not the builtin directory browser
    vim.cmd.edit()
    test_util.wait_for_autocmd({ "User", pattern = "OilEnter" })
    assert.equals("oil", vim.bo.filetype)
    assert.is_nil(vim.b.nvim_dir)
    assert.is_false(vim.bo.readonly)
    assert.equals("", vim.fn.maparg("R", "n"))
    assert.equals("", vim.fn.maparg("<Plug>(nvim-dir-split)", "n"))
    assert.equals(vim.fn.getcwd(-1, -1), vim.fn.getcwd())
    assert.same({}, vim.api.nvim_get_autocmds({ group = "nvim.dir.listing", buffer = 0 }))
    assert.same({ "a.txt" }, test_util.parse_entries(0))
  end)
end)
