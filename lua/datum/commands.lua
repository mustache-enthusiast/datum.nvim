local M = {}

M.dir = function()
    local config = require("datum.config")
    print(config.options.dir)
end

M.new = function()
    require("datum.new").run()
end

M.edit = function()
    require("datum.edit").run()
end

M.card = function()
    require("datum.card").run()
end

M.index = function()
    local index = require("datum.index")
    local issued_ids = require("datum.card").issued_ids()
    index.build()
    print(vim.inspect(index.data))
    print(vim.inspect(issued_ids))
end

M.index_nobuild = function()
    local index = require("datum.index")
    local issued_ids = require("datum.card").issued_ids()
    print(vim.inspect(index.data))
    print(vim.inspect(issued_ids))
end

-- Mark the notes folder with .datum/, so compiling a note in any subfolder
-- finds the whole notes folder.
M.init = function()
    local dir = require("datum.paths").notes_dir()
    local marker = dir .. "/" .. require("datum.core.root").marker
    if vim.uv.fs_stat(marker) then
        vim.notify("Datum: " .. dir .. " is already a notes folder")
        return
    end
    vim.fn.mkdir(marker, "p")
    vim.notify("Datum: created " .. marker)
end

M.embed = function()
    require("datum.picker").embed()
end

return M
