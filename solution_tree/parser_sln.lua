-- mod-version:3
-- Parser for classic Visual Studio solution files (.sln).
local model = require "plugins.solution_tree.model"

local parser = {}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function parse_project_line(line)
  return line:match(
    '^Project%s*%(%s*"([^"]+)"%s*%)%s*=%s*"([^"]*)"%s*,%s*"([^"]*)"%s*,%s*"([^"]*)"')
end

local function add_solution_item(tree, parent, name, path)
  path = model.normalize_path(path)
  if path == "" then return end
  if model.is_absolute_path(path) then
    local relative = model.relative_path(tree.dir, path)
    if relative then path = relative end
  end
  if parent.kind == "project" or parent.kind == "folder" then
    local key = "file:" .. (parent.key or "") .. ":" .. path
    if tree.by_key[key] then return end
    local node = model.add(tree, "file", name ~= "" and name or model.basename(path),
      path, "File", key, parent)
    node.abs_path = model.join_path(tree.dir, path)
    node.expanded = false
    tree.by_key[key] = node
    tree.counts.files = tree.counts.files + 1
  end
end

---Parse .sln content.
---@param text string
---@param source_path string
---@return table|nil tree
---@return string|nil error
function parser.parse_text(text, source_path)
  text = text:gsub("^\239\187\191", "")

  local tree = model.new_tree(source_path)
  local created = {}
  local nested = {}
  local in_nested = false
  local in_items = false
  local current = nil

  for raw_line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local line = trim(raw_line)

    if line:match("^Project%s*%(") then
      local type_guid, name, rel_path, guid = parse_project_line(line)
      if type_guid and guid then
        local key = model.normalize_guid(guid)
        if key ~= "" and not tree.by_key[key] then
          name = trim(name)
          rel_path = model.normalize_path(rel_path)
          if model.is_absolute_path(rel_path) then
            local relative = model.relative_path(tree.dir, rel_path)
            if relative then rel_path = relative end
          end

          local node
          if model.is_solution_folder_guid(type_guid) then
            node = model.add(tree, "folder",
              name ~= "" and name or model.basename(rel_path),
              "", "Folder", key, nil)
            tree.counts.folders = tree.counts.folders + 1
          else
            local label = model.type_label_for_guid(type_guid, rel_path)
            local display_name = name ~= "" and name or model.project_name_from_path(rel_path)
            node = model.add(tree, "project", display_name, rel_path, label, key, nil)
            node.project_path = rel_path
            node.project_kind = model.project_kind_from_path(rel_path)
            node.supported = node.project_kind ~= nil
            node.abs_path = model.join_path(tree.dir, rel_path)
            node.expanded = false
            tree.counts.projects = tree.counts.projects + 1
          end

          tree.by_key[key] = node
          created[#created + 1] = { node = node, key = key, folder = model.is_solution_folder_guid(type_guid) }
          current = node
        end
      end

    elseif line:match("^ProjectSection%s*%(%s*SolutionItems%s*%)") then
      in_items = true

    elseif line:match("^EndProjectSection") then
      in_items = false

    elseif line == "EndProject" then
      in_items = false
      current = nil

    elseif in_items and current then
      local item_path, item_name = line:match('^"(.-)"%s*=%s*"(.-)"$')
      if not item_path then
        -- Visual Studio writes most solution items unquoted.
        item_path, item_name = line:match("^(.-)%s*=%s*(.-)$")
      end
      if item_path then
        add_solution_item(tree, current, trim(item_name), trim(item_path))
      end

    elseif line:match("^GlobalSection%s*%(%s*NestedProjects%s*%)") then
      in_nested = true

    elseif in_nested and line:match("^EndGlobalSection") then
      in_nested = false

    elseif in_nested then
      local child, parent = line:match("^({[^}]*})%s*=%s*({[^}]*})$")
      if child and parent then
        local child_key = model.normalize_guid(child)
        local parent_key = model.normalize_guid(parent)
        if child_key ~= "" and parent_key ~= "" then
          nested[child_key] = parent_key
        end
      end
    end
  end

  if tree.counts.projects == 0 then
    return nil, "no projects found in " .. tostring(source_path)
  end

  for _, entry in ipairs(created) do
    local parent = tree.root
    local parent_key = nested[entry.key]
    if parent_key then
      local candidate = tree.by_key[parent_key]
      if candidate and candidate.kind == "folder"
          and not model.is_ancestor(entry.node, candidate) then
        parent = candidate
      end
    end
    entry.node.parent = parent
    parent.children[#parent.children + 1] = entry.node
  end

  model.sort(tree)
  return tree
end

---Parse a .sln file from disk.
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
