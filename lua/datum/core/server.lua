-- The datum language server: LSP requests in, LSP results out. No editor
-- APIs and no transport: datum.lsp runs it inside Neovim, and a stdio loop
-- could run the same object as a standalone server later.

local core_index = require("datum.core.index")
local parse = require("datum.core.parse")

local M = {}

M.name = "datum"
M.version = "0.2.0-dev"

-- LSP constants used here.
local severity = { error = 1, warning = 2, information = 3, hint = 4 }
local symbol_kind = { file = 1, string = 15 }
local completion_kind = { keyword = 14, file = 17, reference = 18 }
local errors = { method_not_found = -32601 }

-- URIs -----------------------------------------------------------------------

local function encode(path)
    return (path:gsub("[^A-Za-z0-9%-._~/]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

local function decode(s)
    return (s:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

function M.path_to_uri(path)
    return "file://" .. encode(path)
end

function M.uri_to_path(uri)
    local path = uri:match("^file://(.*)$")
    return path and decode(path)
end

-- Positions ------------------------------------------------------------------
-- The index counts in bytes (1-based columns). LSP counts characters in the
-- negotiated encoding: UTF-8 bytes if the client offers it (Neovim does),
-- otherwise the default, UTF-16 code units.

-- Step over one UTF-8 character at byte i; returns its size in bytes and in
-- UTF-16 units.
local function char_at(s, i)
    local b = s:byte(i)
    if b < 0x80 then
        return 1, 1
    elseif b < 0xE0 then
        return 2, 1
    elseif b < 0xF0 then
        return 3, 1
    end
    return 4, 2
end

-- Number of LSP characters in the first `bytes` bytes of `line`.
local function to_lsp(self, line, bytes)
    if self.encoding == "utf-8" then
        return bytes
    end
    local i, units = 1, 0
    while i <= bytes and i <= #line do
        local size, u = char_at(line, i)
        i, units = i + size, units + u
    end
    return units
end

-- Number of bytes in the first `chars` LSP characters of `line`.
local function to_bytes(self, line, chars)
    if self.encoding == "utf-8" then
        return math.min(chars, #line)
    end
    local i, units = 1, 0
    while i <= #line and units < chars do
        local size, u = char_at(line, i)
        i, units = i + size, units + u
    end
    return i - 1
end

-- Server ---------------------------------------------------------------------

local Server = {}
Server.__index = Server

---@class datum.ServerOpts
---@field root string absolute path of the notes folder
---@field fs datum.Fs
---@field send fun(method: string, params: table) sends a notification to the client

--- Create a server for one notes folder.
---@param opts datum.ServerOpts
function M.new(opts)
    local self = setmetatable({
        root = opts.root,
        fs = opts.fs,
        send = opts.send,
        encoding = "utf-16",
        docs = {}, -- uri -> lines of open documents, as the editor has them
        published = {}, -- uris that currently have diagnostics
        index = nil,
    }, Server)
    self:rebuild()
    return self
end

function Server:rebuild()
    self.index = core_index.build(self.root, self.fs)
    self.slug_of_path = {}
    for slug, note in pairs(self.index.notes) do
        self.slug_of_path[note.path] = slug
    end
end

function Server:uri(rel)
    return M.path_to_uri(self.root .. "/" .. rel)
end

-- Path relative to the root for a uri, or nil if it is outside the root.
function Server:rel(uri)
    local path = M.uri_to_path(uri)
    if path and path:sub(1, #self.root + 1) == self.root .. "/" then
        return path:sub(#self.root + 2)
    end
end

-- Lines of a file: the editor's copy if open, else the file on disk.
function Server:lines(rel)
    local doc = self.docs[self:uri(rel)]
    if doc then
        return doc
    end
    local content = self.fs.read(self.root .. "/" .. rel)
    return content and parse.split_lines(content) or {}
end

-- LSP range on line `lnum` (1-based) from byte column `col` to `end_col`
-- (inclusive); without `col`, the whole line.
function Server:range(rel, lnum, col, end_col, lines)
    lines = lines or self:lines(rel)
    local line = lines[lnum] or ""
    local first, last = 0, to_lsp(self, line, #line)
    if col then
        first = to_lsp(self, line, col - 1)
        last = to_lsp(self, line, end_col or col)
    end
    return {
        start = { line = lnum - 1, character = first },
        ["end"] = { line = lnum - 1, character = last },
    }
end

function Server:location(rel, lnum, col, end_col)
    return { uri = self:uri(rel), range = self:range(rel, lnum, col, end_col) }
end

-- The document's line at an LSP position, and the cursor as a byte offset
-- (bytes before the cursor).
function Server:cursor(params)
    local rel = self:rel(params.textDocument.uri)
    if not rel then
        return nil
    end
    local lnum = params.position.line + 1
    local line = self:lines(rel)[lnum]
    if not line then
        return nil
    end
    return rel, lnum, line, to_bytes(self, line, params.position.character)
end

-- The link under the cursor, if any.
function Server:link_at(params)
    local rel, lnum, line, offset = self:cursor(params)
    if not rel then
        return nil
    end
    local links = {}
    parse.scan_links(parse.strip_comment(line), lnum, nil, links, {})
    for _, link in ipairs(links) do
        if offset + 1 >= link.col and offset + 1 <= link.end_col then
            return link, rel, lnum
        end
    end
    return nil, rel, lnum
end

-- Diagnostics ----------------------------------------------------------------

function Server:publish()
    local by_uri, files = {}, {}
    for _, d in ipairs(self.index.diagnostics) do
        local uri = self:uri(d.path)
        if not by_uri[uri] then
            by_uri[uri] = {}
            files[#files + 1] = uri
        end
        table.insert(by_uri[uri], {
            range = self:range(d.path, d.line, d.col, d.end_col),
            severity = severity[d.severity],
            code = d.code,
            source = M.name,
            message = d.message,
        })
    end
    -- Clear files whose problems are fixed.
    local cleared = {}
    for uri in pairs(self.published) do
        if not by_uri[uri] then
            cleared[#cleared + 1] = uri
        end
    end
    table.sort(cleared)
    for _, uri in ipairs(cleared) do
        self.send("textDocument/publishDiagnostics", { uri = uri, diagnostics = {} })
    end
    table.sort(files)
    self.published = {}
    for _, uri in ipairs(files) do
        self.published[uri] = true
        self.send("textDocument/publishDiagnostics", { uri = uri, diagnostics = by_uri[uri] })
    end
end

-- Requests -------------------------------------------------------------------

local requests = {}

requests["initialize"] = function(self, params)
    local offered = (((params.capabilities or {}).general or {}).positionEncodings) or {}
    for _, enc in ipairs(offered) do
        if enc == "utf-8" then
            self.encoding = "utf-8"
        end
    end
    return {
        capabilities = {
            positionEncoding = self.encoding,
            textDocumentSync = {
                openClose = true,
                change = 1, -- full text on every change
                save = { includeText = false },
            },
            definitionProvider = true,
            referencesProvider = true,
            hoverProvider = true,
            workspaceSymbolProvider = true,
            completionProvider = { triggerCharacters = { "{", "[" } },
        },
        serverInfo = { name = M.name, version = M.version },
    }
end

requests["shutdown"] = function()
    return nil
end

-- Go to the note a \dref names, or the card a \dembed names.
requests["textDocument/definition"] = function(self, params)
    local link = self:link_at(params)
    if not link then
        return nil
    end
    if link.kind == "ref" then
        local note = self.index.notes[link.to]
        return note and self:location(note.path, 1)
    end
    local card = self.index.cards[link.to]
    return card and self:location(card.path, card.start_line)
end

-- Backlinks. On a link: everything else pointing at the same target. Inside a
-- card: its embeds. Elsewhere in a note: links and embeds pointing at it.
requests["textDocument/references"] = function(self, params)
    local link, rel, lnum = self:link_at(params)
    if not rel then
        return nil
    end
    local slug, id
    if link then
        if link.kind == "ref" then
            slug = link.to
        else
            id = link.to
        end
    else
        for card_id, card in pairs(self.index.cards) do
            if card.path == rel and card.start_line <= lnum and lnum <= card.end_line then
                id = card_id
            end
        end
        if not id then
            slug = self.slug_of_path[rel]
        end
    end
    local result = {}
    for _, l in ipairs(self.index.links) do
        local hit
        if id then
            hit = l.kind == "embed" and l.to == id
        elseif slug then
            if l.kind == "ref" then
                hit = l.to == slug
            else
                local card = self.index.cards[l.to]
                hit = card ~= nil and card.note == slug
            end
        end
        if hit then
            result[#result + 1] = self:location(l.path, l.line, l.col, l.end_col)
        end
    end
    return result
end

local function one_line(text)
    return parse.trim(text:gsub("%s+", " "))
end

local function preview(text, max)
    local s = one_line(text)
    if #s > max then
        s = s:sub(1, max - 1):gsub("[\128-\191]*$", ""):gsub("[\192-\255]$", "") .. "…"
    end
    return s
end

requests["textDocument/hover"] = function(self, params)
    local link = self:link_at(params)
    if not link then
        return nil
    end
    local value
    if link.kind == "ref" then
        local note = self.index.notes[link.to]
        if not note then
            return nil
        end
        value = "**" .. note.title .. "**\n\n`" .. note.path .. "`"
    else
        local card = self.index.cards[link.to]
        if not card then
            return nil
        end
        local title = self.index.notes[card.note].title
        value = "**" .. title .. "**, " .. card.type .. " card `" .. link.to .. "`\n\n```latex\n" .. card.text .. "\n```"
    end
    return { contents = { kind = "markdown", value = value } }
end

-- What is being typed: the command (dref/dembed), whether it is the type or
-- the target, and the text typed so far.
local function completion_context(before)
    for _, cmd in ipairs({ "dref", "dembed" }) do
        local typed = before:match("\\" .. cmd .. "%s*{([^{}]*)$")
            or before:match("\\" .. cmd .. "%s*%[[^%]]*%]%s*{([^{}]*)$")
        if typed then
            return cmd, "target", typed
        end
        typed = before:match("\\" .. cmd .. "%s*%[([^%]]*)$")
        if typed then
            return cmd, "type", typed
        end
    end
end

requests["textDocument/completion"] = function(self, params)
    local rel, lnum, line, offset = self:cursor(params)
    if not rel then
        return nil
    end
    local before = line:sub(1, offset)
    if parse.strip_comment(before) ~= before then
        return nil -- inside a comment
    end
    local cmd, what, typed = completion_context(before)
    if not cmd then
        return nil
    end
    local range = {
        start = { line = lnum - 1, character = to_lsp(self, line, offset - #typed) },
        ["end"] = params.position,
    }
    local items = {}
    if what == "type" then
        local types = {}
        for t in pairs(parse.link_types) do
            types[#types + 1] = t
        end
        table.sort(types)
        for _, t in ipairs(types) do
            items[#items + 1] = {
                label = t,
                kind = completion_kind.keyword,
                textEdit = { range = range, newText = t },
            }
        end
    elseif cmd == "dref" then
        for slug, note in pairs(self.index.notes) do
            items[#items + 1] = {
                label = slug,
                kind = completion_kind.file,
                detail = note.title,
                labelDetails = { description = note.title },
                filterText = slug .. " " .. note.title,
                sortText = slug,
                textEdit = { range = range, newText = slug },
            }
        end
    else
        for id, card in pairs(self.index.cards) do
            local title = self.index.notes[card.note].title
            items[#items + 1] = {
                -- People search cards by what they say, not by id.
                label = preview(card.text, 60),
                kind = completion_kind.reference,
                detail = id .. " · " .. title,
                labelDetails = { description = title },
                filterText = one_line(card.text) .. " " .. id .. " " .. title,
                sortText = title .. " " .. id,
                documentation = { kind = "markdown", value = "```latex\n" .. card.text .. "\n```" },
                textEdit = { range = range, newText = id },
            }
        end
    end
    table.sort(items, function(a, b)
        return (a.sortText or a.label) < (b.sortText or b.label)
    end)
    return { isIncomplete = false, items = items }
end

-- Notes and cards, so any symbol picker doubles as a note and card picker.
requests["workspace/symbol"] = function(self, params)
    local query = (params.query or ""):lower()
    local result = {}
    local function add(name, kind, rel, lnum, container)
        if query == "" or name:lower():find(query, 1, true) then
            result[#result + 1] = {
                name = name,
                kind = kind,
                location = self:location(rel, lnum),
                containerName = container,
            }
        end
    end
    for slug, note in pairs(self.index.notes) do
        add(note.title .. " (" .. slug .. ")", symbol_kind.file, note.path, 1)
    end
    for id, card in pairs(self.index.cards) do
        add(preview(card.text, 60) .. " " .. id, symbol_kind.string, card.path, card.start_line, self.index.notes[card.note].title)
    end
    table.sort(result, function(a, b)
        return a.name < b.name
    end)
    return result
end

-- Notifications --------------------------------------------------------------

local notifications = {}

notifications["initialized"] = function(self)
    self:publish()
end

notifications["textDocument/didOpen"] = function(self, params)
    local doc = params.textDocument
    self.docs[doc.uri] = parse.split_lines(doc.text)
    -- A note created since the last build is not indexed yet.
    local rel = self:rel(doc.uri)
    if rel and not self.slug_of_path[rel] then
        self:rebuild()
        self:publish()
    end
end

notifications["textDocument/didChange"] = function(self, params)
    local changes = params.contentChanges
    self.docs[params.textDocument.uri] = parse.split_lines(changes[#changes].text)
end

notifications["textDocument/didClose"] = function(self, params)
    self.docs[params.textDocument.uri] = nil
end

notifications["textDocument/didSave"] = function(self)
    self:rebuild()
    self:publish()
end

--- Handle a request. Returns the result, or nil and an LSP error.
function Server:request(method, params)
    local handler = requests[method]
    if not handler then
        return nil, { code = errors.method_not_found, message = "datum: unsupported method " .. method }
    end
    return handler(self, params or {})
end

--- Handle a notification. Unknown ones are ignored, as LSP requires.
function Server:notify(method, params)
    local handler = notifications[method]
    if handler then
        handler(self, params or {})
    end
end

return M
