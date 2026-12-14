local M = {}

M.defaults = {
    dir = "~/datum",
    class = "article",
    -- Start the built-in language server for notes (needs Neovim 0.11+).
    lsp = true,
}

M.options = {}

function M.setup(opts)
    M.options = vim.tbl_deep_extend("force", M.defaults, opts or {})
end

return M
