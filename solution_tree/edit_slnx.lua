-- mod-version:3
-- Minimal, formatting-preserving element moves for .slnx files.
local edit_slnx = {}

local function line_start(text, position)
  local start = position
  while start > 1 do
    local char = text:sub(start - 1, start - 1)
    if char == "\n" or char == "\r" then break end
    start = start - 1
  end
  return start
end

local function line_indent(text, position)
  local start = line_start(text, position)
  return text:sub(start, position - 1):match("^[ \t]*") or ""
end

local function apply_edits(text, edits)
  table.sort(edits, function(a, b)
    return a.start_pos > b.start_pos
  end)

  for _, edit in ipairs(edits) do
    local before = text:sub(1, edit.start_pos - 1)
    local after = text:sub(edit.end_pos + 1)
    text = before .. (edit.text or "") .. after
  end
  return text
end

---Move an XML element (Project/File/Folder) into another folder or the
---solution root. Elements come from xml.parse() and carry source spans.
---@param text string
---@param source table
---@param target table
---@return string|nil new_text
---@return string|nil error
function edit_slnx.move_element_text(text, source, target)
  if not source or not target then
    return nil, "missing XML element"
  end
  if source == target then
    return nil, "cannot move an element into itself"
  end
  if target.start_pos >= source.start_pos and target.end_pos <= source.end_pos then
    return nil, "cannot move an element into its own child"
  end
  if source.start_pos < 1 or source.end_pos > #text then
    return nil, "source span is outside the document"
  end

  local raw = text:sub(source.start_pos, source.end_pos)

  local remove_start = line_start(text, source.start_pos)
  local remove_end = source.end_pos
  while remove_end < #text do
    local char = text:sub(remove_end + 1, remove_end + 1)
    if char == " " or char == "\t" then
      remove_end = remove_end + 1
    else
      break
    end
  end
  if text:sub(remove_end + 1, remove_end + 2) == "\r\n" then
    remove_end = remove_end + 2
  elseif text:sub(remove_end + 1, remove_end + 1) == "\n" then
    remove_end = remove_end + 1
  end

  local edits = {
    { start_pos = remove_start, end_pos = remove_end, text = "" },
  }

  if target.self_closing then
    local open = text:sub(target.start_pos, target.open_end_pos)
    local open_tag = open:gsub("/%s*>$", ">")
    local target_indent = line_indent(text, target.start_pos)
    local child_indent = target_indent .. "  "
    local replacement = open_tag .. "\n"
      .. child_indent .. raw .. "\n"
      .. target_indent .. "</" .. target.name .. ">"

    edits[#edits + 1] = {
      start_pos = target.start_pos,
      end_pos = target.end_pos,
      text = replacement,
    }
  else
    if not target.close_start_pos then
      return nil, "target folder has no closing tag"
    end

    local insert_pos = line_start(text, target.close_start_pos)
    local target_indent = line_indent(text, target.close_start_pos)
    local child_indent = target_indent .. "  "
    local insertion = child_indent .. raw .. "\n"

    edits[#edits + 1] = {
      start_pos = insert_pos,
      end_pos = insert_pos - 1,
      text = insertion,
    }
  end

  return apply_edits(text, edits)
end

return edit_slnx
