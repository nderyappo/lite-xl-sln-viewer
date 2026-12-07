# lite-xl-sln-viewer

Solution tree for Lite XL — a Rider-like Solution Explorer for `.sln` and
`.slnx` files, integrated into the existing left sidebar.

The plugin reads the solution structure, lazily expands project folders,
respects F# `<Compile>` order, follows changes on disk and remembers what was
expanded/selected between restarts.

## Features

- `.sln` and `.slnx` parsing;
- solution folders and nested solution folders;
- C# (`.csproj`) and F# (`.fsproj`) projects; other project types are shown
  read-only;
- lazy project file tree (folders are read when expanded);
- F# compile order (`<Compile Include="...">`) for file and folder ordering;
- recursive solution discovery:
  1. directly in the opened folder;
  2. below it (bounded depth, `bin`/`obj`/`.git`/`node_modules`/... skipped);
  3. in parent folders;
- a single solution found during open is shown immediately in solution view;
- multiple solutions use a `CommandView` picker;
- live updates: solution file and loaded project folders are watched;
- persistent expansion/selection/recent solutions;
- drag & drop: move projects between solution folders and move files/folders
  inside the same project, updating `.sln/.slnx/.csproj/.fsproj` on disk;
- configurable single-click / double-click file opening.

## Requirements

- Lite XL 2.1.x (mod-version 3);
- macOS, Linux or Windows (developed on macOS).

## Installation

Copy or symlink the plugin directory:

```sh
ln -s /path/to/lite-xl-sln-viewer/solution_tree \
      ~/.config/lite-xl/plugins/solution_tree
```

Then restart Lite XL (`Cmd+Option+R` on macOS, `Ctrl+Alt+R` otherwise) or
reopen the application.

## Usage

- open a project folder in Lite XL;
- if there is exactly one `.sln`/`.slnx`, the solution tree opens automatically;
- otherwise use the toolbar icon or `Cmd+Option+S` to toggle the panel, and
  `Cmd+Option+O` to pick a solution;
- click a project/folder to expand it; by default a single click on a file
  opens it (configurable via `open_on_single_click`);
- drag a project onto a solution folder to move it, or drag a file/folder onto
  another folder/project inside the same project to move it on disk;
- right-click for the context menu: Open, Copy Path, Refresh, Pick Solution.

### Key bindings

| Shortcut | Action |
| --- | --- |
| `Cmd+Option+S` | toggle file tree / solution tree |
| `Cmd+Option+O` | pick a solution |
| `solution:refresh` | reload the current solution (command palette) |
| `Up` / `Down` | move selection |
| `Left` / `Right` | collapse / expand |
| `Enter` | open file or toggle folder |

## Configuration

Settings live in `config.plugins.solution_tree`:

```lua
config.plugins.solution_tree = {
  enabled = true,
  width = 220 * SCALE,

  -- restore the last solution and expanded/selected nodes
  restore_last = true,

  -- show the solution view immediately when exactly one solution is found
  auto_show_single = true,

  -- status bar tooltips with full paths
  show_tooltips = true,

  -- one click opens a file (false = double-click only)
  open_on_single_click = true,

  -- ask before drag & drop moves
  confirm_moves = true,

  -- recursive search limits
  search_max_depth = 6,
  search_max_dirs = 1000,
  search_skip_dirs = {},  -- extra directory names to skip

  -- project file tree: extra directories to skip
  skip_dirs = {},

  -- optional debug log for live updates, e.g.
  -- debug_log = USERDIR .. "/solution_tree.log",
}
```

Built-in skips for search: `bin`, `obj`, `.git`, `.vs`, `.svn`, `.hg`,
`.idea`, `node_modules`, `packages`, `TestResults`, `artifacts`, `dist`,
`build`, `target`, `coverage`, and any hidden directory.

Built-in skips for project files: `bin`, `obj`, `.git`, `.vs`,
`node_modules`, `.idea`, `.DS_Store`.

State is stored in `~/.config/lite-xl/solution_state.lua`.

## Supported project types

Only `.csproj` (C#) and `.fsproj` (F#) are expanded and editable in future
versions. Other project types (`.vbproj`, `.vcxproj`, `.sqlproj`, ...) are
shown in the solution tree but are not expanded and are read-only.

## Limitations

- drag & drop reorders are not supported yet: a drop always moves an item into
  a container (project/folder), not before/after a sibling;
- files/folders can be moved only inside the same project; cross-project moves
  are rejected for now;
- solution items (`<File>`/SolutionItems) are not moved by drag & drop yet;
- `Link`, `DependentUpon` and other MSBuild metadata are not rewritten;
- MSBuild conditions, properties and wildcard includes are not evaluated;
- symlinks and network filesystems are not specifically handled;
- the solution tree is an alternative view inside the existing treeview panel,
  not a separate dock;
- drag & drop has rollback-on-error but no undo history.

## Development

```sh
lua test/run.lua
```

Tests cover `.sln`/`.slnx` parsing, XML helpers, solution search order, F#
compile order, lazy project tree, reload/merge, persisted state helpers and
formatting-preserving edits for `.sln`/`.slnx`/`.csproj`/`.fsproj`.

```
solution_tree/
  init.lua            plugin entry, commands, toolbar/context menu, watcher
  view.lua            SolutionView rendering and interaction
  model.lua           nodes, sorting, discovery, path helpers
  parser_sln.lua      classic .sln parser
  parser_slnx.lua     .slnx parser
  xml.lua             small tolerant XML parser (DOM + source spans)
  project_files.lua   lazy project tree + F# compile order
  state.lua           persisted expansion/selection/recent
  dnd.lua             drag & drop validation and move operations
  edit_sln.lua        .sln NestedProjects edits
  edit_slnx.lua       .slnx XML element moves
  edit_project.lua    csproj/fsproj Include path updates
  fsops.lua           filesystem move + open document path updates
  transaction.lua     backup / atomic write / rollback
test/
  run.lua
  fixtures/
```
