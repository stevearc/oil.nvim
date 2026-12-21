require("plenary.async").tests.add_to_env()
local TmpDir = require("tests.tmpdir")
local files = require("oil.adapters.files")
local fs = require("oil.fs")
local test_util = require("tests.test_util")

a.describe("files adapter", function()
  local tmpdir
  a.before_each(function()
    tmpdir = TmpDir.new()
  end)
  a.after_each(function()
    if tmpdir then
      tmpdir:dispose()
    end
    test_util.reset_editor()
  end)

  a.it("tmpdir creates files and asserts they exist", function()
    tmpdir:create({ "a.txt", "foo/b.txt", "foo/c.txt", "bar/" })
    tmpdir:assert_fs({
      ["a.txt"] = "a.txt",
      ["foo/b.txt"] = "foo/b.txt",
      ["foo/c.txt"] = "foo/c.txt",
      ["bar/"] = true,
    })
  end)

  a.it("Creates files", function()
    local err = a.wrap(files.perform_action, 2)({
      url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "a.txt",
      entry_type = "file",
      type = "create",
    })
    assert.is_nil(err)
    tmpdir:assert_fs({
      ["a.txt"] = "",
    })
  end)

  a.it("Creates directories", function()
    local err = a.wrap(files.perform_action, 2)({
      url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "a",
      entry_type = "directory",
      type = "create",
    })
    assert.is_nil(err)
    tmpdir:assert_fs({
      ["a/"] = true,
    })
  end)

  if not fs.is_windows then
    a.it("Creates files and directories using the process umask", function()
      -- On Unix, luv implements fs_open/fs_mkdir with open(2)/mkdir(2), which apply umask.
      -- Windows does not have Unix mode bits, and libuv currently ignores the mkdir mode there.
      for _, case in ipairs({
        { umask = "0002", file_mode = 436, directory_mode = 509 }, -- 0664, 0775
        { umask = "0022", file_mode = 420, directory_mode = 493 }, -- 0644, 0755
      }) do
        local cmd = {
          "sh",
          "-c",
          'umask "$1"; shift; exec "$@"',
          "sh",
          case.umask,
          vim.v.progpath,
          "--headless",
          "-i",
          "NONE",
          "-u",
          "tests/minimal_init.lua",
          "-c",
          string.format(
            "lua require('tests.umask_case').run(%d, %d)",
            case.file_mode,
            case.directory_mode
          ),
          "-c",
          "qa!",
        }
        local output = vim.fn.system(cmd)
        assert.equals(0, vim.v.shell_error, output)
      end
    end)
  end

  a.it("Deletes files", function()
    tmpdir:create({ "a.txt" })
    a.util.scheduler()
    local url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "a.txt"
    local err = a.wrap(files.perform_action, 2)({
      url = url,
      entry_type = "file",
      type = "delete",
    })
    assert.is_nil(err)
    tmpdir:assert_fs({})
  end)

  a.it("Deletes directories", function()
    tmpdir:create({ "a/" })
    local url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "a"
    local err = a.wrap(files.perform_action, 2)({
      url = url,
      entry_type = "directory",
      type = "delete",
    })
    assert.is_nil(err)
    tmpdir:assert_fs({})
  end)

  a.it("Moves files", function()
    tmpdir:create({ "a.txt" })
    a.util.scheduler()
    local src_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "a.txt"
    local dest_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "b.txt"
    local err = a.wrap(files.perform_action, 2)({
      src_url = src_url,
      dest_url = dest_url,
      entry_type = "file",
      type = "move",
    })
    assert.is_nil(err)
    tmpdir:assert_fs({
      ["b.txt"] = "a.txt",
    })
  end)

  a.it("Moves directories", function()
    tmpdir:create({ "a/a.txt" })
    a.util.scheduler()
    local src_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "a"
    local dest_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "b"
    local err = a.wrap(files.perform_action, 2)({
      src_url = src_url,
      dest_url = dest_url,
      entry_type = "directory",
      type = "move",
    })
    assert.is_nil(err)
    tmpdir:assert_fs({
      ["b/a.txt"] = "a/a.txt",
      ["b/"] = true,
    })
  end)

  a.it("Copies files", function()
    tmpdir:create({ "a.txt" })
    a.util.scheduler()
    local src_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "a.txt"
    local dest_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "b.txt"
    local err = a.wrap(files.perform_action, 2)({
      src_url = src_url,
      dest_url = dest_url,
      entry_type = "file",
      type = "copy",
    })
    assert.is_nil(err)
    tmpdir:assert_fs({
      ["a.txt"] = "a.txt",
      ["b.txt"] = "a.txt",
    })
  end)

  a.it("Recursively copies directories", function()
    tmpdir:create({ "a/a.txt" })
    a.util.scheduler()
    local src_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "a"
    local dest_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "b"
    local err = a.wrap(files.perform_action, 2)({
      src_url = src_url,
      dest_url = dest_url,
      entry_type = "directory",
      type = "copy",
    })
    assert.is_nil(err)
    tmpdir:assert_fs({
      ["b/a.txt"] = "a/a.txt",
      ["b/"] = true,
      ["a/a.txt"] = "a/a.txt",
      ["a/"] = true,
    })
  end)

  ---Run fn and track how many directories are open at the same time
  ---@param fn fun()
  ---@return integer still_open
  ---@return integer peak
  local function track_open_dirs(fn)
    local uv = vim.uv or vim.loop
    local orig_opendir, orig_closedir = uv.fs_opendir, uv.fs_closedir
    local open, peak = 0, 0
    uv.fs_opendir = function(path, cb, entries)
      return orig_opendir(path, function(err, dir)
        if not err then
          open = open + 1
          peak = math.max(peak, open)
        end
        cb(err, dir)
      end, entries)
    end
    uv.fs_closedir = function(dir, cb)
      open = open - 1
      return orig_closedir(dir, cb)
    end
    local ok, err = pcall(fn)
    uv.fs_opendir, uv.fs_closedir = orig_opendir, orig_closedir
    if not ok then
      error(err)
    end
    return open, peak
  end

  a.it("Copies and deletes large trees with a bounded number of open directories", function()
    local num_dirs = 3 * fs.MAX_OPEN_DIRS
    local paths = {}
    for i = 1, num_dirs do
      table.insert(paths, string.format("a/d%d/sub/f.txt", i))
    end
    tmpdir:create(paths)
    local root = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p")
    local copy_err, delete_err
    local still_open, peak = track_open_dirs(function()
      copy_err = a.wrap(files.perform_action, 2)({
        src_url = root .. "a",
        dest_url = root .. "b",
        entry_type = "directory",
        type = "copy",
      })
      delete_err = a.wrap(files.perform_action, 2)({
        url = root .. "a",
        entry_type = "directory",
        type = "delete",
      })
    end)
    assert.is_nil(copy_err)
    assert.is_nil(delete_err)
    assert.equals(0, still_open)
    assert.is_true(
      peak <= fs.MAX_OPEN_DIRS,
      string.format("%d directories open at once, limit is %d", peak, fs.MAX_OPEN_DIRS)
    )
    local expected = { ["b/"] = true }
    for i = 1, num_dirs do
      expected[string.format("b/d%d/", i)] = true
      expected[string.format("b/d%d/sub/", i)] = true
      expected[string.format("b/d%d/sub/f.txt", i)] = string.format("a/d%d/sub/f.txt", i)
    end
    tmpdir:assert_fs(expected)
  end)

  a.it("Editing a new oil://path/ creates an oil buffer", function()
    local tmpdir_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "/"
    vim.cmd.edit({ args = { tmpdir_url } })
    test_util.wait_oil_ready()
    local new_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "newdir"
    vim.cmd.edit({ args = { new_url } })
    test_util.wait_oil_ready()
    assert.equals("oil", vim.bo.filetype)
    -- The normalization will add a '/'
    assert.equals(new_url .. "/", vim.api.nvim_buf_get_name(0))
  end)

  a.it("Editing a new oil://file.rb creates a normal buffer", function()
    local tmpdir_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "/"
    vim.cmd.edit({ args = { tmpdir_url } })
    test_util.wait_for_autocmd("BufReadPost")
    local new_url = "oil://" .. vim.fn.fnamemodify(tmpdir.path, ":p") .. "file.rb"
    vim.cmd.edit({ args = { new_url } })
    test_util.wait_for_autocmd("BufReadPost")
    assert.equals("ruby", vim.bo.filetype)
    assert.equals(vim.fn.fnamemodify(tmpdir.path, ":p") .. "file.rb", vim.api.nvim_buf_get_name(0))
    assert.equals(tmpdir.path .. "/file.rb", vim.fn.bufname())
  end)
end)
