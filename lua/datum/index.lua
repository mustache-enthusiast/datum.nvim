-- The plugin's copy of the index, built by the core library.

local M = {}

---@type datum.Index|nil
M.data = nil
---@type table<string, datum.Note>
M.notes = {}
---@type table<string, datum.Card>
M.cards = {}

M.build = function()
    local root = require("datum.paths").notes_dir()
    M.data = require("datum.core.index").build(root, require("datum.fs"))
    M.notes = M.data.notes
    M.cards = M.data.cards
end

--- Absolute path of a note's file, or nil if there is no such note.
---@param slug string
---@return string|nil
M.note_file = function(slug)
    local note = M.notes[slug]
    return note and (M.data.root .. "/" .. note.path)
end

return M
