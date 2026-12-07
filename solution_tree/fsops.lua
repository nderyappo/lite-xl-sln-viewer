-- mod-version:3
-- Filesystem helpers and open-document path updates.
local core = require "core"
local model = require "plugins.solution_tree.model"

local fsops = {}

function fsops.move_path(source, target)
  local source_info = system.get_file_info(source)
  if not source_info then
    return false, "source does not exist"
  end
  if system.get_file_info(target) then
    return false, "target already exists"
  end

  local parent = model.dirname(target)
  local parent_info = parent and system.get_file_info(parent)
  if not parent_info or parent_info.type ~= "dir" then
    return false, "target folder does not exist"
  end

  local ok, err = os.rename(source, target)
  if not ok then
    return false, err or "cannot move path"
  end
  return true
end

function fsops.update_docs(source, target)
  for _, doc in ipairs(core.docs or {}) do
    local absolute = doc.abs_filename
    if absolute and (absolute == source or absolute:sub(1, #source + 1) == source .. "/") then
      local new_path = target .. absolute:sub(#source + 1)
      doc:set_filename(core.normalize_to_project_dir(new_path), new_path)
    end
  end
end

return fsops
