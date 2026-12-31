-- Integrations: Hellion with the programs around it, kept out of the core.
-- Each listens to hellion.events; the core never calls one. One loads only
-- where its program is: herdr inside a herdr pane.
local M = {}

function M.load()
  if vim.env.HERDR_ENV == "1" and vim.env.HERDR_PANE_ID and vim.env.HERDR_PANE_ID ~= "" then
    require("hellion.integrations.herdr").setup()
  end
  -- the Herdr app: a herdr-core terminal
  if vim.env.HC_TERMINAL_SOCKET and vim.env.HC_TERMINAL_SOCKET ~= "" then
    require("hellion.integrations.herdr_app").setup()
  end
end

return M
