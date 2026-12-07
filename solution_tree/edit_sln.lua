-- mod-version:3
-- Minimal, formatting-preserving edits for classic .sln files.
local model = require "plugins.solution_tree.model"

local edit_sln = {}

local function braced(guid)
  return "{" .. model.normalize_guid(guid) .. "}"
end

local function split_lines(text)
  local lines = {}
  local position = 1
  while position <= #text do
    local newline = text:find("\n", position, true)
    if newline then
      local line = text:sub(position, newline - 1)
      if line:sub(-1) == "\r" then line = line:sub(1, -2) end
      lines[#lines + 1] = line
      position = newline + 1
    else
      lines[#lines + 1] = text:sub(position)
      position = #text + 1
    end
  end
  return lines, text:sub(-1) == "\n"
end

local function find_nested_section(lines)
  local start_index, end_index
  for index, line in ipairs(lines) do
    if not start_index and line:match("^%s*GlobalSection%s*%(%s*NestedProjects%s*%)") then
      start_index = index
    elseif start_index and line:match("^%s*EndGlobalSection") then
      end_index = index
      break
    end
  end
  return start_index, end_index
end

local function mapping_indent(lines, start_index, end_index)
  for index = start_index + 1, (end_index or #lines) - 1 do
    local indent = lines[index]:match("^(%s*){[^}]*}%s*=")
    if indent and indent ~= "" then return indent end
  end
  return "\t\t"
end

local function remove_source_mapping(lines, source_guid)
  local result = {}
  for _, line in ipairs(lines) do
    local child = line:match("^%s*({[^}]*})%s*=")
    if child and model.normalize_guid(child) == source_guid then
      -- remove mapping for this project/folder
    else
      result[#result + 1] = line
    end
  end
  return result
end

---Move a project or solution folder to another solution folder.
---`target_guid` is nil for the solution root.
---@param text string
---@param source_guid string
---@param target_guid string|nil
---@return string|nil new_text
---@return string|nil error
function edit_sln.move_text(text, source_guid, target_guid)
  source_guid = model.normalize_guid(source_guid)
  target_guid = target_guid and model.normalize_guid(target_guid) or nil

  if source_guid == "" then
    return nil, "invalid source GUID"
  end
  if target_guid and target_guid == source_guid then
    return nil, "cannot move a folder into itself"
  end

  local eol = text:find("\r\n", 1, true) and "\r\n" or "\n"
  local lines, trailing_eol = split_lines(text)
  lines = remove_source_mapping(lines, source_guid)

  if target_guid then
    local start_index, end_index = find_nested_section(lines)
    local mapping = braced(source_guid) .. " = " .. braced(target_guid)

    if start_index and end_index then
      local indent = mapping_indent(lines, start_index, end_index)
      table.insert(lines, end_index, indent .. mapping)

    elseif start_index then
      return nil, "malformed NestedProjects section"

    else
      local end_global
      for index = #lines, 1, -1 do
        if lines[index]:match("^%s*EndGlobal%s*$") then
          end_global = index
          break
        end
      end
      if not end_global then
        return nil, "cannot find EndGlobal in .sln"
      end

      local inserted = {
        "\tGlobalSection(NestedProjects) = preSolution",
        "\t\t" .. mapping,
        "\tEndGlobalSection",
      }
      for offset = #inserted, 1, -1 do
        table.insert(lines, end_global, inserted[offset])
      end
    end
  end

  local result = table.concat(lines, eol)
  if trailing_eol then result = result .. eol end
  return result
end

return edit_sln
