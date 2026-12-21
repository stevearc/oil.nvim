local log = require("oil.log")
local M = {}

local uv = vim.uv or vim.loop

---@type boolean
M.is_windows = uv.os_uname().version:match("Windows")

M.is_mac = uv.os_uname().sysname == "Darwin"

M.is_linux = not M.is_windows and not M.is_mac

---@type string
M.sep = M.is_windows and "\\" or "/"

---@param ... string
M.join = function(...)
  return table.concat({ ... }, M.sep)
end

---Check if OS path is absolute
---@param dir string
---@return boolean
M.is_absolute = function(dir)
  if M.is_windows then
    return dir:match("^%a:\\")
  else
    return vim.startswith(dir, "/")
  end
end

M.abspath = function(path)
  if not M.is_absolute(path) then
    path = vim.fn.fnamemodify(path, ":p")
  end
  return path
end

---@param path string
---@param cb fun(err: nil|string)
M.touch = function(path, cb)
  uv.fs_open(path, "a", 438, function(err, fd) -- 0666, filtered by the process umask
    if err then
      cb(err)
    else
      assert(fd)
      uv.fs_close(fd, cb)
    end
  end)
end

--- Returns true if candidate is a subpath of root, or if they are the same path.
---@param root string
---@param candidate string
---@return boolean
M.is_subpath = function(root, candidate)
  if candidate == "" then
    return false
  end
  root = vim.fs.normalize(M.abspath(root))
  -- Trim trailing "/" from the root
  if root:find("/", -1) then
    root = root:sub(1, -2)
  end
  candidate = vim.fs.normalize(M.abspath(candidate))
  if M.is_windows then
    root = root:lower()
    candidate = candidate:lower()
  end
  if root == candidate then
    return true
  end
  local prefix = candidate:sub(1, root:len())
  if prefix ~= root then
    return false
  end

  local candidate_starts_with_sep = candidate:find("/", root:len() + 1, true) == root:len() + 1
  local root_ends_with_sep = root:find("/", root:len(), true) == root:len()

  return candidate_starts_with_sep or root_ends_with_sep
end

---@param path string
---@return string
M.posix_to_os_path = function(path)
  if M.is_windows then
    if vim.startswith(path, "/") then
      local drive = path:match("^/(%a+)")
      local rem = path:sub(drive:len() + 2)
      return string.format("%s:%s", drive, rem:gsub("/", "\\"))
    else
      local newpath = path:gsub("/", "\\")
      return newpath
    end
  else
    return path
  end
end

---@param path string
---@return string
M.os_to_posix_path = function(path)
  if M.is_windows then
    if M.is_absolute(path) then
      local drive, rem = path:match("^([^:]+):\\(.*)$")
      return string.format("/%s/%s", drive:upper(), rem:gsub("\\", "/"))
    else
      local newpath = path:gsub("\\", "/")
      return newpath
    end
  else
    return path
  end
end

local home_dir = assert(uv.os_homedir())

---@param path string
---@param relative_to? string Shorten relative to this path (default cwd)
---@return string
M.shorten_path = function(path, relative_to)
  if not relative_to then
    relative_to = vim.fn.getcwd()
  end
  local relpath
  if M.is_subpath(relative_to, path) then
    local idx = relative_to:len() + 1
    -- Trim the dividing slash if it's not included in relative_to
    if not vim.endswith(relative_to, "/") and not vim.endswith(relative_to, "\\") then
      idx = idx + 1
    end
    relpath = path:sub(idx)
    if relpath == "" then
      relpath = "."
    end
  end
  if M.is_subpath(home_dir, path) then
    local homepath = "~" .. path:sub(home_dir:len() + 1)
    if not relpath or homepath:len() < relpath:len() then
      return homepath
    end
  end
  return relpath or path
end

---@param dir string
---@param mode? integer
M.mkdirp = function(dir, mode)
  mode = mode or 511 -- 0777, filtered by the process umask
  local mod = ""
  local path = dir
  while vim.fn.isdirectory(path) == 0 do
    mod = mod .. ":h"
    path = vim.fn.fnamemodify(dir, mod)
  end
  while mod ~= "" do
    mod = mod:sub(3)
    path = vim.fn.fnamemodify(dir, mod)
    uv.fs_mkdir(path, mode)
  end
end

---@param dir string
---@param cb fun(err: nil|string, entries: nil|{type: oil.EntryType, name: string})
M.listdir = function(dir, cb)
  ---@diagnostic disable-next-line: param-type-mismatch, discard-returns
  uv.fs_opendir(dir, function(open_err, fd)
    if open_err then
      return cb(open_err)
    end
    local read_next
    read_next = function()
      uv.fs_readdir(fd, function(err, entries)
        if err then
          uv.fs_closedir(fd, function()
            cb(err)
          end)
          return
        elseif entries then
          ---@diagnostic disable-next-line: param-type-mismatch
          cb(nil, entries)
          read_next()
        else
          uv.fs_closedir(fd, function(close_err)
            if close_err then
              cb(close_err)
            else
              cb()
            end
          end)
        end
      end)
    end
    read_next()
    ---@diagnostic disable-next-line: param-type-mismatch
  end, 10000)
end

-- recursive_delete and recursive_copy work on all the entries of a tree at
-- once. Without a limit on how many directories are open at the same time, a
-- large tree (e.g. node_modules) runs out of file descriptors and the operation
-- fails halfway through with EMFILE.
M.MAX_OPEN_DIRS = 32
local open_dirs = 0
local dir_queue = {}
local dir_queue_head = 1
local dir_queue_tail = 0

---Call fn once a directory slot is free. fn must call release_dir_slot when done.
---@param fn fun()
local function acquire_dir_slot(fn)
  if open_dirs < M.MAX_OPEN_DIRS then
    open_dirs = open_dirs + 1
    fn()
  else
    dir_queue_tail = dir_queue_tail + 1
    dir_queue[dir_queue_tail] = fn
  end
end

local function release_dir_slot()
  if dir_queue_head > dir_queue_tail then
    open_dirs = open_dirs - 1
    return
  end
  -- Hand the slot straight to the next waiter
  local fn = dir_queue[dir_queue_head]
  dir_queue[dir_queue_head] = nil
  dir_queue_head = dir_queue_head + 1
  if dir_queue_head > dir_queue_tail then
    dir_queue_head, dir_queue_tail = 1, 0
  end
  fn()
end

---Read all the entries of a directory. The directory is closed before cb runs,
---so a recursive operation never holds more than MAX_OPEN_DIRS of them open.
---@param dir string
---@param cb fun(err: nil|string, entries: nil|{type: oil.EntryType, name: string}[])
local function read_all_entries(dir, cb)
  acquire_dir_slot(function()
    local all = {}
    M.listdir(dir, function(err, entries)
      if entries then
        vim.list_extend(all, entries)
        return
      end
      release_dir_slot()
      if err then
        cb(err)
      else
        cb(nil, all)
      end
    end)
  end)
end

---Run fn on every entry concurrently. cb is called once: with the first error,
---or after all of them succeed.
---@param entries {type: oil.EntryType, name: string}[]
---@param fn fun(entry: {type: oil.EntryType, name: string}, done: fun(err: nil|string))
---@param cb fun(err: nil|string)
local function for_each_entry(entries, fn, cb)
  local waiting = #entries
  if waiting == 0 then
    return cb()
  end
  local failed = false
  for _, entry in ipairs(entries) do
    fn(entry, function(err)
      if failed then
        return
      end
      if err then
        failed = true
        return cb(err)
      end
      waiting = waiting - 1
      if waiting == 0 then
        cb()
      end
    end)
  end
end

---@param entry_type oil.EntryType
---@param path string
---@param cb fun(err: nil|string)
M.recursive_delete = function(entry_type, path, cb)
  if entry_type ~= "directory" then
    return uv.fs_unlink(path, cb)
  end
  read_all_entries(path, function(err, entries)
    if err then
      return cb(err)
    end
    assert(entries)
    for_each_entry(entries, function(entry, done)
      M.recursive_delete(entry.type, path .. M.sep .. entry.name, done)
    end, function(err2)
      if err2 then
        return cb(err2)
      end
      uv.fs_rmdir(path, cb)
    end)
  end)
end

---Move the undofile for the file at src_path to dest_path
---@param src_path string
---@param dest_path string
---@param copy boolean
local move_undofile = vim.schedule_wrap(function(src_path, dest_path, copy)
  local undofile = vim.fn.undofile(src_path)
  uv.fs_stat(
    undofile,
    vim.schedule_wrap(function(stat_err)
      if stat_err then
        -- undofile doesn't exist
        return
      end
      local dest_undofile = vim.fn.undofile(dest_path)
      if copy then
        uv.fs_copyfile(src_path, dest_path, function(err)
          if err then
            log.warn("Error copying undofile %s: %s", undofile, err)
          end
        end)
      else
        uv.fs_rename(undofile, dest_undofile, function(err)
          if err then
            log.warn("Error moving undofile %s: %s", undofile, err)
          end
        end)
      end
    end)
  )
end)

---@param entry_type oil.EntryType
---@param src_path string
---@param dest_path string
---@param cb fun(err: nil|string)
M.recursive_copy = function(entry_type, src_path, dest_path, cb)
  if entry_type == "link" then
    uv.fs_readlink(src_path, function(link_err, link)
      if link_err then
        return cb(link_err)
      end
      assert(link)
      uv.fs_symlink(link, dest_path, 0, cb)
    end)
    return
  end
  if entry_type ~= "directory" then
    uv.fs_copyfile(src_path, dest_path, { excl = true }, cb)
    move_undofile(src_path, dest_path, true)
    return
  end
  uv.fs_stat(src_path, function(stat_err, src_stat)
    if stat_err then
      return cb(stat_err)
    end
    assert(src_stat)
    uv.fs_mkdir(dest_path, src_stat.mode, function(mkdir_err)
      if mkdir_err then
        return cb(mkdir_err)
      end
      read_all_entries(src_path, function(err, entries)
        if err then
          return cb(err)
        end
        assert(entries)
        for_each_entry(entries, function(entry, done)
          M.recursive_copy(
            entry.type,
            src_path .. M.sep .. entry.name,
            dest_path .. M.sep .. entry.name,
            done
          )
        end, cb)
      end)
    end)
  end)
end

---@param entry_type oil.EntryType
---@param src_path string
---@param dest_path string
---@param cb fun(err: nil|string)
M.recursive_move = function(entry_type, src_path, dest_path, cb)
  uv.fs_rename(src_path, dest_path, function(err)
    if err then
      -- fs_rename fails for cross-partition or cross-device operations.
      -- We then fall back to a copy + delete
      M.recursive_copy(entry_type, src_path, dest_path, function(err2)
        if err2 then
          cb(err2)
        else
          M.recursive_delete(entry_type, src_path, cb)
        end
      end)
    else
      if entry_type ~= "directory" then
        move_undofile(src_path, dest_path, false)
      end
      cb()
    end
  end)
end

return M
