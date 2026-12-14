-- mod-version:3
-- Formatting-preserving updates of project item paths (.csproj/.fsproj).
local model = require "plugins.solution_tree.model"
local xml = require "plugins.solution_tree.xml"

local edit_project = {}

-- [Windows] Project-relative paths are case-insensitive on Windows.
local IS_WINDOWS = package.config:sub(1, 1) == "\\"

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

local function same_relative(a, b)
  a, b = normalized_relative(a), normalized_relative(b)
  if IS_WINDOWS then return a:lower() == b:lower() end
  return a == b
end

local function line_start(text, position)
  local start = position
  while start > 1 do
    local char = text:sub(start - 1, start - 1)
    if char == "\n" or char == "\r" then break end
    start = start - 1
  end
  return start
end

---Index of the newline character ending the line, or #text + 1.
local function line_end(text, position)
  local stop = position
  while stop <= #text do
    local char = text:sub(stop, stop)
    if char == "\n" or char == "\r" then return stop end
    stop = stop + 1
  end
  return #text + 1
end

---Index just after the end-of-line sequence.
local function line_after(text, position)
  local stop = line_end(text, position)
  if stop > #text then return #text + 1 end
  if text:sub(stop, stop + 1) == "\r\n" then return stop + 2 end
  return stop + 1
end

local function line_indent(text, position)
  local start = line_start(text, position)
  return text:sub(start, position - 1):match("^[ \t]*") or ""
end

---True when the element occupies its own line (only whitespace around it).
local function is_standalone(text, node)
  local first = line_start(text, node.start_pos)
  local last = line_end(text, node.end_pos)
  local prefix = text:sub(first, node.start_pos - 1)
  local suffix = text:sub(node.end_pos + 1, last - 1)
  return prefix:match("^[ \t]*$") ~= nil and suffix:match("^[ \t]*$") ~= nil
end

local function preferred_eol(text)
  if text:find("\r\n", 1, true) then return "\r\n" end
  return "\n"
end

local function apply_edits(text, edits)
  table.sort(edits, function(a, b)
    return a.start_pos > b.start_pos
  end)
  for _, edit in ipairs(edits) do
    text = text:sub(1, edit.start_pos - 1)
      .. (edit.text or "")
      .. text:sub(edit.end_pos + 1)
  end
  return text
end

local function rewrite_value(value, old_rel, new_rel)
  local path = normalized_relative(value)
  local compare_path, compare_old = path, old_rel
  -- [Windows] Project paths are case-insensitive there.
  if IS_WINDOWS then
    compare_path, compare_old = path:lower(), old_rel:lower()
  end

  local replacement
  if compare_path == compare_old then
    replacement = new_rel
  elseif compare_path:sub(1, #compare_old + 1) == compare_old .. "/" then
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

local function collect_compile_nodes(root)
  local nodes = {}
  local function walk(node)
    if node.name == "Compile" and node.attrs and node.attrs.Include then
      nodes[#nodes + 1] = node
    end
    for _, child in ipairs(node.children or {}) do
      walk(child)
    end
  end
  walk(root)
  return nodes
end

---Move a <Compile Include="..."> item before/after another one.
---Compile order in F# is the document order of these elements, so this also
---works when the items live in different <ItemGroup>s: the element is moved
---between groups to keep the requested global order.
---@param text string
---@param source_rel string project-relative, "/" normalized
---@param target_rel string project-relative, "/" normalized
---@param position "before"|"after"
---@return string|nil new_text
---@return string|nil error
function edit_project.reorder_compile_text(text, source_rel, target_rel, position)
  if position ~= "before" and position ~= "after" then
    return nil, "invalid reorder position"
  end

  source_rel = normalized_relative(source_rel)
  target_rel = normalized_relative(target_rel)
  if source_rel == "" or target_rel == "" then
    return nil, "empty compile item path"
  end

  local document, parse_error = xml.parse(text)
  if not document then
    return nil, parse_error
  end

  local source_nodes, target_nodes = {}, {}
  for _, node in ipairs(collect_compile_nodes(document)) do
    local rel = node.attrs.Include
    if same_relative(rel, source_rel) then
      source_nodes[#source_nodes + 1] = node
    end
    if same_relative(rel, target_rel) then
      target_nodes[#target_nodes + 1] = node
    end
  end

  if #source_nodes == 0 then
    return nil, "source compile item not found in the project file"
  end
  if #target_nodes == 0 then
    return nil, "target compile item not found in the project file"
  end
  if #source_nodes > 1 or #target_nodes > 1 then
    return nil, "ambiguous compile items in the project file"
  end

  local source, target = source_nodes[1], target_nodes[1]
  if source == target then
    return nil, "cannot reorder an item relative to itself"
  end
  if not is_standalone(text, source) or not is_standalone(text, target) then
    return nil, "compile items must be on separate lines"
  end

  local source_line_start = line_start(text, source.start_pos)
  local source_line_after = line_after(text, source.end_pos)
  local target_line_start = line_start(text, target.start_pos)
  local target_line_after = line_after(text, target.end_pos)

  -- Already in the requested position: nothing to do.
  if position == "before" and source_line_after == target_line_start then
    return text
  end
  if position == "after" and target_line_after == source_line_start then
    return text
  end

  local raw = text:sub(source.start_pos, source.end_pos)
  local indent = line_indent(text, target.start_pos)
  local eol = preferred_eol(text)

  local edits = {
    {
      start_pos = source_line_start,
      end_pos = source_line_after - 1,
      text = "",
    },
  }

  if position == "before" then
    edits[#edits + 1] = {
      start_pos = target_line_start,
      end_pos = target_line_start - 1,
      text = indent .. raw .. eol,
    }
  else
    local insert_pos = target_line_after
    local insertion = indent .. raw .. eol
    if insert_pos > #text
        and text:sub(-1) ~= "\n" and text:sub(-1) ~= "\r" then
      insertion = eol .. indent .. raw
    end
    edits[#edits + 1] = {
      start_pos = insert_pos,
      end_pos = insert_pos - 1,
      text = insertion,
    }
  end

  return apply_edits(text, edits)
end

return edit_project
