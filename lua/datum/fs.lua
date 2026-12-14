-- Filesystem adapter for Neovim (see datum.core.index for the contract).

local M = {}

function M.list(dir)
    local entries = {}
    local ok, iter = pcall(vim.fs.dir, dir)
    if not ok then
        return entries
    end
    for name, kind in iter do
        if kind == "link" then
            -- Follow links to files, never links to folders.
            local stat = vim.uv.fs_stat(dir .. "/" .. name)
            kind = (stat and stat.type == "file") and "file" or "other"
        elseif kind ~= "file" and kind ~= "directory" then
            kind = "other"
        end
        entries[#entries + 1] = { name = name, type = kind }
    end
    return entries
end

function M.read(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local content = file:read("*a")
    file:close()
    return content
end

function M.is_dir(path)
    local stat = vim.uv.fs_stat(path)
    return stat ~= nil and stat.type == "directory"
end

return M
