-- mod-version:3
-- Parser for the XML-based .slnx solution format.
local model = require "plugins.solution_tree.model"
local xml = require "plugins.solution_tree.xml"

local parser = {}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function relative_to_tree(tree, path)
  path = model.normalize_path(trim(path or ""))
  if path == "" then return "" end
  if model.is_absolute_path(path) then
    local relative = model.relative_path(tree.dir, path)
    if relative then return relative end
  end
  return path
end

local function ensure_folder(tree, parent, raw_name)
  local name = trim(raw_name or ""):gsub("\\", "/")
  name = name:gsub("^/+", ""):gsub("/+$", "")
  if name == "" then return parent end

  local current = parent
  for segment in name:gmatch("[^/]+") do
    local part = trim(segment)
    if part ~= "" then
      local found
      for _, child in ipairs(current.children) do
        if child.kind == "folder"
            and child.name:lower() == part:lower() then
          found = child
          break
        end
      end
      if not found then
        local key = (current.key or "solution") .. "/" .. part
        found = model.add(tree, "folder", part, "", "Folder", key, current)
        tree.counts.folders = tree.counts.folders + 1
      end
      current = found
    end
  end
  return current
end

local function add_project(tree, parent, raw_path)
  local path = relative_to_tree(tree, raw_path)
  if path == "" then return end

  local key = "project:" .. path
  if tree.by_key[key] then return end

  local node = model.add(tree, "project",
    model.project_name_from_path(path), path,
    model.type_label_for_path(path), key, parent)
  node.project_path = path
  node.project_kind = model.project_kind_from_path(path)
  node.supported = node.project_kind ~= nil
  node.abs_path = model.join_path(tree.dir, path)
  node.expanded = false

  tree.by_key[key] = node
  tree.counts.projects = tree.counts.projects + 1
  return node
end

local function add_file(tree, parent, raw_path)
  local path = relative_to_tree(tree, raw_path)
  if path == "" then return end

  local key = "file:" .. path
  if tree.by_key[key] then return end

  local node = model.add(tree, "file", model.basename(path), path, "File", key, parent)
  node.abs_path = model.join_path(tree.dir, path)
  node.expanded = false

  tree.by_key[key] = node
  tree.counts.files = tree.counts.files + 1
  return node
end

local function walk(tree, parent, element)
  -- Match sln-viewer-go: folders first, then projects, then files.
  for _, child in ipairs(element.children) do
    if child.name == "Folder" then
      local folder = ensure_folder(tree, parent, child.attrs.Name)
      if folder and folder ~= parent and not folder.xml_element then
        folder.xml_element = child
      end
      walk(tree, folder, child)
    end
  end

  for _, child in ipairs(element.children) do
    if child.name == "Project" then
      local project = add_project(tree, parent, child.attrs.Path)
      if project then project.xml_element = child end
    end
  end

  for _, child in ipairs(element.children) do
    if child.name == "File" then
      local file = add_file(tree, parent, child.attrs.Path)
      if file then file.xml_element = child end
    end
  end
end

---Parse .slnx content.
---@param text string
---@param source_path string
---@return table|nil tree
---@return string|nil error
function parser.parse_text(text, source_path)
  text = text:gsub("^\239\187\191", "")

  local document, err = xml.parse(text)
  if not document then
    return nil, "cannot parse " .. tostring(source_path) .. ": " .. tostring(err)
  end
  if document.name ~= "Solution" then
    return nil, "expected <Solution> root in " .. tostring(source_path)
  end

  local tree = model.new_tree(source_path)
  tree.root.xml_element = document
  walk(tree, tree.root, document)

  if tree.counts.projects == 0 then
    return nil, "no projects found in " .. tostring(source_path)
  end

  model.sort(tree)
  return tree
end

---Parse a .slnx file from disk.
---@param path string
---@return table|nil tree
---@return string|nil error
function parser.parse(path)
  local file, err = io.open(path, "rb")
  if not file then
    return nil, "cannot read " .. tostring(path) .. ": " .. tostring(err)
  end
  local text = file:read("*a")
  file:close()
  return parser.parse_text(text, path)
end

return parser
