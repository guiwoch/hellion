-- The terminal title: the session's name, which terminals and multiplexers
-- show for the tab. nil: "hellion sessions", the launcher.
local events = require("hellion.events")
local M = {}

local cur
function M.set(text)
  text = text and vim.trim((tostring(text):gsub("%s+", " "))) or ""
  if text == "" then text = "hellion sessions" end
  if text == cur then return end
  cur = text
  vim.o.titlestring = (text:gsub("%%", "%%%%"))
  vim.o.title = true
  events.emit("title", text)
end

function M.get() return cur end

return M
