-- mod-version:3
-- Minimal tolerant XML parser for .slnx/.csproj/.fsproj files.
-- Produces a DOM with byte source spans so callers can later perform
-- formatting-preserving edits.
local xml = {}

local function decode_entities(value)
  if not value or not value:find("&", 1, true) then return value end

  local named = {
    amp = "&",
    lt = "<",
    gt = ">",
    quot = '"',
    apos = "'",
  }

  value = value:gsub("&#x(%x+);", function(hex)
    local code = tonumber(hex, 16)
    if not code then return "&#x" .. hex .. ";" end
    if utf8 and utf8.char then return utf8.char(code) end
    return string.char(code % 256)
  end)
  value = value:gsub("&#(%d+);", function(dec)
    local code = tonumber(dec, 10)
    if not code then return "&#" .. dec .. ";" end
    if utf8 and utf8.char then return utf8.char(code) end
    return string.char(code % 256)
  end)
  value = value:gsub("&(%a+);", function(name)
    return named[name] or ("&" .. name .. ";")
  end)
  return value
end

xml.decode_entities = decode_entities

---Parse XML text into a DOM.
---Each element has:
---  name, attrs, children, parent, text
---  start_pos, open_end_pos, close_start_pos, end_pos (1-based, inclusive)
---  attr_spans[name] = { value_start, value_end } (1-based, inclusive)
---@param text string
---@return table|nil root
---@return string|nil error
function xml.parse(text)
  if not text or text == "" then
    return nil, "empty XML document"
  end

  local length = #text
  local position = 1
  local root = nil
  local stack = {}

  local function current()
    return stack[#stack]
  end

  local function append_text(value)
    local node = current()
    if node then
      node.text = node.text .. value
    end
  end

  while position <= length do
    local tag_start = text:find("<", position, true)
    if not tag_start then
      append_text(decode_entities(text:sub(position)))
      break
    end

    if tag_start > position then
      append_text(decode_entities(text:sub(position, tag_start - 1)))
    end

    if text:sub(tag_start, tag_start + 3) == "<!--" then
      local close = text:find("-->", tag_start + 4, true)
      position = close and (close + 3) or length + 1

    elseif text:sub(tag_start, tag_start + 8) == "<![CDATA[" then
      local close = text:find("]]>", tag_start + 9, true)
      local content_end = close and (close - 1) or length
      append_text(text:sub(tag_start + 9, content_end))
      position = close and (close + 3) or length + 1

    elseif text:sub(tag_start, tag_start + 1) == "<?" then
      local close = text:find("?>", tag_start + 2, true)
      position = close and (close + 2) or length + 1

    elseif text:sub(tag_start, tag_start + 8) == "<!DOCTYPE" then
      local close = text:find(">", tag_start + 9, true)
      position = close and (close + 1) or length + 1

    elseif text:sub(tag_start, tag_start + 1) == "</" then
      local close = text:find(">", tag_start + 2, true)
      if not close then break end
      local name = text:sub(tag_start + 2, close - 1):match("^%s*([%w_%-%.:]+)")

      if name then
        local match_index
        for i = #stack, 1, -1 do
          if stack[i].name == name then
            match_index = i
            break
          end
        end
        if match_index then
          local node = stack[match_index]
          node.close_start_pos = tag_start
          node.end_pos = close
          for i = #stack, match_index, -1 do
            table.remove(stack)
          end
        end
      end
      position = close + 1

    else
      local name = text:match("^<([%w_%-%.:]+)", tag_start)
      if not name then
        -- Not a tag we understand; treat '<' as text.
        append_text("<")
        position = tag_start + 1
      else
        local node = {
          name = name,
          attrs = {},
          attr_spans = {},
          children = {},
          parent = current(),
          text = "",
          start_pos = tag_start,
        }
        local self_closing = false
        local cursor = tag_start + 1 + #name

        while cursor <= length do
          local char = text:sub(cursor, cursor)

          if char == ">" then
            node.open_end_pos = cursor
            node.end_pos = cursor
            cursor = cursor + 1
            break
          elseif char == "/" and text:sub(cursor + 1, cursor + 1) == ">" then
            node.open_end_pos = cursor + 1
            node.end_pos = cursor + 1
            self_closing = true
            cursor = cursor + 2
            break
          elseif char:match("%s") then
            cursor = cursor + 1
          else
            local attr_name = text:match("^[^%s=/>]+", cursor)
            if not attr_name or attr_name == "" then
              cursor = cursor + 1
            else
              cursor = cursor + #attr_name
              while cursor <= length and text:sub(cursor, cursor):match("%s") do
                cursor = cursor + 1
              end

              if text:sub(cursor, cursor) == "=" then
                cursor = cursor + 1
                while cursor <= length and text:sub(cursor, cursor):match("%s") do
                  cursor = cursor + 1
                end

                local quote = text:sub(cursor, cursor)
                local value, value_start, value_end

                if quote == '"' or quote == "'" then
                  value_start = cursor + 1
                  local close = text:find(quote, value_start, true)
                  if not close then close = length + 1 end
                  value_end = close - 1
                  value = text:sub(value_start, value_end)
                  cursor = close + 1
                else
                  value_start = cursor
                  while cursor <= length do
                    local c = text:sub(cursor, cursor)
                    if c:match("%s") or c == ">" then break end
                    if c == "/" and text:sub(cursor + 1, cursor + 1) == ">" then break end
                    cursor = cursor + 1
                  end
                  value_end = cursor - 1
                  value = text:sub(value_start, value_end)
                end

                node.attrs[attr_name] = decode_entities(value)
                if value_start <= value_end then
                  node.attr_spans[attr_name] = {
                    value_start = value_start,
                    value_end = value_end,
                  }
                end
              else
                node.attrs[attr_name] = attr_name
              end
            end
          end
        end

        node.self_closing = self_closing
        if node.open_end_pos == nil then
          node.open_end_pos = length
          node.end_pos = length
        end

        if node.parent then
          node.parent.children[#node.parent.children + 1] = node
        elseif not root then
          root = node
        else
          -- Multiple root elements: keep the first one as the document.
          node.parent = nil
        end

        if not self_closing then
          stack[#stack + 1] = node
        end
        position = cursor
      end
    end
  end

  if not root then
    return nil, "no root element"
  end

  -- Close any elements that were left open by a malformed document.
  for _, node in ipairs(stack) do
    node.end_pos = node.end_pos or length
  end

  return root
end

---Read and parse an XML file.
---@param path string
---@return table|nil root
---@return string|nil error
function xml.parse_file(path)
  local file, err = io.open(path, "rb")
  if not file then
    return nil, "cannot read " .. tostring(path) .. ": " .. tostring(err)
  end
  local text = file:read("*a")
  file:close()
  return xml.parse(text)
end

---First child element with the given name.
---@param node table
---@param name string
---@return table|nil
function xml.child(node, name)
  for _, child in ipairs(node.children or {}) do
    if child.name == name then return child end
  end
end

return xml
