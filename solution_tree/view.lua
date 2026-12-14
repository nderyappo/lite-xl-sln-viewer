-- mod-version:3
-- SolutionView: a virtual tree view for solution files (.sln/.slnx).
-- M1: rendering / selection / basic interaction over an in-memory tree.
local core = require "core"
local common = require "core.common"
local style = require "core.style"
local View = require "core.view"

local SolutionView = View:extend()

function SolutionView:__tostring() return "SolutionView" end

function SolutionView:new()
  SolutionView.super.new(self)
  self.scrollable = true
  self.visible = true
  self.root = nil
  self.rows = {}
  self.selected = nil
  self.hovered = nil
  self.empty_title = "Solution Tree"
  self.empty_message = "No solution loaded"
  self.tooltips = true
  self.cursor_pos = { x = 0, y = 0 }
  self.target_size = 220 * SCALE
  self.treeview = nil
  self.loader = nil
  self.on_change = nil
  self.can_drop = nil
  self.on_drop = nil
  self.open_on_single_click = true
  self.drag = nil
  self.drop_target = nil
  self.drop_position = nil
  self.drag_threshold = 5 * SCALE
  self.item_icon_width = 0
  self.item_text_spacing = 0
end

function SolutionView:notify_change()
  if self.on_change then
    self.on_change(self)
  end
end

local function is_branch(node)
  return node and node.children and #node.children > 0
end

local function is_expandable(node)
  if not node then return false end
  if is_branch(node) then return true end
  if node.kind == "project" and node.supported then return true end
  if node.kind == "folder" and not node.loaded then return true end
  return false
end

local function is_container(node)
  return node and (node.kind == "solution" or node.kind == "folder" or node.kind == "project")
end

function SolutionView:set_root(root)
  self.root = root
  self:update_hover(nil)
  self:rebuild_rows()
  if self.selected then
    local found = false
    for _, row in ipairs(self.rows) do
      if row.node == self.selected then
        found = true
        break
      end
    end
    if not found then self.selected = nil end
  end
end

function SolutionView:rebuild_rows()
  self.rows = {}
  if not self.root then return end
  local function walk(node, depth)
    table.insert(self.rows, { node = node, depth = depth })
    if node.expanded and node.children then
      for _, child in ipairs(node.children) do
        walk(child, depth + 1)
      end
    end
  end
  walk(self.root, 0)
end

function SolutionView:get_item_height()
  return style.font:get_height() + style.padding.y
end

function SolutionView:get_scrollable_size()
  return #self.rows * self:get_item_height() + self:get_item_height()
end

function SolutionView:set_target_size(axis, value)
  -- This view is the active one in a locked, resizable node when it is
  -- shown. Forward the width to the treeview so both views animate to the
  -- same panel size.
  if axis == "x" then
    self.target_size = value
    if self.treeview then
      self.treeview.target_size = value
    end
    return true
  end
end

function SolutionView:update()
  -- Keep the width in sync with the treeview: both views live in the same
  -- locked node, so the active view's size defines the panel width.
  -- Height is managed by Node:update_layout().
  if self.treeview then
    self.size.x = self.treeview.size.x
  end
  if self.hovered and core.root_view and core.root_view.mouse then
    local mouse = core.root_view.mouse
    local inside = mouse.x >= self.position.x
      and mouse.x < self.position.x + self.size.x
      and mouse.y >= self.position.y
      and mouse.y < self.position.y + self.size.y
    if not inside then self:update_hover(nil) end
  end

  self.item_icon_width = style.icon_font:get_width("D")
  self.item_text_spacing = style.icon_font:get_width("f") / 2
  SolutionView.super.update(self)
end

function SolutionView:each_item()
  local ox, oy = self:get_content_offset()
  local h = self:get_item_height()
  local i = 0
  return function()
    i = i + 1
    local row = self.rows[i]
    if row then
      return row, ox, oy + (i - 1) * h, self.size.x, h
    end
  end
end

function SolutionView:get_node_icon(node)
  if node.kind == "file" then return "f" end
  if is_container(node) then
    return (node.expanded and is_branch(node)) and "D" or "d"
  end
  return "f"
end

function SolutionView:draw_item_background(row, active, hovered, x, y, w, h)
  if hovered then
    local hover_color = { table.unpack(style.line_highlight) }
    hover_color[4] = 160
    renderer.draw_rect(x, y, w, h, hover_color)
  elseif active then
    renderer.draw_rect(x, y, w, h, style.line_highlight)
  end
end

function SolutionView:draw_drop_box(x, y, w, h, color)
  local thickness = math.max(1, math.ceil(SCALE))
  renderer.draw_rect(x, y, w, thickness, color)
  renderer.draw_rect(x, y + h - thickness, w, thickness, color)
  renderer.draw_rect(x, y, thickness, h, color)
  renderer.draw_rect(x + w - thickness, y, thickness, h, color)
end

function SolutionView:draw_item(row, active, hovered, x, y, w, h)
  local node = row.node
  self:draw_item_background(row, active, hovered, x, y, w, h)

  x = x + row.depth * style.padding.x + style.padding.x

  local chevron_color = hovered and style.accent or style.text
  if is_expandable(node) then
    common.draw_text(style.icon_font, chevron_color,
      node.expanded and "-" or "+", nil, x, y, 0, h)
  end
  x = x + style.padding.x

  local text_color = (active or hovered) and style.accent or style.text
  local icon_color = (active or hovered) and style.accent or style.text
  common.draw_text(style.icon_font, icon_color, self:get_node_icon(node), nil, x, y, 0, h)
  x = x + self.item_icon_width + self.item_text_spacing

  local name = node.name or ""
  common.draw_text(style.font, text_color, name, nil, x, y, 0, h)

  if node.kind == "project" and node.type_label and node.type_label ~= "" then
    x = x + style.font:get_width(name) + style.padding.x
    common.draw_text(style.font, style.dim, "(" .. node.type_label .. ")", nil, x, y, 0, h)
  end
end

function SolutionView:draw()
  if not self.visible then return end
  self:draw_background(style.background2)

  if #self.rows == 0 then
    local lh = style.font:get_height()
    local pad = style.padding.y
    local title = self.empty_title
    local message = self.empty_message
    local total = (title and title ~= "" and lh or 0)
      + (message and message ~= "" and lh or 0)
      + (title and message and title ~= "" and message ~= "" and pad or 0)
    local y = self.position.y + math.max(0, (self.size.y - total) / 2)

    if title and title ~= "" then
      common.draw_text(style.font, style.text, title,
        "center", self.position.x, y, self.size.x, lh)
      y = y + lh + pad
    end
    if message and message ~= "" then
      common.draw_text(style.font, style.dim, message,
        "center", self.position.x, y, self.size.x, lh)
    end
    return
  end

  local top, bottom = self.position.y, self.position.y + self.size.y
  local item_h = self:get_item_height()
  local ox, oy = self:get_content_offset()
  if item_h <= 0 then
    self:draw_scrollbar()
    return
  end
  -- Only iterate rows that can actually be on screen. This matters for large
  -- solutions, where the old loop walked every row on every frame.
  local first = math.max(1, math.floor((top - oy) / item_h) + 1)
  local last = math.min(#self.rows, math.floor((bottom - oy - 1) / item_h) + 1)

  for i = first, last do
    local row = self.rows[i]
    local x = ox
    local y = oy + (i - 1) * item_h
    local w, h = self.size.x, item_h
    if y + h >= top and y < bottom then
      self:draw_item(row,
        row.node == self.selected,
        row.node == self.hovered,
        x, y, w, h)

      if self.drag and self.drag.active and row.node == self.drag.node then
        local dim = { table.unpack(style.background3) }
        dim[4] = 140
        renderer.draw_rect(x, y, w, h, dim)
      end
      if row.node == self.drop_target then
        if self.drop_position == "before" or self.drop_position == "after" then
          local thickness = math.max(2, math.ceil(SCALE))
          local line_y = self.drop_position == "before" and y or (y + h - thickness)
          local indent = row.depth * style.padding.x
          renderer.draw_rect(x + indent, line_y, w - indent, thickness, style.accent)
        else
          self:draw_drop_box(x, y, w, h, style.accent)
        end
      end
    end
  end

  self:draw_scrollbar()
end

function SolutionView:row_at(px, py)
  if #self.rows == 0 then return nil end

  local h = self:get_item_height()
  if h <= 0 then return nil end

  local ox, oy = self:get_content_offset()
  if px <= ox or px > ox + self.size.x then return nil end
  if py <= oy then return nil end

  -- Rows have a fixed height, so the index can be computed directly instead
  -- of walking the whole tree on every mouse move.
  local index = math.ceil((py - oy) / h)
  local row = self.rows[index]
  if not row then return nil end

  return row, ox, oy + (index - 1) * h, self.size.x, h
end

function SolutionView:node_tooltip(node)
  if not node then return end
  local path = node.abs_path or node.path
  if path and path ~= "" then
    local label = node.type_label
    if node.kind == "project" and node.supported == false then
      label = (label or "Project") .. ", unsupported"
    end
    return label and label ~= "" and (path .. "  (" .. label .. ")") or path
  end
  return node.name
end

function SolutionView:update_hover(node)
  if node == self.hovered then return end
  self.hovered = node

  if not core.status_view then return end
  if self.tooltips and node then
    core.status_view:show_tooltip(self:node_tooltip(node))
  else
    core.status_view:remove_tooltip()
  end
end

function SolutionView:cancel_drag()
  if self.drag then
    self.drag = nil
    self.drop_target = nil
    self.drop_position = nil
    core.request_cursor("arrow")
    core.redraw = true
  end
end

function SolutionView:on_mouse_left()
  self:cancel_drag()
  self:update_hover(nil)
end

function SolutionView:on_mouse_moved(px, py, ...)
  if not self.visible then return end
  self.cursor_pos.x, self.cursor_pos.y = px, py

  if SolutionView.super.on_mouse_moved(self, px, py, ...) then
    if not self.drag then self:update_hover(nil) end
    return
  end

  if self.drag then
    local drag = self.drag
    if not drag.active then
      local dx, dy = px - drag.x, py - drag.y
      if dx * dx + dy * dy >= self.drag_threshold * self.drag_threshold then
        drag.active = true
        self:update_hover(nil)
      end
    end

    if drag.active then
      if py < self.position.y + style.font:get_height() then
        self.scroll.to.y = math.max(0, self.scroll.to.y - self:get_item_height())
      elseif py > self.position.y + self.size.y - style.font:get_height() then
        self.scroll.to.y = self.scroll.to.y + self:get_item_height()
      end

      local row, _, row_y, _, row_h = self:row_at(px, py)
      local target = row and row.node or nil
      local position

      if target == drag.node then target = nil end

      if target then
        if drag.node.kind == "file" and target.kind == "file" then
          position = (py < row_y + row_h / 2) and "before" or "after"
        else
          position = "inside"
        end

        -- Dropping a file onto a file in another folder keeps the old
        -- move-into-folder behavior instead of reordering.
        if drag.node.kind == "file" and target.kind == "file"
            and self.can_drop and not self.can_drop(drag.node, target, position) then
          target = target.parent
          position = "inside"
        end

        -- Dropping a non-file source onto a file means dropping into its
        -- parent folder. File-on-file before/after is a reorder and must
        -- keep the file as the target.
        if target and target.kind == "file" and position == "inside" then
          target = target.parent
          position = "inside"
        end

        if target and self.can_drop and not self.can_drop(drag.node, target, position) then
          target = nil
        end
      end

      self.drop_target = target
      self.drop_position = target and position or nil
      core.request_cursor(target and "hand" or "arrow")
      core.redraw = true
    end
    return
  end

  local row = self:row_at(px, py)
  self:update_hover(row and row.node or nil)
end

function SolutionView:handle_click(row, clicks)
  if not row then return end
  local node = row.node

  if node.kind == "file" then
    if (self.open_on_single_click and clicks == 1) or clicks == 2 then
      self:open_node(node)
    end
    return
  end

  if node.kind == "project" and clicks == 2 then
    self:open_node(node)
    return
  end

  if is_expandable(node) then
    if clicks == 1 then self:toggle_node(node) end
  end
end

function SolutionView:on_mouse_pressed(button, x, y, clicks)
  if SolutionView.super.on_mouse_pressed(self, button, x, y, clicks) then
    return true
  end
  if button ~= "left" then return end

  local row = self:row_at(x, y)
  if not row then return end

  self.selected = row.node
  self.drag = {
    node = row.node,
    row = row,
    x = x,
    y = y,
    clicks = clicks,
    active = false,
  }
  return true
end

function SolutionView:on_mouse_released(button, x, y, ...)
  SolutionView.super.on_mouse_released(self, button, x, y, ...)
  if button ~= "left" or not self.drag then return end

  local drag = self.drag
  local target = self.drop_target
  local position = self.drop_position
  self.drag = nil
  self.drop_target = nil
  self.drop_position = nil
  core.request_cursor("arrow")
  core.redraw = true

  if drag.active then
    if target and self.on_drop then
      self.on_drop(drag.node, target, position)
    end
    return true
  end

  self:handle_click(self:row_at(x, y), drag.clicks)
  return true
end

function SolutionView:toggle_node(node)
  if not node or not is_expandable(node) then return end

  if node.expanded then
    node.expanded = false
  else
    if self.loader and not node.loaded then
      self.loader(node)
    end
    node.expanded = true
  end
  self:rebuild_rows()
end

function SolutionView:row_index(node)
  for index, row in ipairs(self.rows) do
    if row.node == node then return index end
  end
end

function SolutionView:select_row(index)
  local row = self.rows[index]
  if not row then return end

  self.selected = row.node
  local h = self:get_item_height()
  local y = (index - 1) * h
  local top = self.scroll.to.y
  if y < top then
    self.scroll.to.y = y
  elseif y + h > top + self.size.y then
    self.scroll.to.y = y + h - self.size.y
  end
  self:notify_change()
end

function SolutionView:move_selection(delta)
  if #self.rows == 0 then return end
  local index = self.selected and self:row_index(self.selected)
  if not index then
    index = delta > 0 and 0 or #self.rows + 1
  end
  index = math.max(1, math.min(#self.rows, index + delta))
  self:select_row(index)
end

function SolutionView:expand_selected()
  local node = self.selected
  if not node then
    if #self.rows > 0 then self:select_row(1) end
    return
  end

  if not is_expandable(node) then return end
  if not node.expanded then
    self:toggle_node(node)
    return
  end

  local index = self:row_index(node)
  local next_row = index and self.rows[index + 1]
  local row = index and self.rows[index]
  if next_row and row and next_row.depth == row.depth + 1 then
    self:select_row(index + 1)
  end
end

function SolutionView:collapse_selected()
  local node = self.selected
  if not node then return end

  if node.expanded and is_expandable(node) then
    self:toggle_node(node)
    return
  end

  local parent = node.parent
  if parent and parent ~= self.root then
    local index = self:row_index(parent)
    if index then self:select_row(index) end
  end
end

function SolutionView:open_selected()
  local node = self.selected
  if not node then return end
  if is_expandable(node) then
    self:toggle_node(node)
  else
    self:open_node(node)
  end
end

function SolutionView:open_path(filename)
  if not filename or filename == "" then return end
  -- [Windows] The solution model stores paths with forward slashes;
  -- normalize them before is_absolute_path(), which expects native ones.
  filename = common.normalize_path(filename)
  if not common.is_absolute_path(filename) then
    if not core.project_dir then return end
    filename = core.project_dir .. PATHSEP .. filename
  end
  if not system.get_file_info(filename) then return end

  if core.last_active_view and core.active_view == self then
    core.set_active_view(core.last_active_view)
  end
  core.root_view:open_doc(core.open_doc(filename))
end

function SolutionView:open_node(node)
  if not node then return end
  if node.kind == "project" then
    if node.supported and node.abs_path then
      self:open_path(node.abs_path)
    elseif core.status_view then
      core.status_view:show_message("!", style.warn,
        "Unsupported project type: " .. (node.type_label or "unknown"))
    end
    return
  end
  if node.kind ~= "file" then return end
  self:open_path(node.abs_path or node.path)
end

return SolutionView
