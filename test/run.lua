-- Test runner. From the repo root, run both:
--   nvim -l test/run.lua      (LuaJIT, as in Neovim)
--   texlua test/run.lua       (Lua 5.3, as in LuaTeX)
-- Add --write to regenerate each fixture's expected.lua from the current
-- code. Read the git diff of expected.lua before committing it.

local write_mode = false
for _, a in ipairs(arg or {}) do
    if a == "--write" then
        write_mode = true
    end
end

-- Locate the repo from this file's path.
local cwd = vim and vim.uv.cwd() or lfs.currentdir() -- luacheck: ignore
local script = debug.getinfo(1, "S").source:sub(2)
if script:sub(1, 1) ~= "/" then
    script = cwd .. "/" .. script
end
local repo = script:match("^(.*)/test/[^/]*$")

-- LuaTeX ignores package.path, so add a searcher (as datum-tex.lua does).
local searchers = package.searchers or package.loaders
table.insert(searchers, 2, function(name)
    local file, err = package.searchpath(name, repo .. "/lua/?.lua;" .. repo .. "/test/?.lua")
    if not file then
        return "\n\t[test searcher] " .. err
    end
    return assert(loadfile(file)), file
end)

local fs = vim and require("datum.fs") or require("datum.core.fs_lfs")
local index = require("datum.core.index")
local parse = require("datum.core.parse")
local root = require("datum.core.root")
local ser = require("serialize")

-- io.write, not print: under nvim -l, print does not end the line.
local function say(s)
    io.write(s, "\n")
end

local runtime = vim and "nvim -l (" .. (jit and jit.version or _VERSION) .. ")" or "texlua (" .. _VERSION .. ")"
say("datum tests under " .. runtime)

local failures, passes = 0, 0
local function check(name, ok, detail)
    if ok then
        passes = passes + 1
    else
        failures = failures + 1
        say("FAIL " .. name .. (detail and (": " .. detail) or ""))
    end
end
local function eq(name, expected, actual)
    local d = ser.diff(expected, actual)
    check(name, d == nil, d)
end

-- Unit tests ---------------------------------------------------------------

eq("strip_comment plain", "a \\dref{x} ", parse.strip_comment("a \\dref{x} % note"))
eq("strip_comment escaped", "50\\% of it ", parse.strip_comment("50\\% of it % note"))
eq("strip_comment double backslash", "line\\\\", parse.strip_comment("line\\\\% note"))
eq("strip_comment none", "no comment", parse.strip_comment("no comment"))
eq("split_lines crlf", { "a", "b" }, parse.split_lines("a\r\nb\r\n"))
eq("split_lines no final newline", { "a", "", "b" }, parse.split_lines("a\n\nb"))
eq("split_lines empty", {}, parse.split_lines(""))
for _, s in ipairs({ "shear-stress", "a", "a1-b2" }) do
    check("is_slug " .. s, parse.is_slug(s))
end
for _, s in ipairs({ "Shear", "a--b", "-a", "a-", "a_b", "a.b", "" }) do
    check("not is_slug " .. s, not parse.is_slug(s))
end
check("is_id", parse.is_id("d:x4ra") and parse.is_id("d:1") and not parse.is_id("d:") and not parse.is_id("x4ra"))
check("not a note without \\datum", parse.parse_note({ "\\begin{card}{d:aaaa}", "x", "\\end{card}" }) == nil)
check("\\datum in a comment does not count", parse.parse_note({ "% \\datum{x}" }) == nil)

local fixtures = repo .. "/test/fixtures"
eq("find_root from a subfolder", fixtures .. "/basic/notes", root.find_root(fixtures .. "/basic/notes/fluids", fs))
eq("find_root at the root", fixtures .. "/basic/notes", root.find_root(fixtures .. "/basic/notes/", fs))
eq("find_root with no marker", nil, root.find_root("/proc/self", fs))

-- Language server ----------------------------------------------------------

local server = require("datum.core.server")

local function start(notes_root, encodings, file_fs)
    local sent = {}
    local srv = server.new({
        root = notes_root,
        fs = file_fs or fs,
        send = function(method, params)
            sent[#sent + 1] = { method = method, params = params }
        end,
    })
    srv:request("initialize", { capabilities = { general = { positionEncodings = encodings } } })
    srv:notify("initialized", {})
    return srv, sent
end

do
    local basic = fixtures .. "/basic/notes"
    local srv, sent = start(basic, { "utf-8", "utf-16" })
    eq("server picks utf-8 when offered", "utf-8", srv.encoding)
    eq("no diagnostics published for a clean folder", 0, #sent)

    local uri = server.path_to_uri(basic .. "/fluids/bernoulli.tex")
    local text = fs.read(basic .. "/fluids/bernoulli.tex")
    srv:notify("textDocument/didOpen", { textDocument = { uri = uri, text = text, version = 1 } })
    local lines = parse.split_lines(text)
    -- Position of `needle` (+ shift bytes) on 1-based line lnum of bernoulli.tex.
    local function at(lnum, needle, shift)
        local col = assert(lines[lnum]:find(needle, 1, true), needle)
        return { textDocument = { uri = uri }, position = { line = lnum - 1, character = col - 1 + (shift or 0) } }
    end
    local function uri_of(rel)
        return server.path_to_uri(basic .. "/" .. rel)
    end

    local def = srv:request("textDocument/definition", at(9, "pressure"))
    eq("definition of \\dref goes to the note", { uri_of("pressure.tex"), 0 }, { def.uri, def.range.start.line })
    def = srv:request("textDocument/definition", at(9, "\\dref"))
    eq("definition works on the backslash", uri_of("pressure.tex"), def.uri)
    def = srv:request("textDocument/definition", at(13, "d:pres"))
    eq("definition of \\dembed goes to the card", { uri_of("pressure.tex"), 7 }, { def.uri, def.range.start.line })
    eq("no definition inside a comment", nil, srv:request("textDocument/definition", at(9, "ghost")))
    eq("no definition off a link", nil, srv:request("textDocument/definition", at(9, "Needs")))

    local pressure = server.path_to_uri(basic .. "/pressure.tex")
    local refs = srv:request("textDocument/references", { textDocument = { uri = pressure }, position = { line = 0, character = 0 } })
    eq("note backlinks: refs and embeds of its cards", 6, #refs)
    refs = srv:request("textDocument/references", { textDocument = { uri = pressure }, position = { line = 8, character = 0 } })
    eq("card backlinks: its embeds", 2, #refs)
    eq("backlink range covers the link", { line = 12, character = 0 }, refs[1].range.start)
    refs = srv:request("textDocument/references", at(13, "d:pres"))
    eq("references from an embed", 2, #refs)

    local hover = srv:request("textDocument/hover", at(9, "pressure"))
    check("hover on \\dref shows the title", hover.contents.value:find("**Pressure**", 1, true) ~= nil)
    hover = srv:request("textDocument/hover", at(13, "d:pres"))
    check("hover on \\dembed shows the card", hover.contents.value:find("force per unit area", 1, true) ~= nil)

    local function complete(line)
        local edited = text .. line .. "\n"
        srv:notify("textDocument/didChange", { textDocument = { uri = uri }, contentChanges = { { text = edited } } })
        local n = #parse.split_lines(edited)
        return srv:request("textDocument/completion", {
            textDocument = { uri = uri },
            position = { line = n - 1, character = #line },
        })
    end
    local result = complete("See \\dref{pre")
    local labels = {}
    for _, item in ipairs(result.items) do
        labels[#labels + 1] = item.label
    end
    eq("\\dref{ completes slugs", { "bernoulli", "energy-conservation", "pressure" }, labels)
    -- The typed line is appended after the file's lines, so its 0-based number is #lines.
    eq("completion replaces the typed text", { line = #lines, character = 10 }, result.items[1].textEdit.range.start)
    result = complete("\\dembed[requires]{")
    eq("\\dembed{ completes card ids", 3, #result.items)
    check("card items insert the id", result.items[1].textEdit.newText:match("^d:") ~= nil)
    result = complete("\\dref[re")
    eq("\\dref[ completes link types", "requires", result.items[1].label)
    eq("no completion in a comment", nil, complete("% \\dref{"))
    eq("no completion elsewhere", nil, complete("plain text {"))

    eq("workspace symbols: notes and cards", 6, #srv:request("workspace/symbol", { query = "" }))
    eq("workspace symbols filter", 1, #srv:request("workspace/symbol", { query = "bernoulli's" }))
    local _, err = srv:request("textDocument/rename", {})
    eq("unknown request is an error", -32601, err and err.code)

    -- UTF-16 positions, for clients that don't offer UTF-8.
    local srv16 = start(basic, { "utf-16" })
    eq("server falls back to utf-16", "utf-16", srv16.encoding)
    local doc = "Größe \\dref{pressure}\nGrößer \\dref{pr"
    srv16:notify("textDocument/didOpen", { textDocument = { uri = uri, text = doc, version = 1 } })
    def = srv16:request("textDocument/definition", { textDocument = { uri = uri }, position = { line = 0, character = 8 } })
    eq("utf-16 definition after non-ASCII text", uri_of("pressure.tex"), def and def.uri)
    result = srv16:request("textDocument/completion", { textDocument = { uri = uri }, position = { line = 1, character = 15 } })
    eq("utf-16 completion range", 13, result.items[1].textEdit.range.start.character)
end

do
    local errs = fixtures .. "/errors/notes"
    local _, sent = start(errs, { "utf-8" })
    local by_file = {}
    for _, msg in ipairs(sent) do
        by_file[msg.params.uri:match("notes/(.*)$")] = msg.params.diagnostics
    end
    local files = {}
    for f in pairs(by_file) do
        files[#files + 1] = f
    end
    table.sort(files)
    eq("diagnostics published per file", { "Bad_Name.tex", "a/dup.tex", "b/dup.tex", "cards.tex", "links.tex", "mismatch.tex" }, files)
    local d = by_file["links.tex"][1]
    eq("link diagnostic range", { 4, 0, 19, 1, "unknown-target" }, { d.range.start.line, d.range.start.character, d.range["end"].character, d.severity, d.code })
    d = by_file["mismatch.tex"][1]
    eq("line diagnostic covers the line", { 2, 0, 18, 2 }, { d.range.start.line, d.range.start.character, d.range["end"].character, d.severity })

    -- Fixing a problem clears its file's diagnostics on the next save.
    local basic = fixtures .. "/basic/notes"
    local broken = true
    local fake = setmetatable({
        read = function(path)
            local content = fs.read(path)
            if broken and path:match("pressure%.tex$") then
                content = content:gsub("\\end{document}", "\\dref{missing}\n\\end{document}")
            end
            return content
        end,
    }, { __index = fs })
    local srv2, sent2 = start(basic, { "utf-8" }, fake)
    eq("broken note publishes one diagnostic", 1, #sent2[1].params.diagnostics)
    broken = false
    srv2:notify("textDocument/didSave", { textDocument = { uri = server.path_to_uri(basic .. "/pressure.tex") } })
    eq("fixed note clears its diagnostics", { "textDocument/publishDiagnostics", 0 }, { sent2[2].method, #sent2[2].params.diagnostics })
end

eq("uri round trip with spaces and unicode", "/a b/Größe#1.tex", server.uri_to_path(server.path_to_uri("/a b/Größe#1.tex")))

-- Fixtures -----------------------------------------------------------------
-- Each folder in test/fixtures/ holds notes/ and expected.lua: the index the
-- notes must produce (without `root`, which is an absolute path).

local names = {}
for _, entry in ipairs(fs.list(fixtures)) do
    if entry.type == "directory" then
        names[#names + 1] = entry.name
    end
end
table.sort(names)

for _, name in ipairs(names) do
    local dir = fixtures .. "/" .. name
    local result = index.build(dir .. "/notes", fs)
    result.root = nil
    local expected_path = dir .. "/expected.lua"
    if write_mode then
        local file = assert(io.open(expected_path, "w"))
        file:write("-- Generated by `test/run.lua --write`, then reviewed by hand.\n")
        file:write("return " .. ser.serialize(result) .. "\n")
        file:close()
        say("wrote " .. expected_path)
    else
        local chunk = loadfile(expected_path)
        check("fixture " .. name .. " has expected.lua", chunk ~= nil)
        if chunk then
            eq("fixture " .. name, chunk(), result)
        end
    end
end

say(string.format("%d passed, %d failed", passes, failures))
os.exit(failures == 0 and 0 or 1)
