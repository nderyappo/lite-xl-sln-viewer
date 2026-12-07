-- mod-version:3
-- Solution tree plugin for Lite XL.
-- M2: real .sln parsing, solution folders/projects, picker and file opening.
local core = require "core"
local common = require "core.common"
local command = require "core.command"
local config = require "core.config"
local keymap = require "core.keymap"
local model = require "plugins.solution_tree.model"
local parser_sln = require "plugins.solution_tree.parser_sln"
local parser_slnx = require "plugins.solution_tree.parser_slnx"
local project_files = require "plugins.solution_tree.project_files"
local SolutionView = require "plugins.solution_tree.view"

local parsers = {
  sln = parser_sln,
  slnx = parser_slnx,
}

config.plugins.solution_tree = config.plugins.solution_tree or {}
config.plugins.solution_tree.enabled =
  config.plugins.solution_tree.enabled ~= false
config.plugins.solution_tree.width =
  config.plugins.solution_tree.width or 220 * SCALE

local solution_view
local treeview
local treeview_leaf
local current_tree

-- Switch the panel view without stealing focus from the document unless the
-- panel itself was focused.
local function set_panel_view(view)
  if not treeview_leaf or not view then return end
  local previous = core.active_view
  treeview.visible = true
  treeview_leaf:set_active_view(view)
  if previous and previous ~= solution_view and previous ~= treeview then
    core.set_active_view(previous)
  end
end

local function show_solution_view()
  set_panel_view(solution_view)
end

local function show_file_view()
  set_panel_view(treeview)
end

local function toggle_view()
  if not treeview_leaf or not solution_view or not treeview then
    core.warn("solution_tree: plugin is not initialized")
    return
  end

  local showing_solution = treeview_leaf.active_view == solution_view
  if showing_solution then
    show_file_view()
  else
    show_solution_view()
  end
end

local function set_empty(message)
  if not solution_view then return end
  solution_view.empty_message = message or "No solution loaded"
  solution_view:set_root(nil)
end

local function parser_for(path)
  local ext = path and path:match("%.([^./\\]+)$")
  return ext and parsers[ext:lower()] or nil
end

local function load_solution(path)
  local parser = parser_for(path)
  if not parser then
    set_empty("Unsupported solution format")
    core.error("solution_tree: unsupported solution format: %s", tostring(path))
    return false
  end

  local tree, err = parser.parse(path)
  if not tree then
    set_empty("Cannot load solution")
    core.error("solution_tree: %s", tostring(err))
    return false
  end

  current_tree = tree
  solution_view.empty_message = "No solution loaded"
  solution_view:set_root(tree.root)
  core.log("solution_tree: loaded %s (%d projects, %d folders)",
    tree.source_path, tree.counts.projects, tree.counts.folders)
  return true
end

local function solution_label(path)
  if core.project_dir then
    local relative = model.relative_path(core.project_dir, path)
    if relative and relative ~= "." then return relative end
  end
  return path
end

local function pick_solution(candidates)
  candidates = candidates or {}
  if #candidates == 0 then
    set_empty("No .sln/.slnx found - use solution:pick")
    return
  end
  if #candidates == 1 then
    if load_solution(candidates[1]) then
      show_solution_view()
    end
    return
  end

  local labels, paths = {}, {}
  for _, path in ipairs(candidates) do
    local label = solution_label(path)
    local base = label
    local index = 2
    while paths[label] do
      label = base .. " (" .. index .. ")"
      index = index + 1
    end
    labels[#labels + 1] = label
    paths[label] = path
  end

  core.command_view:enter("Open Solution", {
    submit = function(text, item)
      local label = item and item.text or text
      local path = paths[label] or paths[text]
      if path and load_solution(path) then
        show_solution_view()
      end
    end,
    suggest = function(text)
      if text == "" then return labels end
      return common.fuzzy_match(labels, text)
    end,
  })
end

local function find_and_pick()
  if not core.project_dir then
    set_empty("Open a project folder first")
    return
  end
  pick_solution(model.find_solutions(core.project_dir))
end

local function autodetect()
  if not core.project_dir then
    set_empty("Open a project folder first")
    return
  end
  local candidates = model.find_solutions(core.project_dir)
  if #candidates == 0 then
    set_empty("No .sln/.slnx found - use solution:pick")
  elseif #candidates == 1 then
    if load_solution(candidates[1]) then
      -- A single solution in the opened folder: start in the solution tree
      -- instead of the regular file tree.
      show_solution_view()
    end
  else
    set_empty(string.format("%d solutions found - run solution:pick", #candidates))
  end
end

local function refresh_solution()
  if current_tree then
    load_solution(current_tree.source_path)
  else
    autodetect()
  end
end

command.add(nil, {
  ["solution:toggle"] = toggle_view,
  ["solution:pick"] = find_and_pick,
  ["solution:refresh"] = refresh_solution,
})

command.add(function()
  return solution_view ~= nil and core.active_view == solution_view
end, {
  ["solution:next"] = function() solution_view:move_selection(1) end,
  ["solution:previous"] = function() solution_view:move_selection(-1) end,
  ["solution:expand"] = function() solution_view:expand_selected() end,
  ["solution:collapse"] = function() solution_view:collapse_selected() end,
  ["solution:open"] = function() solution_view:open_selected() end,
})

keymap.add_direct {
  ["cmd+option+s"] = "solution:toggle",
  ["cmd+option+o"] = "solution:pick",
}

-- Append (not overwrite) the document/treeview bindings: the command
-- predicates decide which view handles the key.
keymap.add {
  ["up"] = "solution:previous",
  ["down"] = "solution:next",
  ["left"] = "solution:collapse",
  ["right"] = "solution:expand",
  ["return"] = "solution:open",
}

local function add_toolbar_button()
  local toolbar = treeview and treeview.toolbar
  if not toolbar or not toolbar.toolbar_commands then
    core.warn("solution_tree: toolbarview is unavailable")
    return
  end

  for _, item in ipairs(toolbar.toolbar_commands) do
    if item.command == "solution:toggle" then return end
  end

  table.insert(toolbar.toolbar_commands, {
    symbol = "w", -- two overlapping frames from the bundled icon font
    command = "solution:toggle",
  })

  local min_width = toolbar:get_min_width()
  if (treeview.target_size or 0) < min_width then
    treeview:set_target_size("x", min_width)
  end
end

local function setup()
  if not config.plugins.solution_tree.enabled then return end

  if config.plugins.treeview == false then
    core.warn("solution_tree: treeview is disabled; cannot install the panel")
    return
  end

  local ok, tv = pcall(require, "plugins.treeview")
  if not ok or not tv then
    core.warn("solution_tree: failed to load treeview: %s", tostring(tv))
    return
  end
  treeview = tv

  treeview_leaf = core.root_view.root_node:get_node_for_view(treeview)
  if not treeview_leaf then
    core.warn("solution_tree: treeview leaf not found")
    return
  end

  solution_view = SolutionView()
  solution_view.treeview = treeview
  solution_view.target_size = config.plugins.solution_tree.width
  solution_view.loader = function(node)
    project_files.ensure_loaded(node, config.plugins.solution_tree)
  end

  -- The treeview leaf is locked, and Node:add_view() refuses locked nodes.
  -- Temporarily clear the lock, add the view, then restore it. Both views
  -- then share the same locked panel; without tabs (locked nodes hide them)
  -- the toolbar button and commands switch the active one.
  local previous = core.active_view
  local locked = treeview_leaf.locked
  treeview_leaf.locked = nil
  treeview_leaf:add_view(solution_view)
  treeview_leaf.locked = locked
  treeview_leaf:set_active_view(treeview)
  if previous then core.set_active_view(previous) end

  add_toolbar_button()
  autodetect()
end

setup()

return {
  view = solution_view,
  treeview = treeview,
  toggle = toggle_view,
  load = load_solution,
  pick = find_and_pick,
  refresh = refresh_solution,
}
