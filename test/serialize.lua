-- Write a table as a stable, readable Lua literal (keys sorted), so expected
-- results can be stored as fixtures and diffed in git.

local M = {}

local function is_array(t)
    local n = 0
    for _ in pairs(t) do
        n = n + 1
    end
    for i = 1, n do
        if t[i] == nil then
            return false
        end
    end
    return true
end

local function key(k)
    if type(k) == "string" and k:match("^[%a_][%w_]*$") then
        return k
    end
    return "[" .. string.format("%q", k) .. "]"
end

local function write(v, indent, out)
    local t = type(v)
    if t == "string" then
        out[#out + 1] = string.format("%q", v):gsub("\\\n", "\\n")
    elseif t == "number" or t == "boolean" or t == "nil" then
        out[#out + 1] = tostring(v)
    elseif t == "table" then
        if next(v) == nil then
            out[#out + 1] = "{}"
            return
        end
        local pad = indent .. "    "
        out[#out + 1] = "{\n"
        if is_array(v) then
            for _, item in ipairs(v) do
                out[#out + 1] = pad
                write(item, pad, out)
                out[#out + 1] = ",\n"
            end
        else
            local keys = {}
            for k in pairs(v) do
                keys[#keys + 1] = k
            end
            table.sort(keys, function(a, b)
                return tostring(a) < tostring(b)
            end)
            for _, k in ipairs(keys) do
                out[#out + 1] = pad .. key(k) .. " = "
                write(v[k], pad, out)
                out[#out + 1] = ",\n"
            end
        end
        out[#out + 1] = indent .. "}"
    else
        error("cannot serialize a " .. t)
    end
end

function M.serialize(v)
    local out = {}
    write(v, "", out)
    return table.concat(out)
end

--- Compare two values; returns nil if equal, else a description of the
--- first difference found.
function M.diff(expected, actual, path)
    path = path or "index"
    if type(expected) ~= type(actual) then
        return path .. ": expected " .. M.serialize(expected) .. ", got " .. M.serialize(actual)
    end
    if type(expected) ~= "table" then
        if expected ~= actual then
            return path .. ": expected " .. M.serialize(expected) .. ", got " .. M.serialize(actual)
        end
        return nil
    end
    local keys = {}
    for k in pairs(expected) do
        keys[k] = true
    end
    for k in pairs(actual) do
        keys[k] = true
    end
    local sorted = {}
    for k in pairs(keys) do
        sorted[#sorted + 1] = k
    end
    table.sort(sorted, function(a, b)
        return tostring(a) < tostring(b)
    end)
    for _, k in ipairs(sorted) do
        local d = M.diff(expected[k], actual[k], path .. "[" .. string.format("%q", k) .. "]")
        if d then
            return d
        end
    end
    return nil
end

return M
