-- mod-version:3
-- Lazy project file tree and F# compile order.
-- No Lite XL dependencies: filesystem access goes through the global
-- `system` table, so this module is testable with a fake filesystem.
local model = require "plugins.solution_tree.model"
local xml = require "plugins.solution_tree.xml"

local project_files = {}

local next_id = 1

local function new_id()
  local id = next_id
  next_id = next_id + 1
  return id
end

local DEFAULT_SKIP_DIRS = {
  ["bin"] = true,
  ["obj"] = true,
  [".git"] = true,
  [".vs"] = true,
  ["node_modules"] = true,
  [".idea"] = true,
}

local DEFAULT_SKIP_FILES = {
  [".DS_Store"] = true,
}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function config_skip_dirs(config)
  local map = {}
  if config and config.skip_dirs then
    for _, name in ipairs(config.skip_dirs) do
      map[name:lower()] = true
    end
  end
  return map
end

local function skip_dir(name, extra)
  local lower = name:lower()
  return DEFAULT_SKIP_DIRS[lower] == true or extra[lower] == true
end

local function is_project_node(node)
  return node and node.kind == "project"
end

local function find_project(node)
  local current = node
  while current do
    if is_project_node(current) then return current end
    current = current.parent
  end
  return nil
end

local function add_include(include, project_dir, order, seen)
  include = trim(include or "")
  if include == "" or include:find("[*?$]") then return end

  local absolute = include:gsub("\\", "/")
  if not model.is_absolute_path(absolute) then
    absolute = model.join_path(project_dir, absolute)
  else
    absolute = model.normalize_path(absolute)
  end

  if not seen[absolute] then
    seen[absolute] = true
    order[#order + 1] = absolute
  end
end

---Parse the <Compile Include="..."> order from an .fsproj text.
---Returns absolute normalized paths in document order.
---@param text string
---@param project_dir string
---@return string[]
function project_files.fsharp_compile_order_text(text, project_dir)
  local order, seen = {}, {}

  local document = xml.parse(text)
  if document then
    local function walk(node)
      if node.name == "Compile" and node.attrs and node.attrs.Include then
        add_include(node.attrs.Include, project_dir, order, seen)
      end
      for _, child in ipairs(node.children or {}) do
        walk(child)
      end
    end
    walk(document)
    return order
  end

  -- Fallback for malformed XML: a tolerant tag scan.
  text = text:gsub("<!%-%-.-%-%->", "")
  for attrs in text:gmatch("<Compile%s+([^>]*)>") do
    local include = attrs:match('Include%s*=%s*"([^"]*)"')
      or attrs:match("Include%s*=%s*'([^']*)'")
    if include then
      add_include(include, project_dir, order, seen)
    end
  end
  return order
end

---Read the <Compile Include="..."> order from an .fsproj file.
---@param project_path string
---@return string[]
function project_files.fsharp_compile_order(project_path)
  local file = io.open(project_path, "rb")
  if not file then return {} end
  local text = file:read("*a")
  file:close()
  return project_files.fsharp_compile_order_text(text, model.dirname(project_path))
end

---Build the rank maps for a project, from an explicit compile order.
---Files get their 1-based position; folders get the minimum rank of any
---ordered file inside them.
---@param project table
---@param order string[]
function project_files.set_compile_order(project, order)
  local project_dir = model.dirname(project.abs_path)
  local file_rank, folder_rank = {}, {}

  for rank, path in ipairs(order or {}) do
    local absolute = model.normalize_path(path)
    file_rank[absolute] = file_rank[absolute] or rank

    local dir = model.dirname(absolute)
    while dir do
      if model.path_equal(dir, project_dir) then
        folder_rank[dir] = math.min(folder_rank[dir] or rank, rank)
        break
      end
      -- [Windows] path_under ignores case there; on POSIX it is exact.
      if not model.path_under(dir, project_dir) then
        break
      end
      folder_rank[dir] = math.min(folder_rank[dir] or rank, rank)
      local parent = model.dirname(dir)
      if not parent or parent == dir then break end
      dir = parent
    end
  end

  project._compile_rank = file_rank
  project._folder_rank = folder_rank
  project._compile_order = order
end

local function ensure_project_context(project)
  if not project or project.project_kind ~= "fsproj" then return end
  if project._compile_rank then return end
  local order = project._compile_order
    or project_files.fsharp_compile_order(project.abs_path)
  project_files.set_compile_order(project, order)
end

local function rank_of(node, project)
  if not project then return 0 end
  if node.kind == "folder" then
    return (project._folder_rank or {})[node.abs_path] or 0
  end
  return (project._compile_rank or {})[node.abs_path] or 0
end

---Sort entries with folders first, or by F# compile order when present.
---@param nodes table[]
---@param project table|nil
function project_files.sort_nodes(nodes, project)
  table.sort(nodes, function(a, b)
    local a_rank, b_rank = rank_of(a, project), rank_of(b, project)
    if (a_rank > 0) ~= (b_rank > 0) then
      return a_rank > 0
    end
    if a_rank > 0 and b_rank > 0 and a_rank ~= b_rank then
      return a_rank < b_rank
    end
    local a_folder, b_folder = a.kind == "folder", b.kind == "folder"
    if a_folder ~= b_folder then return a_folder end
    return (a.name or ""):lower() < (b.name or ""):lower()
  end)
end

local function list_entries(dir, context, extra_skip)
  if not system or not system.list_dir then return {} end
  local names = system.list_dir(dir) or {}
  local entries = {}

  for _, name in ipairs(names) do
    if not DEFAULT_SKIP_FILES[name] then
      local path = model.join_path(dir, name)
      local info = system.get_file_info(path)
      if info then
        if info.type == "dir" then
          if not skip_dir(name, extra_skip) then
            entries[#entries + 1] = {
              name = name,
              abs_path = path,
              kind = "folder",
            }
          end
        else
          entries[#entries + 1] = {
            name = name,
            abs_path = path,
            kind = "file",
          }
        end
      end
    end
  end
  return entries
end

local function merge_children(parent, entries, project, project_dir, extra_skip)
  local previous = {}
  for _, child in ipairs(parent.children or {}) do
    if child.abs_path then previous[child.abs_path] = child end
  end

  local children = {}
  for _, entry in ipairs(entries) do
    local node = previous[entry.abs_path]
    if node and node.kind == entry.kind then
      node.name = entry.name
      node.abs_path = entry.abs_path
      node.parent = parent
      node.rel_path = model.relative_path(project_dir, entry.abs_path) or entry.abs_path
      node.path = node.rel_path
    else
      local relative = model.relative_path(project_dir, entry.abs_path) or entry.abs_path
      node = {
        id = new_id(),
        kind = entry.kind,
        name = entry.name,
        abs_path = entry.abs_path,
        rel_path = relative,
        path = relative,
        parent = parent,
        children = {},
        expanded = false,
        loaded = false,
      }
    end
    children[#children + 1] = node
  end

  project_files.sort_nodes(children, project)
  parent.children = children
end

---Lazily load the children of a project or folder node.
---@param node table
---@param config table|nil
---@return boolean loaded
function project_files.ensure_loaded(node, config)
  if not node or node.loaded then return false end

  local project = find_project(node)
  if not project or not project.supported or not project.abs_path then
    node.loaded = true
    return false
  end

  ensure_project_context(project)
  local extra_skip = config_skip_dirs(config)

  local dir
  if node.kind == "project" then
    dir = model.dirname(node.abs_path)
  elseif node.kind == "folder" then
    dir = node.abs_path
  else
    node.loaded = true
    return false
  end

  if not dir then
    node.loaded = true
    return false
  end

  local project_dir = model.dirname(project.abs_path)
  local entries = list_entries(dir, project, extra_skip)
  merge_children(node, entries, project, project_dir, extra_skip)
  node.loaded = true
  return true
end

---Refresh an already loaded project or folder node, preserving expansion
---state by absolute path.
---@param node table
---@param config table|nil
function project_files.reload(node, config)
  if not node then return end
  if node.kind == "project" then
    node._compile_rank = nil
    node._folder_rank = nil
    node._compile_order = nil
  end
  node.loaded = false
  project_files.ensure_loaded(node, config)
end

---Re-read the F# compile order and re-sort already loaded nodes in memory.
---Used after a drag reorder so the whole solution does not need to be
---reparsed and rescanned from disk.
---@param project table
---@return boolean refreshed
function project_files.refresh_compile_order(project)
  if not project or project.project_kind ~= "fsproj" or not project.abs_path then
    return false
  end
  if not system or not system.get_file_info or not system.get_file_info(project.abs_path) then
    return false
  end

  local order = project_files.fsharp_compile_order(project.abs_path)
  if #order == 0 then return false end
  project_files.set_compile_order(project, order)

  local function resort(node)
    if not node.children or #node.children == 0 then return end
    project_files.sort_nodes(node.children, project)
    for _, child in ipairs(node.children) do
      resort(child)
    end
  end
  resort(project)

  return true
end

return project_files
