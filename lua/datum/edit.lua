local M = {}

M.run = function()
    vim.ui.input({prompt = "Slug: "}, function(input)
        if input == nil or input == "" then
            return
        end
        -- Notes may sit in subfolders, so look the slug up in the index.
        local path = require("datum.index").note_file(input)
        if not path then
            vim.notify("Datum: no note with slug '" .. input .. "'", vim.log.levels.ERROR)
            return
        end
        vim.cmd.edit(path)
    end)
end

return M
