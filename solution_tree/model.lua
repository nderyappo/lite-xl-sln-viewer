-- mod-version:3
-- Model helpers for the solution tree.
-- This module intentionally has no Lite XL dependencies so it can be tested
-- with a plain Lua interpreter. Functions that touch the filesystem use the
-- global `system` table only when called from inside Lite XL.
local model = {}

model.pathsep = package.config:sub(1, 1)

local KIND_ORDER = {
  solution = 0,
  folder = 1,
  project = 2,
  file = 3,
}
model.KIND_ORDER = KIND_ORDER

local SOLUTION_FOLDER_GUIDS = {
  ["2150E333-8FDC-42A3-9474-1A3956D46DE8"] = true,
  ["66A26720-8FB5-11D2-AA7E-00C04F688DDE"] = true,
}

local PROJECT_GUID_LABELS = {
  ["FAE04EC0-301F-11D3-BF4B-00C04F79EFBC"] = "C#",
  ["9A19103F-16F7-4668-BE54-9A1E7A4F7556"] = "C#",
  ["F2A71F9B-5D33-465A-A702-920D77279786"] = "F#",
}

local SUPPORTED_PROJECT_EXTS = {
  csproj = true,
  fsproj = true,
}

local SOLUTION_EXTS = {
  sln = true,
  slnx = true,
}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function split_root(path)
  local drive = path:match("^(%a:)/")
  if drive then
    return drive .. "/", path:sub(4)
  end
  if path:sub(1, 1) == "/" then
    return "/", path:sub(2)
  end
  return "", path
end

local function collapse_segments(rest, absolute)
  local segments = {}
  for segment in rest:gmatch("[^/]+") do
    if segment == "." or segment == "" then
      -- skip
    elseif segment == ".." then
      if #segments > 0 and segments[#segments] ~= ".." then
        table.remove(segments)
      elseif not absolute then
        segments[#segments + 1] = ".."
      end
    else
      segments[#segments + 1] = segment
    end
  end
  return segments
end

function model.normalize_path(path)
  if not path then return "" end
  path = trim(path):gsub("\\", "/")
  local root, rest = split_root(path)
  local absolute = root ~= ""
  local segments = collapse_segments(rest, absolute)
  local joined = table.concat(segments, "/")
  if root == "/" then
    return "/" .. joined
  elseif root ~= "" then
    return root .. joined
  end
  return joined ~= "" and joined or "."
end

function model.is_absolute_path(path)
  if not path then return false end
  path = path:gsub("\\", "/")
  return path:sub(1, 1) == "/" or path:match("^%a:/") ~= nil
end

function model.dirname(path)
  if not path then return nil end
  path = path:gsub("\\", "/")
  local dir = path:match("^(.*)/[^/]*$")
  if dir == nil then return "." end
  if dir == "" then return "/" end
  if dir:match("^%a:$") then return dir .. "/" end
  return dir
end

function model.basename(path)
  if not path then return "" end
  path = path:gsub("\\", "/")
  return path:match("[^/]+$") or path
end

function model.join_path(base, relative)
  if not relative or relative == "" then return base end
  if model.is_absolute_path(relative) then return model.normalize_path(relative) end
  if not base or base == "" then return model.normalize_path(relative) end
  return model.normalize_path(base .. "/" .. relative)
end

function model.relative_path(base, target)
  if not base or not target then return nil end
  local base_root, base_rest = split_root(model.normalize_path(base))
  local target_root, target_rest = split_root(model.normalize_path(target))
  if base_root ~= target_root then return nil end

  local base_segments = collapse_segments(base_rest, base_root ~= "")
  local target_segments = collapse_segments(target_rest, target_root ~= "")
  local i = 1
  while base_segments[i] and target_segments[i]
      and base_segments[i] == target_segments[i] do
    i = i + 1
  end

  local out = {}
  for j = i, #base_segments do
    out[#out + 1] = ".."
  end
  for j = i, #target_segments do
    out[#out + 1] = target_segments[j]
  end
  return #out > 0 and table.concat(out, "/") or "."
end

function model.project_name_from_path(path)
  local name = model.basename(path)
  return (name:gsub("%.[^.]*$", ""))
end

function model.project_kind_from_path(path)
  local ext = path and path:match("%.([^./\\]+)$")
  ext = ext and ext:lower() or nil
  if ext and SUPPORTED_PROJECT_EXTS[ext] then return ext end
  return nil
end

function model.type_label_for_path(path)
  local kind = model.project_kind_from_path(path)
  if kind == "csproj" then return "C#" end
  if kind == "fsproj" then return "F#" end
  local ext = path and path:match("%.([^./\\]+)$")
  return ext and ext:upper() or "Project"
end

function model.normalize_guid(raw)
  if not raw then return "" end
  return trim(raw):gsub('["{}]', ''):upper()
end

function model.is_solution_folder_guid(guid)
  return SOLUTION_FOLDER_GUIDS[model.normalize_guid(guid)] == true
end

function model.type_label_for_guid(guid, path)
  local normalized = model.normalize_guid(guid)
  return PROJECT_GUID_LABELS[normalized] or model.type_label_for_path(path)
end

function model.new_tree(source_path)
  source_path = model.normalize_path(source_path)
  local format = source_path:match("%.([^./\\]+)$")
  local tree = {
    source_path = source_path,
    dir = model.dirname(source_path),
    format = format and format:lower() or nil,
    counts = { projects = 0, folders = 0, files = 0 },
    by_key = {},
    next_id = 1,
  }
  tree.root = model.add(tree, "solution", model.basename(source_path), "", nil, "solution", nil)
  tree.root.expanded = true
  return tree
end

function model.add(tree, kind, name, path, type_label, key, parent)
  local node = {
    id = tree.next_id,
    key = key,
    kind = kind,
    name = name or "",
    path = path or "",
    type_label = type_label,
    parent = parent,
    children = {},
    expanded = kind == "solution" or kind == "folder",
    loaded = false,
  }
  tree.next_id = tree.next_id + 1
  if parent then
    parent.children[#parent.children + 1] = node
  end
  return node
end

local function kind_rank(kind)
  return KIND_ORDER[kind] or 99
end

local function sort_node(node)
  table.sort(node.children, function(a, b)
    local a_folder = a.kind == "folder"
    local b_folder = b.kind == "folder"
    if a_folder ~= b_folder then return a_folder end
    local a_rank, b_rank = kind_rank(a.kind), kind_rank(b.kind)
    if a_rank ~= b_rank then return a_rank < b_rank end
    return (a.name or ""):lower() < (b.name or ""):lower()
  end)
  for _, child in ipairs(node.children) do
    sort_node(child)
  end
end

function model.sort(tree)
  sort_node(tree.root)
end

function model.is_ancestor(node, candidate)
  local current = candidate
  while current do
    if current == node then return true end
    current = current.parent
  end
  return false
end

---Find solution files in a directory and its ancestors.
---Only the first directory that contains .sln files is used.
---@param start_dir string
---@return string[]
function model.find_solutions(start_dir)
  if not start_dir or not system or not system.list_dir then return {} end
  local dir = model.normalize_path(start_dir)

  while true do
    local entries = system.list_dir(dir)
    if entries then
      local found = {}
      for _, name in ipairs(entries) do
        local ext = name:match("%.([^./\\]+)$")
        if ext and SOLUTION_EXTS[ext:lower()] then
          found[#found + 1] = model.join_path(dir, name)
        end
      end
      if #found > 0 then
        table.sort(found, function(a, b)
          return a:lower() < b:lower()
        end)
        return found
      end
    end

    local parent = model.dirname(dir)
    if not parent or parent == dir or parent == "." then break end
    dir = parent
  end

  return {}
end

return model
