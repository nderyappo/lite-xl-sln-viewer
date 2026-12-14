-- mod-version:3
-- Solution tree plugin for Lite XL.
-- M5: recursive discovery, live updates and persistent expansion/selection.
local core = require "core"
local common = require "core.common"
local command = require "core.command"
local config = require "core.config"
local dirwatch = require "core.dirwatch"
local keymap = require "core.keymap"
local style = require "core.style"
local ContextMenu = require "core.contextmenu"
local dnd = require "plugins.solution_tree.dnd"
local file_manager = require "plugins.file_manager"
local model = require "plugins.solution_tree.model"
local parser_sln = require "plugins.solution_tree.parser_sln"
local parser_slnx = require "plugins.solution_tree.parser_slnx"
local project_files = require "plugins.solution_tree.project_files"
local state = require "plugins.solution_tree.state"
local SolutionView = require "plugins.solution_tree.view"

-- [platform] macOS uses cmd+option; Windows/Linux use ctrl+alt.
local IS_MAC = PLATFORM == "Mac OS X"

local parsers = {
  sln = parser_sln,
  slnx = parser_slnx,
}

config.plugins.solution_tree = config.plugins.solution_tree or {}
config.plugins.solution_tree.enabled =
  config.plugins.solution_tree.enabled ~= false
config.plugins.solution_tree.width =
  config.plugins.solution_tree.width or 220 * SCALE
config.plugins.solution_tree.restore_last =
  config.plugins.solution_tree.restore_last ~= false
config.plugins.solution_tree.auto_show_single =
  config.plugins.solution_tree.auto_show_single ~= false
config.plugins.solution_tree.show_tooltips =
  config.plugins.solution_tree.show_tooltips ~= false
config.plugins.solution_tree.open_on_single_click =
  config.plugins.solution_tree.open_on_single_click ~= false
config.plugins.solution_tree.confirm_moves =
  config.plugins.solution_tree.confirm_moves ~= false
config.plugins.solution_tree.search_max_depth =
  config.plugins.solution_tree.search_max_depth or 6
config.plugins.solution_tree.search_max_dirs =
  config.plugins.solution_tree.search_max_dirs or 1000
config.plugins.solution_tree.search_skip_dirs =
  config.plugins.solution_tree.search_skip_dirs or {}

local solution_view
local treeview
local treeview_leaf
local current_tree
local persisted = state.load()
local state_dirty = false
local watch = dirwatch.new()
local watched = {}
local watch_dirty = false
local pending_solution = false
local solution_reload_at = 0
local solution_modified = nil
local watched_project_dir = nil

local function mark_dirty()
  state_dirty = true
end

local function debug_log(fmt, ...)
  local path = config.plugins.solution_tree.debug_log
  if not path then return end
  local file = io.open(path, "a")
  if not file then return end
  file:write(string.format(fmt, ...), "\n")
  file:close()
end

local function search_options()
  local settings = config.plugins.solution_tree
  return {
    max_depth = settings.search_max_depth,
    max_dirs = settings.search_max_dirs,
    skip_dirs = settings.search_skip_dirs,
  }
end

local function find_candidates()
  if not core.project_dir then return {} end
  return model.find_solutions_anywhere(core.project_dir, search_options())
end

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
  mark_dirty()
end

local function show_solution_view()
  set_panel_view(solution_view)
end

local function show_file_view()
  set_panel_view(treeview)
end

local function panel_mode()
  if treeview_leaf and treeview_leaf.active_view == solution_view then
    return "solution"
  end
  return "tree"
end

local function toggle_view()
  if not treeview_leaf or not solution_view or not treeview then
    core.warn("solution_tree: plugin is not initialized")
    return
  end

  if treeview_leaf.active_view == solution_view then
    show_file_view()
  else
    show_solution_view()
  end
end

local function set_empty(message, title)
  if not solution_view then return end
  solution_view.empty_title = title or "Solution Tree"
  solution_view.empty_message = message or "No solution loaded"
  solution_view:set_root(nil)
end

local function parser_for(path)
  local ext = path and path:match("%.([^./\\]+)$")
  return ext and parsers[ext:lower()] or nil
end

local function capture_session()
  if not current_tree or not solution_view then return nil end
  return state.capture(current_tree.root, solution_view.selected, panel_mode())
end

local function store_session()
  if not current_tree then return end
  local session = capture_session()
  if session then
    persisted.sessions[current_tree.source_path] = session
  end
end

local function save_state()
  store_session()
  state.save(persisted)
  state_dirty = false
end

local function load_node(node)
  project_files.ensure_loaded(node, config.plugins.solution_tree)
  watch_dirty = true
  mark_dirty()
end

-- Forward declaration: used by load_solution().
local sync_watch

local function load_solution(path, opts)
  opts = opts or {}

  local parser = parser_for(path)
  if not parser then
    set_empty("Unsupported solution format", "Cannot open solution")
    core.error("solution_tree: unsupported solution format: %s", tostring(path))
    return false
  end

  local session
  if current_tree and model.path_equal(path, current_tree.source_path) then
    session = capture_session()
  end
  if not session then
    session = persisted.sessions[path]
  end

  local tree, err = parser.parse(path)
  if not tree then
    if opts.keep_on_error then
      core.warn("solution_tree: %s", tostring(err))
      return false
    end
    set_empty(tostring(err), "Cannot load solution")
    core.error("solution_tree: %s", tostring(err))
    return false
  end

  current_tree = tree
  local info = system.get_file_info(tree.source_path)
  solution_modified = info and info.modified or nil

  local selected
  if session then
    selected = state.restore(tree.root, session, load_node)
  end

  solution_view.empty_message = "No solution loaded"
  solution_view:set_root(tree.root)

  if selected then
    local index = solution_view:row_index(selected)
    if index then
      solution_view:select_row(index)
    end
  end

  if opts.panel == "solution" then
    show_solution_view()
  elseif opts.panel == "tree" then
    show_file_view()
  elseif opts.panel ~= "keep" then
    if session and session.panel then
      if session.panel == "solution" then show_solution_view() else show_file_view() end
    end
  end

  state.remember(persisted, path, 10)
  persisted.last_project_dir = core.project_dir
  mark_dirty()

  sync_watch()
  save_state()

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

local function merge_with_recent(candidates)
  local result, seen = {}, {}
  for _, path in ipairs(candidates or {}) do
    if not seen[path] then
      seen[path] = true
      result[#result + 1] = path
    end
  end
  for _, path in ipairs(persisted.recent or {}) do
    if not seen[path] and system.get_file_info(path)
        and core.project_dir and model.path_is_inside(core.project_dir, path) then
      seen[path] = true
      result[#result + 1] = path
    end
  end
  return result
end

local function pick_solution(candidates)
  candidates = candidates or {}
  if #candidates == 0 then
    set_empty("No .sln/.slnx found. Put a solution into the project folder or press Cmd+Option+O.",
      "No solution found")
    return
  end

  if #candidates == 1 then
    load_solution(candidates[1], { panel = "solution" })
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
      if path then
        load_solution(path, { panel = "solution" })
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
    set_empty("Open a project folder first", "Solution Tree")
    return
  end

  local candidates = find_candidates()
  if #candidates == 1 then
    load_solution(candidates[1], { panel = "solution" })
    return
  end
  pick_solution(merge_with_recent(candidates))
end

local function autodetect()
  if not core.project_dir then
    set_empty("Open a project folder first", "Solution Tree")
    return
  end

  local settings = config.plugins.solution_tree
  local single_panel = settings.auto_show_single and "solution" or "keep"

  if settings.restore_last and persisted.last_solution then
    local last = persisted.last_solution
    if system.get_file_info(last) and model.path_is_inside(core.project_dir, last) then
      if load_solution(last, { panel = single_panel }) then return end
    end
  end

  local candidates = find_candidates()
  if #candidates == 0 then
    set_empty("No .sln/.slnx found. Put a solution into the project folder or press Cmd+Option+O.",
      "No solution found")
    -- Nothing solution-related in this project: if the panel currently shows
    -- a solution (e.g. after "change project folder"), fall back to the
    -- regular file tree instead of leaving an empty solution panel.
    if panel_mode() == "solution" then
      show_file_view()
    end
  elseif #candidates == 1 then
    load_solution(candidates[1], { panel = single_panel })
  else
    set_empty(string.format("%d solutions found. Press Cmd+Option+O to choose.",
      #candidates), "Multiple solutions")
  end
end

local function refresh_solution()
  if current_tree then
    load_solution(current_tree.source_path, { panel = "keep" })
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

command.add(function()
  return solution_view ~= nil and core.active_view == solution_view
    and solution_view.drag ~= nil
end, {
  ["solution:cancel-drag"] = function() solution_view:cancel_drag() end,
})

local function context_node(require_path)
  if not solution_view or core.active_view ~= solution_view then return nil end
  local node = solution_view.hovered or solution_view.selected
  if not node then return nil end
  if require_path then
    local path = node.abs_path or node.path
    local has_path = path ~= nil and path ~= ""
    if not has_path and not (node.kind == "solution" and current_tree) then
      return nil
    end
  end
  return node
end

local function node_path(node)
  if not node then return nil end
  if node.kind == "solution" and current_tree then
    return current_tree.source_path
  end
  return node.abs_path or node.path
end

command.add(function()
  local node = context_node(false)
  return node ~= nil, node
end, {
  ["solution:open-node"] = function(node)
    if node.kind == "file" then
      solution_view:open_node(node)
    else
      solution_view:toggle_node(node)
    end
  end,
})

command.add(function()
  local node = context_node(true)
  return node ~= nil, node
end, {
  ["solution:copy-absolute-path"] = function(node)
    local path = node_path(node)
    if not path then return end
    file_manager.copy(file_manager.absolute(path), "Copied absolute path")
  end,

  ["solution:copy-local-path"] = function(node)
    local path = node_path(node)
    if not path then return end
    file_manager.copy(file_manager.local_path(path), "Copied local path")
  end,

  ["solution:copy-name"] = function(node)
    local path = node_path(node)
    local name = node.name
    if not name or name == "" then name = file_manager.name(path) end
    file_manager.copy(name, "Copied name")
  end,

  -- [platform] Reveal the file/folder in the OS file manager.
  ["solution:reveal-in-file-manager"] = function(node)
    local path = node_path(node)
    if path then file_manager.reveal(path) end
  end,
})

keymap.add_direct {
  -- [macOS] cmd+option+s/o; [Windows/Linux] ctrl+alt+s/o.
  [IS_MAC and "cmd+option+s" or "ctrl+alt+s"] = "solution:toggle",
  [IS_MAC and "cmd+option+o" or "ctrl+alt+o"] = "solution:pick",
}

-- Append (not overwrite) the document/treeview bindings: the command
-- predicates decide which view handles the key.
keymap.add {
  ["up"] = "solution:previous",
  ["down"] = "solution:next",
  ["left"] = "solution:collapse",
  ["right"] = "solution:expand",
  ["return"] = "solution:open",
  ["escape"] = "solution:cancel-drag",
}

local function add_context_menu()
  local menu = treeview and treeview.contextmenu
  if not menu then return end

  menu:register(function()
    if not solution_view or core.active_view ~= solution_view then return false end
    return solution_view.hovered ~= nil or solution_view.selected ~= nil
  end, {
    { text = "Open", command = "solution:open-node" },
    { text = file_manager.label(), command = "solution:reveal-in-file-manager" },
    ContextMenu.DIVIDER,
    { text = "Copy Absolute Path", command = "solution:copy-absolute-path" },
    { text = "Copy Local Path", command = "solution:copy-local-path" },
    { text = "Copy Name", command = "solution:copy-name" },
  })

  menu:register(function()
    return solution_view ~= nil and core.active_view == solution_view
  end, {
    { text = "Refresh Solution", command = "solution:refresh" },
    { text = "Pick Solution...", command = "solution:pick" },
  })
end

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

local function walk_tree(node, fn)
  if not node then return end
  fn(node)
  for _, child in ipairs(node.children or {}) do
    walk_tree(child, fn)
  end
end

sync_watch = function()
  local desired = {}
  debug_log("sync_watch")
  if current_tree then
    desired[current_tree.source_path] = true
    desired[model.dirname(current_tree.source_path)] = true

    walk_tree(current_tree.root, function(node)
      if node.kind == "project" and node.loaded and node.abs_path then
        desired[model.dirname(node.abs_path)] = true
      elseif node.kind == "folder" and node.loaded and node.abs_path then
        desired[node.abs_path] = true
      end
    end)
  end

  for dir in pairs(watched) do
    if not desired[dir] then
      watch:unwatch(dir)
    end
  end
  for dir in pairs(desired) do
    if not watched[dir] then
      watch:watch(dir)
      debug_log("watch %s", dir)
    end
  end
  watched = desired
end

local function find_loaded_dir(path)
  local found
  if not current_tree then return nil end

  walk_tree(current_tree.root, function(node)
    if found then return end
    if node.kind == "project" and node.loaded and node.abs_path then
      if model.path_equal(model.dirname(node.abs_path), path) then found = node end
    elseif node.kind == "folder" and node.loaded and model.path_equal(node.abs_path, path) then
      found = node
    end
  end)
  return found
end

local function handle_fs_change(path)
  path = path and model.normalize_path(path) or path
  debug_log("change %s", tostring(path))
  if not current_tree then return end

  local solution_path = current_tree.source_path
  if model.path_equal(path, solution_path) then
    pending_solution = true
    solution_reload_at = system.get_time() + 0.3
    return
  end

  -- The solution file itself lives in this directory. Check its mtime first:
  -- a project file change in the same folder must not trigger a full reparse.
  if model.path_equal(path, model.dirname(solution_path)) then
    local info = system.get_file_info(solution_path)
    local modified = info and info.modified or nil
    if modified and modified ~= solution_modified then
      solution_modified = modified
      pending_solution = true
      solution_reload_at = system.get_time() + 0.3
      return
    end
  end

  local node = find_loaded_dir(path)
  debug_log("loaded node: %s", tostring(node and node.name))
  if node then
    project_files.reload(node, config.plugins.solution_tree)
    if solution_view.selected and not solution_view:row_index(solution_view.selected) then
      solution_view.selected = nil
    end
    solution_view:rebuild_rows()
    watch_dirty = true
    mark_dirty()
  end
end

local function reload_solution()
  pending_solution = false
  if not current_tree then return end

  local path = current_tree.source_path
  if not system.get_file_info(path) then
    core.warn("solution_tree: solution file disappeared: %s", path)
    return
  end
  load_solution(path, { panel = "keep", keep_on_error = true })
end

local function start_watcher()
  core.add_thread(function()
    debug_log("watcher start")
    while true do
      if core.project_dir ~= watched_project_dir then
        watched_project_dir = core.project_dir
        current_tree = nil
        autodetect()
        watch_dirty = true
      end

      watch:check(function(path)
        handle_fs_change(path)
      end, 0.01, 0.5)

      if pending_solution and system.get_time() >= solution_reload_at then
        reload_solution()
      end
      if watch_dirty then
        sync_watch()
        watch_dirty = false
      end
      if state_dirty then
        save_state()
      end

      coroutine.yield(0.5)
    end
  end)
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
  solution_view.loader = load_node
  solution_view.tooltips = config.plugins.solution_tree.show_tooltips
  solution_view.open_on_single_click =
    config.plugins.solution_tree.open_on_single_click
  solution_view.on_change = function()
    mark_dirty()
  end
  solution_view.can_drop = dnd.can_move
  solution_view.on_drop = function(source, target, position)
    dnd.request_drop(source, target, position, current_tree, {
      confirm = config.plugins.solution_tree.confirm_moves,
      on_done = function(ok, err, detail)
        if not (ok and current_tree and solution_view) then return end

        local project = detail and detail.project
        if not project then
          load_solution(current_tree.source_path, { panel = "keep" })
          return
        end

        -- Cross-folder reorder: refresh only the source/target folders and
        -- the affected project instead of reparsing the whole solution.
        if detail.moved then
          local old_node = detail.old_dir and find_loaded_dir(detail.old_dir)
          local new_node = detail.new_dir and find_loaded_dir(detail.new_dir)
          if old_node and old_node.loaded then
            project_files.reload(old_node, config.plugins.solution_tree)
          end
          if new_node and new_node ~= old_node and new_node.loaded then
            project_files.reload(new_node, config.plugins.solution_tree)
          end
        end

        if project_files.refresh_compile_order(project) then
          if detail.new_abs then
            local selected
            walk_tree(current_tree.root, function(node)
              if not selected and node.kind == "file" and node.abs_path
                  and model.path_equal(node.abs_path, detail.new_abs) then
                selected = node
              end
            end)
            if selected then
              solution_view.selected = selected
              mark_dirty()
            end
          end
          solution_view:rebuild_rows()
        else
          load_solution(current_tree.source_path, { panel = "keep" })
        end
      end,
    })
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
  add_context_menu()

  watched_project_dir = core.project_dir
  autodetect()
  sync_watch()
  save_state()
  start_watcher()
end

setup()

return {
  view = solution_view,
  treeview = treeview,
  toggle = toggle_view,
  load = load_solution,
  pick = find_and_pick,
  refresh = refresh_solution,
  save = save_state,
  find_candidates = find_candidates,
}
