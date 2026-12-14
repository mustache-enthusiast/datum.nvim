-- Filesystem adapter for LuaTeX and texlua, which ship LuaFileSystem as `lfs`.
-- Neovim uses datum.fs instead.

local lfs = lfs or require("lfs") -- luacheck: ignore

local M = {}

function M.list(dir)
    local entries = {}
    local ok, iter, state = pcall(lfs.dir, dir)
    if not ok then
        return entries
    end
    for name in iter, state do
        if name ~= "." and name ~= ".." then
            local path = dir .. "/" .. name
            local mode = lfs.symlinkattributes(path, "mode")
            local kind = "other"
            if mode == "link" then
                -- Follow links to files, never links to folders.
                if lfs.attributes(path, "mode") == "file" then
                    kind = "file"
                end
            elseif mode == "file" or mode == "directory" then
                kind = mode
            end
            entries[#entries + 1] = { name = name, type = kind }
        end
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
    return lfs.attributes(path, "mode") == "directory"
end

return M
