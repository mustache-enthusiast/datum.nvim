-- Find the notes folder: the nearest folder holding `.datum/`, walking up the
-- way git finds `.git/`. Nothing above it is ever read.

local M = {}

M.marker = ".datum"

--- Walk up from `start` (an absolute folder path) to the notes folder.
---@param start string
---@param fs datum.Fs
---@return string|nil root nil if no folder up to `/` holds the marker
function M.find_root(start, fs)
    assert(start:sub(1, 1) == "/", "datum.core.root: start must be an absolute path")
    local dir = start:gsub("/+$", "")
    if dir == "" then
        dir = "/"
    end
    while true do
        local marker = (dir == "/" and "" or dir) .. "/" .. M.marker
        if fs.is_dir(marker) then
            return dir
        end
        if dir == "/" then
            return nil
        end
        dir = dir:match("^(.*)/[^/]*$")
        if dir == "" then
            dir = "/"
        end
    end
end

return M
