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

---Check whether a file can be reordered relative to another file in the
---same folder of an F# project.
---@param source table
---@param target table
---@return boolean ok
---@return string|nil reason
function dnd.can_reorder(source, target)
  if not source or not target or source == target then
    return false, "choose another target"
  end
  if source.kind ~= "file" or target.kind ~= "file" then
    return false, "only files can be reordered"
  end
  if not source.abs_path or not target.abs_path then
    return false, "source has no filesystem path"
  end

  local source_project = find_project(source)
  local target_project = find_project(target)
  if not source_project or source_project ~= target_project then
    return false, "moving between different projects is not supported yet"
  end
  if source_project.project_kind ~= "fsproj" then
    return false, "reordering is supported only for F# projects"
  end
  -- Cross-folder drops are allowed: the file is physically moved into the
  -- target folder and inserted at the requested compile-order position.
  return true
end

---Check whether a drag from source to target can be applied.
---@param source table
---@param target table
---@param position string|nil "inside" (default), "before" or "after"
---@return boolean ok
---@return string|nil reason
function dnd.can_move(source, target, position)
  position = position or "inside"
  if position == "before" or position == "after" then
    return dnd.can_reorder(source, target)
  end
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

local function perform_reorder(source, target, position)
  local project = find_project(source)
  local target_project = find_project(target)
  if not project or not project.abs_path or project ~= target_project then
    return false, "project is not available"
  end
  if project.project_kind ~= "fsproj" then
    return false, "reordering is supported only for F# projects"
  end
  if not source.abs_path or not target.abs_path then
    return false, "cannot resolve item paths"
  end

  local project_dir = model.dirname(project.abs_path)
  local old_abs = source.abs_path
  local target_abs = target.abs_path
  local old_rel = model.relative_path(project_dir, old_abs)
  local target_rel = model.relative_path(project_dir, target_abs)
  if not old_rel or not target_rel
      or old_rel:sub(1, 3) == "../"
      or target_rel:sub(1, 3) == "../" then
    return false, "item is outside the project directory"
  end

  -- Reordering across folders also moves the file into the target folder.
  local target_dir = model.dirname(target_abs)
  local new_abs = model.join_path(target_dir, model.basename(old_abs))
  local new_rel = model.relative_path(project_dir, new_abs)
  if not new_rel or new_rel:sub(1, 3) == "../" then
    return false, "target is outside the project directory"
  end
  local moving = not model.path_equal(new_abs, old_abs)
  if moving then
    if model.path_equal(new_abs, target_abs) or system.get_file_info(new_abs) then
      return false, "target already exists"
    end
    local target_info = system.get_file_info(target_dir)
    if not target_info or target_info.type ~= "dir" then
      return false, "target folder does not exist"
    end
  end

  local file = io.open(project.abs_path, "rb")
  if not file then return false, "cannot read project file" end
  local text = file:read("*a")
  file:close()

  local new_text = text
  if moving then
    local moved_text, changed, move_err =
      edit_project.move_include_text(text, old_rel, new_rel)
    if not moved_text then
      return false, move_err or "cannot update project file"
    end
    if changed == 0 then
      return false, "source compile item not found in the project file"
    end
    new_text = moved_text
  end

  local reorder_source_rel = moving and new_rel or old_rel
  local reordered_text, reorder_err = edit_project.reorder_compile_text(
    new_text, reorder_source_rel, target_rel, position)
  if not reordered_text then
    return false, reorder_err or "cannot reorder compile items"
  end
  if reordered_text == text then
    return false, "item is already in this position"
  end

  local parsed_ok, parsed = pcall(xml.parse, reordered_text)
  if not parsed_ok or not parsed then
    return false, "edited project file is not valid XML"
  end

  local tx = transaction.new()
  tx:backup(project.abs_path)

  if moving then
    local moved, move_err = tx:move(old_abs, new_abs)
    if not moved then
      tx:rollback()
      return false, move_err or "cannot move path"
    end
  end

  local written, write_err = tx:write(project.abs_path, reordered_text)
  if not written then
    tx:rollback()
    return false, write_err or "cannot write project file"
  end

  tx:commit()
  if moving then
    fsops.update_docs(old_abs, new_abs)
  end

  return true, nil, {
    project = project,
    moved = moving,
    old_dir = model.dirname(old_abs),
    new_dir = target_dir,
    new_abs = new_abs,
  }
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
  return string.format('Move "%s" into "%s"?', source_name, target_name)
end

local function is_cross_folder_reorder(source, target)
  return source.abs_path and target.abs_path
    and not model.path_equal(model.dirname(source.abs_path), model.dirname(target.abs_path))
end

local function describe_reorder(source, target, position)
  if is_cross_folder_reorder(source, target) then
    return string.format('Move "%s" into "%s" and reorder %s "%s"?',
      source.name or "item",
      model.basename(model.dirname(target.abs_path)),
      position,
      target.name or "target")
  end
  return string.format('Reorder "%s" %s "%s"?',
    source.name or "item", position, target.name or "target")
end

---Validate, confirm and apply a drop. `position == "inside"` keeps the old
---move-into-folder behavior; `before`/`after` reorders F# compile items.
---@param source table
---@param target table
---@param position string|nil
---@param tree table
---@param opts table|nil { confirm = boolean, on_done = fun(ok, err) }
function dnd.request_drop(source, target, position, tree, opts)
  opts = opts or {}
  position = position or "inside"
  local reorder = position == "before" or position == "after"

  local ok, reason
  if reorder then
    ok, reason = dnd.can_reorder(source, target)
  else
    ok, reason = dnd.can_move(source, target)
  end
  if not ok then
    notify("!", style.warn, reason or "cannot drop item")
    return
  end
  if not tree then
    notify("!", style.warn, "no solution loaded")
    return
  end

  local function run()
    local done, err, detail
    if reorder then
      done, err, detail = perform_reorder(source, target, position)
    else
      done, err = dnd.perform_move(source, target, tree)
    end

    if done then
      notify("i", style.text,
        (reorder and "Reordered " or "Moved ") .. tostring(source.name or "item"))
    else
      notify("!", style.warn, err or (reorder and "reorder failed" or "move failed"))
    end
    if opts.on_done then
      opts.on_done(done, err, detail)
    end
  end

  if opts.confirm == false then
    run()
    return
  end

  local title = reorder
    and (is_cross_folder_reorder(source, target)
      and "Move and Reorder in Project" or "Reorder in Project")
    or "Move in Solution"
  local message = reorder
    and describe_reorder(source, target, position)
    or describe_move(source, target)
  local button = reorder and "Reorder" or "Move"

  core.nag_view:show(title, message, {
    { text = button, default_yes = true },
    { text = "Cancel", default_no = true },
  }, function(item)
    if item.text == button then
      run()
    end
  end)
end

---Validate, confirm and apply a move into a folder.
---@param source table
---@param target table
---@param tree table
---@param opts table|nil { confirm = boolean, on_done = fun(ok, err) }
function dnd.request_move(source, target, tree, opts)
  return dnd.request_drop(source, target, "inside", tree, opts)
end

return dnd
