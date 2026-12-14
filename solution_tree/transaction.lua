-- mod-version:3
-- Small transaction helper: backups, atomic writes, moves and rollback.
local transaction = {}
local Transaction = {}
Transaction.__index = Transaction

function transaction.new()
  return setmetatable({ files = {}, moves = {} }, Transaction)
end

function Transaction:read(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local content = file:read("*a")
  file:close()
  return content
end

function Transaction:backup(path)
  if self.files[path] then return end
  local file = io.open(path, "rb")
  if file then
    local content = file:read("*a")
    file:close()
    self.files[path] = { exists = true, content = content }
  else
    self.files[path] = { exists = false }
  end
end

-- [Windows] os.rename() cannot replace an existing file, unlike POSIX.
-- Used by atomic writes and rollback so saving .sln/.csproj and restoring
-- backups works on every platform.
local IS_WINDOWS = package.config:sub(1, 1) == "\\"

local function rename_replace(from, to)
  local ok, err = os.rename(from, to)
  if ok then return true end

  if not IS_WINDOWS then return false, err end

  -- [Windows] Remove the old file and retry the rename.
  if not os.remove(to) then return false, err end
  return os.rename(from, to)
end

local function atomic_write(path, content)
  local tmp = path .. ".solution_tree.tmp"
  local file, err = io.open(tmp, "wb")
  if not file then return false, err end
  file:write(content)
  file:close()

  local ok, rename_err = rename_replace(tmp, path)
  if not ok then
    os.remove(tmp)
    return false, rename_err
  end
  return true
end

function Transaction:write(path, content)
  self:backup(path)
  return atomic_write(path, content)
end

function Transaction:move(source, target)
  local ok, err = os.rename(source, target)
  if not ok then return false, err end
  self.moves[#self.moves + 1] = { source = source, target = target }
  return true
end

function Transaction:rollback()
  for index = #self.moves, 1, -1 do
    local move = self.moves[index]
    -- [Windows] Destination may already exist; rename_replace handles it.
    rename_replace(move.target, move.source)
  end
  self.moves = {}

  for path, backup in pairs(self.files) do
    if backup.exists then
      atomic_write(path, backup.content)
    else
      os.remove(path)
    end
  end
  self.files = {}
end

function Transaction:commit()
  self.files = {}
  self.moves = {}
end

return transaction
