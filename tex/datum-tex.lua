-- TeX side of datum: resolves \dref and \dembed through the core library.

-- LuaTeX ignores package.path, so add a module searcher for the core, which
-- sits in ../lua next to this tex/ folder. TEXMFHOME/tex/latex/datum is a
-- symlink to tex/, so resolve symlinks first to find the real folder.
local function realpath(p)
    local out = ""
    for part in p:gmatch("[^/]+") do
        if part == ".." then
            out = out:match("^(.*)/[^/]*$") or ""
        elseif part ~= "." then
            out = out .. "/" .. part
            local target = lfs.symlinkattributes(out, "target")
            if target then
                if target:sub(1, 1) ~= "/" then
                    target = (out:match("^(.*)/[^/]*$") or "") .. "/" .. target
                end
                out = realpath(target)
            end
        end
    end
    return out
end

-- Found the same way datum.sty loads it (LuaTeX has no debug.getinfo).
local self = kpse.find_file("datum-tex.lua")
if self:sub(1, 1) ~= "/" then
    self = lfs.currentdir() .. "/" .. self
end
local core_path = realpath(self):match("^(.*)/[^/]*$") .. "/../lua/?.lua"
local searchers = package.searchers or package.loaders
table.insert(searchers, 2, function(name)
    if name:sub(1, 11) ~= "datum.core." then
        return nil
    end
    local file, err = package.searchpath(name, core_path)
    if not file then
        return "\n\t[datum searcher] " .. err
    end
    return assert(loadfile(file)), file
end)

local fs = require("datum.core.fs_lfs")
local core_index = require("datum.core.index")
local core_root = require("datum.core.root")
local parse = require("datum.core.parse")

local M = {}
M.depth = 0
M.max_depth = 1

-- Build the index once per compile. The notes folder is the nearest folder
-- holding .datum/; without one, only the compile folder is scanned.
local function index()
    if not M.index then
        local cwd = lfs.currentdir()
        local root = core_root.find_root(cwd, fs)
        M.index = core_index.build(root or cwd, fs, { recursive = root ~= nil })
        if not root then
            texio.write_nl("log", "datum: no .datum/ folder found above " .. cwd .. "; scanning only that folder")
        end
    end
    return M.index
end

local function pdf_path(path)
    return index().root .. "/" .. (path:gsub("%.tex$", ".pdf"))
end

local function warn(msg)
    texio.write_nl("term and log", "Package datum Warning: " .. msg .. " on input line " .. tex.inputlineno .. ".")
    texio.write_nl("term and log", "")
end

--- \dref[type]{slug}: a link to the note's PDF, wherever it sits.
function M.ref(slug)
    local note = index().notes[slug]
    if not note then
        warn("unknown note '" .. slug .. "'")
        tex.sprint("\\DatumUnknownRef{")
        tex.sprint(-2, slug)
        tex.sprint("}")
        return
    end
    tex.sprint("\\href{")
    tex.sprint(-2, pdf_path(note.path))
    tex.sprint("}{")
    tex.sprint(-2, slug)
    tex.sprint("}")
end

--- \dembed[type]{id}: the card itself, or a link to its note past the depth limit.
function M.embed(id)
    local card = index().cards[id]
    if not card then
        tex.error("datum: card '" .. id .. "' not found")
        return
    end
    if M.depth >= M.max_depth then
        M.ref(card.note)
        return
    end
    local title = index().notes[card.note].title
    tex.sprint("\\DatumEmbedBegin{")
    tex.sprint(-2, pdf_path(card.path))
    tex.sprint("}{" .. title .. "}")
    local lines = { "\\begin{card}[" .. card.type .. "]{" .. id .. "}" }
    for _, line in ipairs(parse.split_lines(card.text)) do
        lines[#lines + 1] = line
    end
    lines[#lines + 1] = "\\end{card}"
    lines[#lines + 1] = "\\DatumEmbedEnd"
    tex.print(lines)
end

return M
