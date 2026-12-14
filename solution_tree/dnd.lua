-- mod-version:3
-- Drag & drop operations: move items inside the solution tree and persist
-- the changes in .sln/.slnx/.csproj/.fsproj.
local core = require "core"
local style = require "core.style"
local model = require "plugins.solution_tree.model"
local edit_project = require "plugins.solution_tree.edit_project"
local edit_sln = require "plugins.solution_tree.edit_sln"
local edit_slnx = require "plugins.solution_tree.edit_slnx"
local fsops = require "plugins.solution_tree.fsops"
local transaction = require "plugins.solution_tree.transaction"
local parser_sln = require "plugins.solution_tree.parser_sln"
local parser_slnx = require "plugins.solution_tree.parser_slnx"
local xml = require "plugins.solution_tree.xml"

local dnd = {}

local parsers = {
  sln = parser_sln,
  slnx = parser_slnx,
}

local function find_project(node)
  local current = node
  while current do
    if current.kind == "project" then return current end
    current = current.parent
  end
end

local function is_solution_folder(node)
  return node and node.kind == "folder" and not node.abs_path
end

local function is_real_folder(node)
  return node and node.kind == "folder" and node.abs_path ~= nil
end

local function notify(icon, color, text)
  if core.status_view then
    core.status_view:show_message(icon, color, text)
  end
end

---Check whether a drag from source to target can be applied.
---@param source table
---@param target table
---@return boolean ok
---@return string|nil reason
function dnd.can_move(source, target)
  if not source or not target or source == target then
    return false, "choose another target"
  end
  if source.kind == "solution" then
    return false, "the solution itself cannot be moved"
  end
  if model.is_ancestor(source, target) then
    return false, "cannot move a folder into itself"
  end

  if source.kind == "project" or is_solution_folder(source) then
    if target == source.parent then
      return false, "item is already in this solution folder"
    end
    if target.kind == "solution" then return true end
    if is_solution_folder(target) then return true end
    return false, "projects can only be moved between solution folders"
  end

  if source.kind == "file" or is_real_folder(source) then
    if target.kind ~= "project" and not is_real_folder(target) then
      return false, "files can only be moved into a project folder"
    end
    if not source.abs_path then
      return false, "source has no filesystem path"
    end

    local target_dir = target.kind == "project"
      and model.dirname(target.abs_path) or target.abs_path
    if model.path_equal(target_dir, model.dirname(source.abs_path)) then
      return false, "item is already in this folder"
    end

    local source_project = find_project(source)
    local target_project = target.kind == "project" and target or find_project(target)
    if not source_project or not source_project.supported then
      return false, "source project type is not supported"
    end
    if not target_project or target_project ~= source_project then
      return false, "moving between different projects is not supported yet"
    end
    return true
  end

  return false, "unsupported item"
end

local function solution_move_text(tree, source, target)
  local file = io.open(tree.source_path, "rb")
  if not file then return nil, nil, "cannot read solution file" end
  local text = file:read("*a")
  file:close()

  local new_text, err
  if tree.format == "sln" then
    local target_guid = target.kind == "folder" and target.key or nil
    new_text, err = edit_sln.move_text(text, source.key, target_guid)
  elseif tree.format == "slnx" then
    new_text, err = edit_slnx.move_element_text(text,
      source.xml_element, target.xml_element)
  else
    return nil, text, "unsupported solution format"
  end

  if not new_text then return nil, text, err end
  if new_text == text then return nil, text, "nothing to move" end

  local parser = parsers[tree.format]
  local parsed_ok, parsed = pcall(parser.parse_text, new_text, tree.source_path)
  if not parsed_ok or not parsed then
    return nil, text, "edited solution is not valid"
  end

  return new_text, text
end

local function perform_solution_move(source, target, tree)
  local new_text, old_text, err = solution_move_text(tree, source, target)
  if not new_text then return false, err end

  local tx = transaction.new()
  tx:backup(tree.source_path)
  local written, write_err = tx:write(tree.source_path, new_text)
  if not written then
    tx:rollback()
    return false, write_err or "cannot write solution file"
  end

  -- If the write succeeded but the file is no longer parseable, restore it.
  local parser = parsers[tree.format]
  local parsed_ok, parsed = pcall(parser.parse_text, new_text, tree.source_path)
  if not parsed_ok or not parsed then
    tx:rollback()
    return false, "edited solution is not valid"
  end

  tx:commit()
  return true
end

local function perform_real_move(source, target)
  local project = find_project(source)
  if not project or not project.supported then
    return false, "project type is not supported"
  end

  local old_abs = source.abs_path
  local target_dir
  if target.kind == "project" then
    target_dir = model.dirname(target.abs_path)
  else
    target_dir = target.abs_path
  end
  if not old_abs or not target_dir then
    return false, "cannot resolve paths"
  end

  local new_abs = model.join_path(target_dir, model.basename(old_abs))
  if model.path_equal(new_abs, old_abs) then
    return false, "item is already in this folder"
  end
  if system.get_file_info(new_abs) then
    return false, "target already exists"
  end
  local target_info = system.get_file_info(target_dir)
  if not target_info or target_info.type ~= "dir" then
    return false, "target folder does not exist"
  end

  local project_file = project.abs_path
  local project_dir = model.dirname(project_file)
  local old_rel = model.relative_path(project_dir, old_abs)
  local new_rel = model.relative_path(project_dir, new_abs)
  if not old_rel or not new_rel
      or old_rel:sub(1, 3) == "../"
      or new_rel:sub(1, 3) == "../" then
    return false, "item is outside the project directory"
  end

  local file = io.open(project_file, "rb")
  if not file then return false, "cannot read project file" end
  local text = file:read("*a")
  file:close()

  local new_text, changed, edit_err = edit_project.move_include_text(text, old_rel, new_rel)
  if not new_text then
    return false, edit_err or "cannot update project file"
  end

  if changed > 0 then
    local parsed_ok, parsed = pcall(xml.parse, new_text)
    if not parsed_ok or not parsed then
      return false, "edited project file is not valid XML"
    end
  end

  local tx = transaction.new()
  tx:backup(project_file)

  local moved, move_err = tx:move(old_abs, new_abs)
  if not moved then
    tx:rollback()
    return false, move_err or "cannot move path"
  end

  if changed > 0 then
    local written, write_err = tx:write(project_file, new_text)
    if not written then
      tx:rollback()
      return false, write_err or "cannot write project file"
    end
  end

  tx:commit()
  fsops.update_docs(old_abs, new_abs)
  return true
end

---Apply a move without asking for confirmation.
---@param source table
---@param target table
---@param tree table
---@return boolean ok
---@return string|nil error
function dnd.perform_move(source, target, tree)
  local ok, reason = dnd.can_move(source, target)
  if not ok then return false, reason end

  if source.kind == "project" or is_solution_folder(source) then
    return perform_solution_move(source, target, tree)
  end
  return perform_real_move(source, target)
end

local function describe_move(source, target)
  local source_name = source.name or "item"
  local target_name = target.name or "target"
  if source.kind == "project" or is_solution_folder(source) then
    return string.format('Move "%s" into "%s"?', source_name, target_name)
  end
  return string.format('Move "%s" into "%s"?', source_name, target_name)
end

---Validate, confirm and apply a move.
---@param source table
---@param target table
---@param tree table
---@param opts table|nil { confirm = boolean, on_done = fun(ok, err) }
function dnd.request_move(source, target, tree, opts)
  opts = opts or {}
  local ok, reason = dnd.can_move(source, target)
  if not ok then
    notify("!", style.warn, reason or "cannot move item")
    return
  end
  if not tree then
    notify("!", style.warn, "no solution loaded")
    return
  end

  local function run()
    local moved, err = dnd.perform_move(source, target, tree)
    if moved then
      notify("i", style.text, "Moved " .. tostring(source.name or "item"))
    else
      notify("!", style.warn, err or "move failed")
    end
    if opts.on_done then
      opts.on_done(moved, err)
    end
  end

  if opts.confirm == false then
    run()
    return
  end

  core.nag_view:show("Move in Solution", describe_move(source, target), {
    { text = "Move", default_yes = true },
    { text = "Cancel", default_no = true },
  }, function(item)
    if item.text == "Move" then
      run()
    end
  end)
end

return dnd
