-- Build the index of a notes folder. The filesystem is passed in, so the same
-- code runs in Neovim and LuaTeX (see datum.core.fs_lfs and datum.fs).

local parse = require("datum.core.parse")

local M = {}

---@class datum.Fs
---@field list fun(dir: string): {name: string, type: "file"|"directory"|"other"}[] symlinks to files are "file", symlinks to folders "other"; a missing folder gives {}
---@field read fun(path: string): string|nil
---@field is_dir fun(path: string): boolean

---@class datum.Note
---@field path string relative to the root, "/"-separated
---@field title string falls back to the slug
---@field tags string[]
---@field study boolean

---@class datum.Card
---@field note string slug of the defining note
---@field path string file that defines it
---@field type string
---@field start_line integer
---@field end_line integer
---@field text string

---@class datum.Link: datum.ParsedLink
---@field from string slug of the source note
---@field path string file the link is written in

---@class datum.Index
---@field root string
---@field notes table<string, datum.Note>
---@field cards table<string, datum.Card>
---@field links datum.Link[]
---@field diagnostics datum.Diagnostic[]

-- Collect the .tex files under the root, sorted, skipping hidden entries and
-- never following symlinks to folders.
local function walk(fs, root, rel, recursive, out)
    local dir = rel == "" and root or (root .. "/" .. rel)
    local entries = fs.list(dir)
    table.sort(entries, function(a, b)
        return a.name < b.name
    end)
    for _, entry in ipairs(entries) do
        if entry.name:sub(1, 1) ~= "." then
            local path = rel == "" and entry.name or (rel .. "/" .. entry.name)
            if entry.type == "directory" then
                if recursive then
                    walk(fs, root, path, recursive, out)
                end
            elseif entry.type == "file" and entry.name:match("%.tex$") then
                out[#out + 1] = path
            end
        end
    end
end

local function add(index, path, d)
    d.path = path
    index.diagnostics[#index.diagnostics + 1] = d
end

--- Build the index of the notes folder at `root` (an absolute path).
---@param root string
---@param fs datum.Fs
---@param opts? {recursive?: boolean} recursive defaults to true
---@return datum.Index
function M.build(root, fs, opts)
    opts = opts or {}
    local recursive = opts.recursive ~= false
    ---@type datum.Index
    local index = { root = root, notes = {}, cards = {}, links = {}, diagnostics = {} }

    local files = {}
    walk(fs, root, "", recursive, files)

    local slug_files = {} -- slug -> {{path, line}...}, to report duplicates
    local id_cards = {} -- id -> {{path, line}...}

    for _, path in ipairs(files) do
        local content = fs.read(root .. "/" .. path)
        local note = content and parse.parse_note(parse.split_lines(content))
        if note then
            local slug = path:match("([^/]+)%.tex$")
            for _, d in ipairs(note.diagnostics) do
                add(index, path, d)
            end
            if not parse.is_slug(slug) then
                add(index, path, {
                    code = "bad-slug",
                    severity = "warning",
                    line = note.datum_line,
                    message = "file name '" .. slug .. "' breaks the slug rule",
                })
            end
            if note.declared ~= slug then
                add(index, path, {
                    code = "slug-mismatch",
                    severity = "warning",
                    line = note.datum_line,
                    message = "\\datum{" .. note.declared .. "} differs from the file name '" .. slug .. "'",
                })
            end

            slug_files[slug] = slug_files[slug] or {}
            table.insert(slug_files[slug], { path = path, line = note.datum_line })
            -- The first file (in sorted path order) wins; the rest are reported.
            if not index.notes[slug] then
                index.notes[slug] = {
                    path = path,
                    title = note.title or slug,
                    tags = note.tags,
                    study = note.study,
                }
            end

            for _, card in ipairs(note.cards) do
                id_cards[card.id] = id_cards[card.id] or {}
                table.insert(id_cards[card.id], { path = path, line = card.start_line })
                if not index.cards[card.id] then
                    index.cards[card.id] = {
                        note = slug,
                        path = path,
                        type = card.type,
                        start_line = card.start_line,
                        end_line = card.end_line,
                        text = card.text,
                    }
                end
            end

            for _, link in ipairs(note.links) do
                link.from = slug
                link.path = path
                index.links[#index.links + 1] = link
            end
        end
    end

    for slug, where in pairs(slug_files) do
        if #where > 1 then
            for _, w in ipairs(where) do
                add(index, w.path, {
                    code = "duplicate-slug",
                    severity = "error",
                    line = w.line,
                    message = "slug '" .. slug .. "' is used by " .. #where .. " notes",
                })
            end
        end
    end
    for id, where in pairs(id_cards) do
        if #where > 1 then
            for _, w in ipairs(where) do
                add(index, w.path, {
                    code = "duplicate-id",
                    severity = "error",
                    line = w.line,
                    message = "id '" .. id .. "' is used by " .. #where .. " cards",
                })
            end
        end
    end

    for _, link in ipairs(index.links) do
        if link.kind == "ref" and not index.notes[link.to] then
            add(index, link.path, {
                code = "unknown-target",
                severity = "error",
                line = link.line,
                col = link.col,
                end_col = link.end_col,
                message = "no note with slug '" .. link.to .. "'",
            })
        elseif link.kind == "embed" and not index.cards[link.to] then
            add(index, link.path, {
                code = "unknown-id",
                severity = "error",
                line = link.line,
                col = link.col,
                end_col = link.end_col,
                message = "no card with id '" .. link.to .. "'",
            })
        end
    end

    table.sort(index.diagnostics, function(a, b)
        if a.path ~= b.path then
            return a.path < b.path
        end
        if a.line ~= b.line then
            return a.line < b.line
        end
        if (a.col or 0) ~= (b.col or 0) then
            return (a.col or 0) < (b.col or 0)
        end
        return a.code < b.code
    end)

    return index
end

return M
