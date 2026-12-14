-- Parse one note file. No editor or TeX APIs: lines in, plain tables out.
-- Must run on LuaJIT (Neovim) and Lua 5.3 (LuaTeX): see planning.md.

local M = {}

--- Card types the `card` environment accepts.
M.card_types = { recall = true, concept = true }

--- Link types accepted on `\dref` and `\dembed` this phase. Others are
--- parked (see planning.md) and are reported as `bad-link-type`.
M.link_types = { requires = true }

---@class datum.Diagnostic
---@field code string
---@field severity "error"|"warning"|"hint"
---@field line integer
---@field col? integer byte column where the problem starts; nil = the whole line
---@field end_col? integer byte column where it ends (inclusive)
---@field message string
---@field path? string set by the index

---@class datum.ParsedCard
---@field id string
---@field type string
---@field start_line integer
---@field end_line integer
---@field text string content lines exactly as written, joined with "\n"

---@class datum.ParsedLink
---@field kind "ref"|"embed"
---@field to string slug for a ref, card id for an embed
---@field type string|nil nil = untyped
---@field from_card string|nil card the link is written inside, nil = note-level
---@field line integer
---@field col integer byte column of the backslash
---@field end_col integer byte column of the closing brace

---@class datum.ParsedNote
---@field declared string the argument of `\datum{...}`
---@field datum_line integer
---@field title string|nil
---@field tags string[]
---@field study boolean
---@field cards datum.ParsedCard[]
---@field links datum.ParsedLink[]
---@field diagnostics datum.Diagnostic[]

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end
M.trim = trim

--- Split file content into lines. Accepts "\n" and "\r\n" endings.
---@param content string
---@return string[]
function M.split_lines(content)
    local lines = {}
    if content == "" then
        return lines
    end
    for line in (content .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end
    if content:sub(-1) == "\n" then
        lines[#lines] = nil
    end
    return lines
end

--- Remove a TeX comment: everything from the first unescaped `%`.
---@param line string
---@return string
function M.strip_comment(line)
    local pos = 1
    while true do
        local i = line:find("[\\%%]", pos)
        if not i then
            return line
        end
        if line:sub(i, i) == "%" then
            return line:sub(1, i - 1)
        end
        pos = i + 2 -- skip the escaped character
    end
end

--- Slug rule: lowercase letters and digits, words joined by single hyphens.
---@param s string
---@return boolean
function M.is_slug(s)
    return s:match("^[a-z0-9%-]+$") ~= nil
        and not s:find("^%-")
        and not s:find("%-$")
        and not s:find("%-%-")
end

--- Id rule for readers: `d:` and one or more of [0-9a-z].
---@param s string
---@return boolean
function M.is_id(s)
    return s:match("^d:[0-9a-z]+$") ~= nil
end

-- `\begin{card}[type]{id}` on a line of its own. Returns nil if the line is
-- not a card start; otherwise the type and the id (nil if malformed).
local function parse_begin(code)
    local rest = code:match("^%s*\\begin{card}(.*)$")
    if not rest then
        return nil
    end
    local ctype = "recall"
    local opt, after = rest:match("^%s*%[([^%]]*)%](.*)$")
    if opt then
        if trim(opt) ~= "" then
            ctype = trim(opt)
        end
        rest = after
    end
    local id = rest:match("^%s*{([^}]*)}%s*$")
    return { type = ctype, id = id and trim(id) }
end

local function is_end(code)
    return code:match("^%s*\\end{card}%s*$") ~= nil
end

-- Find every `\dref[type]{arg}` and `\dembed[type]{arg}` in a line (with
-- comments already stripped). Appends to `links` and `diags`.
local function scan_links(code, lnum, from_card, links, diags)
    local pos = 1
    while true do
        local s, e, name = code:find("\\(%a+)", pos)
        if not s then
            return
        end
        pos = e + 1
        if name == "dref" or name == "dembed" then
            local p = e + 1
            local ltype
            local _, opt_e, opt = code:find("^%s*%[([^%]]*)%]", p)
            if opt_e then
                ltype = trim(opt)
                p = opt_e + 1
            end
            local _, arg_e, arg = code:find("^%s*{([^}]*)}", p)
            if arg_e then
                if ltype == "" then
                    ltype = nil
                elseif ltype and not M.link_types[ltype] then
                    diags[#diags + 1] = {
                        code = "bad-link-type",
                        severity = "warning",
                        line = lnum,
                        col = s,
                        end_col = arg_e,
                        message = "unknown link type '" .. ltype .. "'; indexed as untyped",
                    }
                    ltype = nil
                end
                links[#links + 1] = {
                    kind = name == "dref" and "ref" or "embed",
                    to = trim(arg),
                    type = ltype,
                    from_card = from_card,
                    line = lnum,
                    col = s,
                    end_col = arg_e,
                }
                pos = arg_e + 1
            end
        end
    end
end

M.scan_links = scan_links

--- Parse one file. Returns nil if it is not a note (no `\datum{...}` line).
---@param lines string[]
---@return datum.ParsedNote|nil
function M.parse_note(lines)
    ---@type datum.ParsedNote
    local note = {
        declared = nil,
        datum_line = nil,
        title = nil,
        tags = {},
        study = false,
        cards = {},
        links = {},
        diagnostics = {},
    }
    local diags = note.diagnostics
    local function diag(code, severity, line, message, col)
        diags[#diags + 1] = { code = code, severity = severity, line = line, col = col, message = message }
    end

    local in_document = false
    local seen_title, seen_tags = false, false
    local open = nil -- the card being read
    local nested = 0 -- depth of erroneous inner cards inside `open`

    for i, raw in ipairs(lines) do
        local code = M.strip_comment(raw)

        -- Metadata lives in the preamble.
        if not in_document then
            local declared = not note.declared and code:match("^%s*\\datum{([^}]*)}%s*$")
            if declared then
                note.declared = trim(declared)
                note.datum_line = i
            end
            local title = not seen_title and code:match("\\title(%b{})")
            if title then
                seen_title = true
                title = trim(title:sub(2, -2))
                note.title = title ~= "" and title or nil
            end
            local tags = not seen_tags and code:match("\\tags(%b{})")
            if tags then
                seen_tags = true
                for tag in tags:sub(2, -2):gmatch("[^,]+") do
                    tag = trim(tag)
                    if tag ~= "" then
                        note.tags[#note.tags + 1] = tag
                        if not M.is_slug(tag) then
                            diag("bad-tag", "warning", i, "tag '" .. tag .. "' breaks the slug rule")
                        end
                    end
                end
            end
            if code:find("\\study%f[^%a]") then
                note.study = true
            end
            if code:find("\\begin{document}", 1, true) then
                in_document = true
            end
        end

        local begin = parse_begin(code)
        if begin then
            if open then
                nested = nested + 1
                open.body[#open.body + 1] = raw
                diag("nested-card", "error", i, "card starts inside another card")
            else
                open = { id = begin.id, type = begin.type, start_line = i, body = {} }
                if not (begin.id and M.is_id(begin.id)) then
                    diag("bad-id", "error", i, "card has no valid id (expected d: followed by [0-9a-z])")
                    open.id = nil
                end
                if not M.card_types[begin.type] then
                    diag("bad-card-type", "error", i, "unknown card type '" .. begin.type .. "'")
                end
            end
        elseif is_end(code) then
            if not open then
                diag("unmatched-end", "error", i, "\\end{card} with no open card")
            elseif nested > 0 then
                nested = nested - 1
                open.body[#open.body + 1] = raw
            else
                if open.id then
                    note.cards[#note.cards + 1] = {
                        id = open.id,
                        type = open.type,
                        start_line = open.start_line,
                        end_line = i,
                        text = table.concat(open.body, "\n"),
                    }
                end
                open = nil
            end
        else
            if open then
                open.body[#open.body + 1] = raw
            end
            scan_links(code, i, open and open.id, note.links, diags)
        end
    end

    if open then
        diag("unclosed-card", "error", open.start_line, "card has no \\end{card}")
        -- The card is not indexed, so its links fall back to the note.
        for _, link in ipairs(note.links) do
            if open.id and link.from_card == open.id and link.line > open.start_line then
                link.from_card = nil
            end
        end
    end

    if not note.declared then
        return nil
    end
    return note
end

return M
