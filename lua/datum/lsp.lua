-- Run datum.core.server inside Neovim: no separate process. Registered with
-- vim.lsp.config, so it behaves like any language server (and the user can
-- override its settings with vim.lsp.config("datum", {...})).

local M = {}

--- The notes folder for a buffer: the nearest folder holding .datum/, or the
--- configured `dir` if the file sits under it. nil means don't attach.
---@param bufnr integer
---@return string|nil
function M.find_root(bufnr)
    local name = vim.api.nvim_buf_get_name(bufnr)
    if name == "" or not name:match("%.tex$") then
        return nil
    end
    local dir = vim.fs.dirname(vim.fs.normalize(vim.fn.fnamemodify(name, ":p")))
    local root = require("datum.core.root").find_root(dir, require("datum.fs"))
    if root then
        return root
    end
    local notes = require("datum.paths").notes_dir()
    if dir == notes or vim.startswith(dir, notes .. "/") then
        return notes
    end
    return nil
end

--- The `cmd` of the client config: returns an RPC client that calls the
--- server directly instead of talking to a process.
---@param dispatchers vim.lsp.rpc.Dispatchers
---@param config vim.lsp.ClientConfig
---@return vim.lsp.rpc.PublicClient
function M.cmd(dispatchers, config)
    local closing = false
    local next_id = 0

    local function report(err)
        vim.notify("datum language server: " .. tostring(err), vim.log.levels.ERROR)
    end

    local server = require("datum.core.server").new({
        root = config.root_dir,
        fs = require("datum.fs"),
        send = function(method, params)
            -- Deliver after the current call returns, as a real server would.
            vim.schedule(function()
                if not closing then
                    dispatchers.notification(method, params)
                end
            end)
        end,
    })

    local function stop()
        if not closing then
            closing = true
            dispatchers.on_exit(0, 0)
        end
    end

    return {
        request = function(method, params, callback, notify_reply_callback)
            if closing then
                return false
            end
            next_id = next_id + 1
            local id = next_id
            local ok, result, err = pcall(server.request, server, method, params)
            if not ok then
                report(result)
                err, result = { code = -32603, message = tostring(result) }, nil
            end
            -- Neovim allows an in-process server to answer synchronously.
            callback(err, result, id)
            if notify_reply_callback then
                notify_reply_callback(id)
            end
            return true, id
        end,
        notify = function(method, params)
            if closing then
                return false
            end
            if method == "exit" then
                stop()
                return true
            end
            local ok, err = pcall(server.notify, server, method, params)
            if not ok then
                report(err)
            end
            return true
        end,
        is_closing = function()
            return closing
        end,
        terminate = stop,
    }
end

function M.setup()
    vim.lsp.config("datum", {
        cmd = M.cmd,
        filetypes = { "tex", "plaintex" },
        root_dir = function(bufnr, on_dir)
            local root = M.find_root(bufnr)
            if root then
                on_dir(root)
            end
        end,
    })
    vim.lsp.enable("datum")
end

return M
