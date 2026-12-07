-- Parser/model tests for the solution_tree plugin. Run with:
--   lua test/run.lua
local script = arg and arg[0] or "test/run.lua"
local root = script:gsub("[/\\]test[/\\][^/\\]+$", "")
if root == script or root == "" then root = "." end

package.preload["plugins.solution_tree.model"] = function()
  return assert(loadfile(root .. "/solution_tree/model.lua"))()
end
package.preload["plugins.solution_tree.parser_sln"] = function()
  return assert(loadfile(root .. "/solution_tree/parser_sln.lua"))()
end
package.preload["plugins.solution_tree.project_files"] = function()
  return assert(loadfile(root .. "/solution_tree/project_files.lua"))()
end
package.preload["plugins.solution_tree.xml"] = function()
  return assert(loadfile(root .. "/solution_tree/xml.lua"))()
end
package.preload["plugins.solution_tree.parser_slnx"] = function()
  return assert(loadfile(root .. "/solution_tree/parser_slnx.lua"))()
end
package.preload["plugins.solution_tree.state"] = function()
  return assert(loadfile(root .. "/solution_tree/state.lua"))()
end
package.preload["plugins.solution_tree.edit_project"] = function()
  return assert(loadfile(root .. "/solution_tree/edit_project.lua"))()
end
package.preload["plugins.solution_tree.edit_sln"] = function()
  return assert(loadfile(root .. "/solution_tree/edit_sln.lua"))()
end
package.preload["plugins.solution_tree.edit_slnx"] = function()
  return assert(loadfile(root .. "/solution_tree/edit_slnx.lua"))()
end

local model = require "plugins.solution_tree.model"
local parser = require "plugins.solution_tree.parser_sln"
local parser_slnx = require "plugins.solution_tree.parser_slnx"
local project_files = require "plugins.solution_tree.project_files"
local state = require "plugins.solution_tree.state"
local xml = require "plugins.solution_tree.xml"
local edit_project = require "plugins.solution_tree.edit_project"
local edit_sln = require "plugins.solution_tree.edit_sln"
local edit_slnx = require "plugins.solution_tree.edit_slnx"

local failures = 0
local checks = 0

local function check(condition, message, ...)
  checks = checks + 1
  if not condition then
    failures = failures + 1
    io.write("FAIL: ", string.format(message, ...), "\n")
  end
end

local function eq(actual, expected, message)
  check(actual == expected, "%s (expected %q, got %q)",
    message or "value", tostring(expected), tostring(actual))
end

local function child(node, name)
  if not node then return nil end
  for _, item in ipairs(node.children) do
    if item.name == name then return item end
  end
end

-- normalize_path -------------------------------------------------------------
eq(model.normalize_path("src\\App\\App.csproj"), "src/App/App.csproj", "backslashes")
eq(model.normalize_path("a/./b/../c"), "a/c", "dot segments")
eq(model.normalize_path("../x"), "../x", "leading parent")
eq(model.normalize_path("/a/../b"), "/b", "absolute dot segments")
eq(model.normalize_path("C:\\foo\\..\\bar"), "C:/bar", "windows drive")

-- relative_path --------------------------------------------------------------
eq(model.relative_path("/a/b", "/a/c/d"), "../c/d", "relative sibling")
eq(model.relative_path("/a/b", "/a/b"), ".", "relative same")

-- solution label mapping -----------------------------------------------------
eq(model.type_label_for_path("src/App/App.csproj"), "C#", "csproj label")
eq(model.type_label_for_path("src/Domain/Domain.fsproj"), "F#", "fsproj label")
eq(model.project_kind_from_path("x.csproj"), "csproj", "csproj kind")
eq(model.project_kind_from_path("x.fsproj"), "fsproj", "fsproj kind")
eq(model.project_kind_from_path("x.vbproj"), nil, "vbproj unsupported")

-- basic .sln ----------------------------------------------------------------
local fixture = root .. "/test/fixtures/basic.sln"
local tree = assert(parser.parse(fixture))
eq(tree.counts.projects, 3, "project count")
eq(tree.counts.folders, 2, "folder count")
eq(tree.counts.files, 1, "file count")
eq(#tree.root.children, 2, "root children")

local src = child(tree.root, "src")
local tests = child(tree.root, "tests")
check(src and src.kind == "folder", "src is folder")
check(tests and tests.kind == "folder", "tests is folder")
eq(tree.root.children[1].name, "src", "folders sorted by name")

local app = child(src, "App")
local domain = child(src, "Domain")
local global_json = child(src, "global.json")
local app_tests = child(tests, "App.Tests")

check(app and app.kind == "project", "App is project")
check(domain and domain.kind == "project", "Domain is project")
check(app_tests and app_tests.kind == "project", "App.Tests is project")
check(global_json and global_json.kind == "file", "global.json is file")

eq(app.type_label, "C#", "App label")
eq(domain.type_label, "F#", "Domain label")
eq(app.path, "src/App/App.csproj", "App path")
eq(domain.path, "src/Domain/Domain.fsproj", "Domain path")
eq(app.supported, true, "App supported")
eq(domain.supported, true, "Domain supported")
eq(app.abs_path, model.join_path(tree.dir, "src/App/App.csproj"), "App abs path")

check(app.parent == src, "App parent is src")
check(domain.parent == src, "Domain parent is src")
check(app_tests.parent == tests, "App.Tests parent is tests")
check(global_json.parent == src, "global.json parent is src")
eq(src.children[1].name, "App", "projects sorted before files")
eq(src.children[2].name, "Domain", "second project")

-- XML parser ----------------------------------------------------------------
local xml_text = '<?xml version="1.0"?><Solution><Folder Name="/src/"><Project Path="a.csproj"/></Folder></Solution>'
local xml_doc = assert(xml.parse(xml_text))
eq(xml_doc.name, "Solution", "xml root")
eq(#xml_doc.children, 1, "xml root children")
local xml_folder = xml_doc.children[1]
eq(xml_folder.name, "Folder", "xml folder")
eq(xml_folder.attrs.Name, "/src/", "xml folder attr")
local xml_project = xml_folder.children[1]
eq(xml_project.name, "Project", "xml project")
eq(xml_project.attrs.Path, "a.csproj", "xml project attr")
eq(xml_project.self_closing, true, "xml self closing")

local span_text = '<a x="1">hi</a>'
local span_node = assert(xml.parse(span_text))
eq(span_text:sub(span_node.start_pos, span_node.open_end_pos), '<a x="1">', "xml open span")
eq(span_text:sub(span_node.attr_spans.x.value_start, span_node.attr_spans.x.value_end), "1", "xml attr span")
eq(span_node.text, "hi", "xml text")
eq(span_text:sub(span_node.close_start_pos, span_node.end_pos), "</a>", "xml close span")

local entity_node = assert(xml.parse([=[<r a='&lt;x&gt;'><!-- <ignored/> --><b><![CDATA[1<2]]></b>tail</r>]=]))
eq(entity_node.attrs.a, "<x>", "xml entities")
eq(#entity_node.children, 1, "xml comments ignored")
eq(entity_node.children[1].text, "1<2", "xml CDATA")
check(entity_node.text:find("tail", 1, true) ~= nil, "xml text after child")

local bom_xml = assert(xml.parse("\239\187\191<r><a/></r>"))
eq(bom_xml.name, "r", "xml BOM")

-- .slnx ---------------------------------------------------------------------
local slnx = assert(parser_slnx.parse(root .. "/test/fixtures/basic.slnx"))
eq(slnx.counts.projects, 4, "slnx project count")
eq(slnx.counts.folders, 3, "slnx folder count")
eq(slnx.counts.files, 1, "slnx file count")
eq(#slnx.root.children, 2, "slnx root children")

local slnx_src = child(slnx.root, "src")
local slnx_tests = child(slnx.root, "tests")
local slnx_nested = child(slnx_src, "Nested")
local slnx_app = child(slnx_src, "App")
local slnx_domain = child(slnx_src, "Domain")
local slnx_global = child(slnx_src, "global.json")
local slnx_tests_project = child(slnx_tests, "App.Tests")

check(slnx_src and slnx_src.kind == "folder", "slnx src folder")
check(slnx_nested and slnx_nested.kind == "folder", "slnx nested folder")
check(slnx_tests_project and slnx_tests_project.kind == "project", "slnx tests project")
eq(slnx_nested.parent, slnx_src, "slnx nested parent")
eq(child(slnx_nested, "Nested").parent, slnx_nested, "slnx nested project parent")
eq(slnx_app.type_label, "C#", "slnx App label")
eq(slnx_domain.type_label, "F#", "slnx Domain label")
eq(slnx_app.path, "src/App/App.csproj", "slnx App path")
check(slnx_global and slnx_global.kind == "file", "slnx global file")

local bom_slnx = assert(parser_slnx.parse_text("\239\187\191" .. [[
<Solution><Project Path="App.csproj" /></Solution>
]], "/tmp/bom.slnx"))
eq(bom_slnx.counts.projects, 1, "slnx BOM")

local multi_folder = assert(parser_slnx.parse_text([[
<Solution>
  <Folder Name="/one/two/">
    <Project Path="src/App/App.csproj" />
  </Folder>
</Solution>
]], "/tmp/multi.slnx"))
local one = child(multi_folder.root, "one")
local two = one and child(one, "two")
check(one and two, "slnx multi segment folders")
eq(multi_folder.counts.folders, 2, "slnx multi folder count")
eq(child(two, "App").parent, two, "slnx multi folder project parent")

local duplicate_slnx = assert(parser_slnx.parse_text([[
<Solution>
  <Folder Name="a"><Project Path="App.csproj" /></Folder>
  <Folder Name="b"><Project Path="App.csproj" /></Folder>
</Solution>
]], "/tmp/dup.slnx"))
eq(duplicate_slnx.counts.projects, 1, "slnx duplicate project ignored")

local no_projects_slnx, no_projects_err = parser_slnx.parse_text([[
<Solution><Folder Name="empty" /></Solution>
]], "/tmp/none.slnx")
check(no_projects_slnx == nil, "slnx without projects rejected")
check(type(no_projects_err) == "string" and no_projects_err:find("no projects"), "slnx no projects error")

-- BOM -----------------------------------------------------------------------
local file = assert(io.open(fixture, "rb"))
local raw = file:read("*a")
file:close()
local bom_tree = assert(parser.parse_text("\239\187\191" .. raw, fixture))
eq(bom_tree.counts.projects, 3, "BOM project count")

-- nested solution folders ----------------------------------------------------
local nested_text = [[
Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "rootFolder", "rootFolder", "{A1111111-1111-1111-1111-111111111111}"
EndProject
Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "childFolder", "childFolder", "{A2222222-2222-2222-2222-222222222222}"
EndProject
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Deep", "rootFolder\childFolder\Deep.csproj", "{A3333333-3333-3333-3333-333333333333}"
EndProject
Global
	GlobalSection(NestedProjects) = preSolution
		{A2222222-2222-2222-2222-222222222222} = {A1111111-1111-1111-1111-111111111111}
		{A3333333-3333-3333-3333-333333333333} = {A2222222-2222-2222-2222-222222222222}
	EndGlobalSection
EndGlobal
]]
local nested_tree = assert(parser.parse_text(nested_text, "/tmp/nested.sln"))
local root_folder = child(nested_tree.root, "rootFolder")
local child_folder = child(root_folder, "childFolder")
check(root_folder and child_folder, "nested folders exist")
eq(child_folder.parent, root_folder, "child folder parent")
eq(child(child_folder, "Deep").parent, child_folder, "deep project parent")

-- unsupported project types remain visible but unsupported -------------------
local vcx_text = [[
Project("{8BC9CEB8-8B4A-11D0-8D11-00A0C91BC942}") = "Native", "native\native.vcxproj", "{44444444-4444-4444-4444-444444444444}"
EndProject
]]
local vcx = assert(parser.parse_text(vcx_text, "/tmp/native.sln"))
local native = vcx.root.children[1]
eq(native.kind, "project", "vcx project kind")
eq(native.supported, false, "vcx unsupported")
eq(native.project_kind, nil, "vcx project_kind")

-- no projects ---------------------------------------------------------------
local empty_tree, empty_err = parser.parse_text("Global\nEndGlobal\n", "/tmp/empty.sln")
check(empty_tree == nil, "empty solution rejected")
check(type(empty_err) == "string" and empty_err:find("no projects"), "empty error message")

-- duplicate GUIDs -----------------------------------------------------------
local dup_text = [[
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "App", "App.csproj", "{55555555-5555-5555-5555-555555555555}"
EndProject
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "AppAgain", "Again.csproj", "{55555555-5555-5555-5555-555555555555}"
EndProject
]]
local dup = assert(parser.parse_text(dup_text, "/tmp/dup.sln"))
eq(dup.counts.projects, 1, "duplicate GUID ignored")
eq(dup.root.children[1].name, "App", "first duplicate wins")

-- find_solutions with a fake filesystem -------------------------------------
local previous_system = system
local directories = {
  ["/work/proj"] = { "notes.txt", "Zed.sln", "App.sln", "Beta.slnx" },
  ["/work"] = {},
  ["/"] = {},
}
system = {
  list_dir = function(path) return directories[path] end,
}
local found = model.find_solutions("/work/proj")
eq(#found, 3, "found three solutions")
eq(found[1], "/work/proj/App.sln", "solutions sorted")
eq(found[2], "/work/proj/Beta.slnx", "solutions sorted 2")
eq(found[3], "/work/proj/Zed.sln", "solutions sorted 3")

directories["/work/proj"] = { "notes.txt" }
directories["/work"] = { "Root.sln" }
local ancestor = model.find_solutions("/work/proj")
eq(#ancestor, 1, "ancestor solution found")
eq(ancestor[1], "/work/Root.sln", "ancestor path")
system = previous_system

-- project file tree ----------------------------------------------------------
local project_dirs = {
  ["/proj"] = { "Models", "Program.cs", "bin", ".DS_Store", "App.csproj" },
  ["/proj/Models"] = { "Sub", "User.cs" },
  ["/proj/Models/Sub"] = {},
  ["/proj/bin"] = { "Debug" },
}
local project_info = {
  ["/proj"] = { type = "dir" },
  ["/proj/Models"] = { type = "dir" },
  ["/proj/bin"] = { type = "dir" },
  ["/proj/Models/Sub"] = { type = "dir" },
  ["/proj/App.csproj"] = { type = "file" },
  ["/proj/Program.cs"] = { type = "file" },
  ["/proj/Models/User.cs"] = { type = "file" },
  ["/proj/.DS_Store"] = { type = "file" },
}
system = {
  list_dir = function(path) return project_dirs[path] end,
  get_file_info = function(path) return project_info[path] end,
}

local cs_project = {
  kind = "project",
  name = "App",
  abs_path = "/proj/App.csproj",
  project_kind = "csproj",
  supported = true,
  children = {},
  loaded = false,
  expanded = false,
}
check(project_files.ensure_loaded(cs_project, {}), "csproj loaded")
eq(cs_project.loaded, true, "csproj loaded flag")
eq(#cs_project.children, 3, "csproj children count")
eq(cs_project.children[1].name, "Models", "folder first")
eq(cs_project.children[1].kind, "folder", "Models is folder")
eq(cs_project.children[2].name, "App.csproj", "files sorted 1")
eq(cs_project.children[3].name, "Program.cs", "files sorted 2")
check(child(cs_project, "bin") == nil, "bin skipped")
check(child(cs_project, ".DS_Store") == nil, "DS_Store skipped")

local models = child(cs_project, "Models")
check(project_files.ensure_loaded(models, {}), "folder loaded")
eq(#models.children, 2, "folder children count")
eq(models.children[1].name, "Sub", "nested folder first")
eq(models.children[2].name, "User.cs", "nested file")
eq(models.children[2].rel_path, "Models/User.cs", "nested relative path")
eq(models.children[2].abs_path, "/proj/Models/User.cs", "nested abs path")

-- reload preserves expansion/loaded state and merges new entries
project_dirs["/proj"] = { "Models", "Program.cs", "NewFile.cs", "bin", ".DS_Store", "App.csproj" }
project_info["/proj/NewFile.cs"] = { type = "file" }
project_files.reload(cs_project, {})
eq(#cs_project.children, 4, "reload child count")
eq(child(cs_project, "Models"), models, "reload keeps folder object")
eq(models.loaded, true, "reload keeps folder loaded")
check(child(cs_project, "NewFile.cs") ~= nil, "reload adds new file")

-- F# compile order -----------------------------------------------------------
local order_text = [[
<Project>
  <!-- <Compile Include="Comment.fs" /> -->
  <ItemGroup>
    <Compile Include="Zeta.fs" />
    <Compile Include="Alpha.fs" />
    <Compile Include="Sub\Beta.fs" />
    <Compile Include="$(Generated)\Ignored.fs" />
    <Compile Include="Program.fs" />
  </ItemGroup>
</Project>
]]
local order = project_files.fsharp_compile_order_text(order_text, "/fs")
eq(#order, 4, "compile order count")
eq(order[1], "/fs/Zeta.fs", "compile order 1")
eq(order[2], "/fs/Alpha.fs", "compile order 2")
eq(order[3], "/fs/Sub/Beta.fs", "compile order 3")
eq(order[4], "/fs/Program.fs", "compile order 4")

local fs_dirs = {
  ["/fs"] = { "Alpha.fs", "Zeta.fs", "Program.fs", "Other.fs", "Sub", "Empty", "bin", "App.fsproj" },
  ["/fs/Sub"] = { "Beta.fs" },
  ["/fs/Empty"] = {},
  ["/fs/bin"] = {},
}
local fs_info = {
  ["/fs/Sub"] = { type = "dir" },
  ["/fs/Empty"] = { type = "dir" },
  ["/fs/bin"] = { type = "dir" },
  ["/fs/Alpha.fs"] = { type = "file" },
  ["/fs/Zeta.fs"] = { type = "file" },
  ["/fs/Program.fs"] = { type = "file" },
  ["/fs/Other.fs"] = { type = "file" },
  ["/fs/App.fsproj"] = { type = "file" },
  ["/fs/Sub/Beta.fs"] = { type = "file" },
}
system = {
  list_dir = function(path) return fs_dirs[path] end,
  get_file_info = function(path) return fs_info[path] end,
}

local fs_project = {
  kind = "project",
  name = "FSharp",
  abs_path = "/fs/App.fsproj",
  project_kind = "fsproj",
  supported = true,
  children = {},
  loaded = false,
  expanded = false,
}
project_files.set_compile_order(fs_project, order)
check(project_files.ensure_loaded(fs_project, {}), "fsproj loaded")

local expected = {
  "Zeta.fs", "Alpha.fs", "Sub", "Program.fs", "Empty", "App.fsproj", "Other.fs",
}
eq(#fs_project.children, #expected, "fsproj children count")
for index, name in ipairs(expected) do
  eq(fs_project.children[index].name, name, "fsproj order " .. index)
end

local sub = child(fs_project, "Sub")
check(project_files.ensure_loaded(sub, {}), "fsproj sub loaded")
eq(sub.children[1].name, "Beta.fs", "fsproj sub file")
eq(sub.children[1].rel_path, "Sub/Beta.fs", "fsproj sub rel path")

system = previous_system

-- recursive downward search -------------------------------------------------
local search_dirs = {
  ["/repo"] = { "src", "bin", "obj", ".git", "README.md" },
  ["/repo/src"] = { "App.sln", "nested" },
  ["/repo/src/nested"] = { "Other.slnx" },
  ["/repo/bin"] = { "Fake.sln" },
  ["/repo/obj"] = { "Fake2.sln" },
  ["/repo/.git"] = { "Hidden.slnx" },
}
local search_info = {
  ["/repo/src"] = { type = "dir" },
  ["/repo/src/nested"] = { type = "dir" },
  ["/repo/bin"] = { type = "dir" },
  ["/repo/obj"] = { type = "dir" },
  ["/repo/.git"] = { type = "dir" },
  ["/repo/README.md"] = { type = "file" },
  ["/repo/src/App.sln"] = { type = "file" },
  ["/repo/src/nested/Other.slnx"] = { type = "file" },
  ["/repo/bin/Fake.sln"] = { type = "file" },
  ["/repo/obj/Fake2.sln"] = { type = "file" },
}
system = {
  list_dir = function(path) return search_dirs[path] end,
  get_file_info = function(path) return search_info[path] end,
}

local downward = model.find_solutions_anywhere("/repo")
eq(#downward, 1, "downward nearest level count")
eq(downward[1], "/repo/src/App.sln", "downward nearest level path")

search_dirs["/repo/src"] = { "nested" }
local deeper = model.find_solutions_anywhere("/repo")
eq(#deeper, 1, "downward deeper level count")
eq(deeper[1], "/repo/src/nested/Other.slnx", "downward deeper path")

search_dirs["/repo"] = { "Root.sln", "src", "bin" }
local direct = model.find_solutions_anywhere("/repo")
eq(#direct, 1, "direct solution wins")
eq(direct[1], "/repo/Root.sln", "direct solution path")

search_dirs["/repo"] = { "src", "bin", "obj" }
local too_deep = model.find_solutions_anywhere("/repo", { max_depth = 1 })
eq(#too_deep, 0, "search depth limit")

search_dirs["/repo/generated"] = { "Generated.sln" }
search_info["/repo/generated"] = { type = "dir" }
search_info["/repo/generated/Generated.sln"] = { type = "file" }
search_dirs["/repo"] = { "src", "generated" }
local skipped = model.find_solutions_anywhere("/repo", { skip_dirs = { "generated" } })
eq(#skipped, 1, "custom skip dirs")
eq(skipped[1], "/repo/src/nested/Other.slnx", "custom skip keeps real solution")

system = nil

-- persistence helpers -------------------------------------------------------
local root_node = {
  kind = "solution", key = "root", expanded = true, children = {},
}
local project_node = {
  kind = "project", key = "project:p1", expanded = false,
  supported = true, loaded = false, children = {}, parent = root_node,
}
root_node.children[1] = project_node

local captured = state.capture(root_node, project_node, "solution")
eq(captured.expanded["root"], true, "state captures root")
eq(captured.expanded["project:p1"], false, "state captures project")
eq(captured.selected, "project:p1", "state captures selected")
eq(captured.panel, "solution", "state captures panel")

state.apply_expansion(root_node, {
  expanded = { ["root"] = false, ["project:p1"] = true },
})
eq(root_node.expanded, false, "state applies root expansion")
eq(project_node.expanded, true, "state applies project expansion")

local loaded_count = 0
local function fake_loader(node)
  loaded_count = loaded_count + 1
  node.loaded = true
  node.children = {
    {
      kind = "file", name = "Program.cs", abs_path = "/p/Program.cs",
      expanded = false, children = {}, parent = node,
    },
  }
end

local new_root = {
  kind = "solution", key = "root", expanded = true, children = {},
}
local new_project = {
  kind = "project", key = "project:p1", expanded = false,
  supported = true, loaded = false, children = {}, parent = new_root,
}
new_root.children[1] = new_project

local selected = state.restore(new_root, {
  expanded = { ["root"] = true, ["project:p1"] = true },
  selected = "project:p1",
}, fake_loader)
eq(loaded_count, 1, "state restore loads expanded project")
eq(new_project.loaded, true, "state restore marks loaded")
eq(new_project.expanded, true, "state restore expands project")
eq(selected, new_project, "state restore selected project")

local recent_data = { recent = {} }
state.remember(recent_data, "/a.sln", 2)
state.remember(recent_data, "/b.sln", 2)
state.remember(recent_data, "/a.sln", 2)
eq(recent_data.last_solution, "/a.sln", "recent last solution")
eq(#recent_data.recent, 2, "recent limit")
eq(recent_data.recent[1], "/a.sln", "recent move to front")
eq(recent_data.recent[2], "/b.sln", "recent keeps other")

-- project include path updates ---------------------------------------------
local csproj_text = [[
<Project Sdk="Microsoft.NET.Sdk">
  <ItemGroup>
    <Compile Include="Old\File.cs" />
    <Compile Include="Old\Nested\A.cs" />
    <None Include="Other\File.txt" />
    <Compile Remove="Old\Removed.cs" />
  </ItemGroup>
</Project>
]]
local one_file, one_count = edit_project.move_include_text(
  csproj_text, "Old/File.cs", "New/File.cs")
eq(one_count, 1, "edit_project file count")
check(one_file:find('Include="New\\File.cs"', 1, true) ~= nil, "edit_project file path")
check(one_file:find('Include="Old\\Nested\\A.cs"', 1, true) ~= nil, "edit_project untouched")

local moved_folder, folder_count = edit_project.move_include_text(
  csproj_text, "Old", "New")
eq(folder_count, 3, "edit_project folder count")
check(moved_folder:find('Include="New\\File.cs"', 1, true) ~= nil, "edit_project folder file")
check(moved_folder:find('Include="New\\Nested\\A.cs"', 1, true) ~= nil, "edit_project folder nested")
check(moved_folder:find('Remove="New\\Removed.cs"', 1, true) ~= nil, "edit_project remove")
check(moved_folder:find('Include="Other\\File.txt"', 1, true) ~= nil, "edit_project other untouched")

local slash_text = '<Project><Compile Include="Old/File.cs" /></Project>'
local slash_new, slash_count = edit_project.move_include_text(
  slash_text, "Old", "New")
eq(slash_count, 1, "edit_project slash count")
check(slash_new:find('Include="New/File.cs"', 1, true) ~= nil, "edit_project slash preserved")

local invalid_new, invalid_count, invalid_err = edit_project.move_include_text(
  "<Project><Compile Include='x'></Project>", "Old", "New")
check(invalid_new == nil or invalid_count == 0, "edit_project malformed input")

-- .sln NestedProjects edits ------------------------------------------------
local source_guid = "11111111-1111-1111-1111-111111111111"
local folder_guid = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
local other_folder = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
local sln_text = "Microsoft Visual Studio Solution File\r\n"
  .. "Global\r\n"
  .. "\tGlobalSection(NestedProjects) = preSolution\r\n"
  .. "\t\t{" .. source_guid .. "} = {" .. folder_guid .. "}\r\n"
  .. "\tEndGlobalSection\r\n"
  .. "EndGlobal\r\n"

local moved_sln = assert(edit_sln.move_text(sln_text, source_guid, other_folder))
check(moved_sln:find("{" .. source_guid .. "} = {" .. other_folder .. "}", 1, true) ~= nil,
  "edit_sln new mapping")
check(moved_sln:find("{" .. source_guid .. "} = {" .. folder_guid .. "}", 1, true) == nil,
  "edit_sln old mapping removed")
check(moved_sln:find("\r\n", 1, true) ~= nil, "edit_sln CRLF")

local root_sln = assert(edit_sln.move_text(sln_text, source_guid, nil))
check(root_sln:find(source_guid, 1, true) == nil, "edit_sln root removes mapping")

local no_section = "Global\r\nEndGlobal\r\n"
local added_section = assert(edit_sln.move_text(no_section, source_guid, other_folder))
check(added_section:find("GlobalSection(NestedProjects)", 1, true) ~= nil,
  "edit_sln adds section")
check(added_section:find("{" .. source_guid .. "} = {" .. other_folder .. "}", 1, true) ~= nil,
  "edit_sln adds mapping")

-- .slnx element moves -------------------------------------------------------
local slnx_text = [[
<Solution>
  <Folder Name="/a/">
    <Project Path="App.csproj" />
  </Folder>
  <Folder Name="/b/">
    <File Path="readme.md" />
  </Folder>
</Solution>
]]
local slnx_doc = assert(xml.parse(slnx_text))
local folder_a = slnx_doc.children[1]
local folder_b = slnx_doc.children[2]
local project_el = folder_a.children[1]
local moved_xml = assert(edit_slnx.move_element_text(slnx_text, project_el, folder_b))
local moved_tree = assert(parser_slnx.parse_text(moved_xml, "/tmp/moved.slnx"))
local new_a = child(moved_tree.root, "a")
local new_b = child(moved_tree.root, "b")
check(child(new_a, "App") == nil, "edit_slnx removed from source")
check(child(new_b, "App") ~= nil, "edit_slnx added to target")

local self_closing_text = [[
<Solution>
  <Folder Name="/a/">
    <Project Path="App.csproj" />
  </Folder>
  <Folder Name="/b/" />
</Solution>
]]
local self_doc = assert(xml.parse(self_closing_text))
local self_moved = assert(edit_slnx.move_element_text(
  self_closing_text, self_doc.children[1].children[1], self_doc.children[2]))
local self_tree = assert(parser_slnx.parse_text(self_moved, "/tmp/self.slnx"))
local self_b = child(self_tree.root, "b")
check(child(self_b, "App") ~= nil, "edit_slnx self-closing target")

local cycle_err = edit_slnx.move_element_text(slnx_text, folder_a, project_el)
check(cycle_err == nil, "edit_slnx rejects moving into a child")

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
