-- mod-version:3
-- Formatting-preserving updates of project item paths (.csproj/.fsproj).
local model = require "plugins.solution_tree.model"
local xml = require "plugins.solution_tree.xml"

local edit_project = {}

local PATH_ATTRS = {
  Include = true,
  Exclude = true,
  Remove = true,
  Update = true,
}

local function normalized_relative(value)
  local path = model.normalize_path(value or ""):gsub("^/+", "")
  return path
end

local function rewrite_value(value, old_rel, new_rel)
  local path = normalized_relative(value)
  local replacement

  if path == old_rel then
    replacement = new_rel
  elseif path:sub(1, #old_rel + 1) == old_rel .. "/" then
    replacement = new_rel .. path:sub(#old_rel + 1)
  else
    return nil
  end

  -- Keep the separator style used by the project file.
  if value:find("\\", 1, true) then
    replacement = replacement:gsub("/", "\\")
  end
  return replacement
end

---Rewrite item paths whose Include/Exclude/Remove/Update attribute points at
---`old_rel` or inside it. `old_rel` and `new_rel` are project-relative,
---normalized with forward slashes.
---@param text string
---@param old_rel string
---@param new_rel string
---@return string|nil new_text
---@return number changed
---@return string|nil error
function edit_project.move_include_text(text, old_rel, new_rel)
  old_rel = normalized_relative(old_rel)
  new_rel = normalized_relative(new_rel)
  if old_rel == "" or new_rel == "" then
    return text, 0
  end

  local document, parse_error = xml.parse(text)
  if not document then
    return nil, 0, parse_error
  end

  local edits = {}

  local function walk(node)
    for name, value in pairs(node.attrs or {}) do
      if PATH_ATTRS[name] then
        local replacement = rewrite_value(value, old_rel, new_rel)
        if replacement then
          local span = node.attr_spans and node.attr_spans[name]
          if span then
            edits[#edits + 1] = {
              start_pos = span.value_start,
              end_pos = span.value_end,
              text = replacement,
            }
          end
        end
      end
    end
    for _, child in ipairs(node.children or {}) do
      walk(child)
    end
  end
  walk(document)

  if #edits == 0 then
    return text, 0
  end

  table.sort(edits, function(a, b)
    return a.start_pos > b.start_pos
  end)
  for _, edit in ipairs(edits) do
    text = text:sub(1, edit.start_pos - 1) .. edit.text .. text:sub(edit.end_pos + 1)
  end
  return text, #edits
end

return edit_project
