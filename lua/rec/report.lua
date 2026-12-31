-- For a program that wants to be understood: copy this file, or require it.
--
--   local report = require("rec.report")
--   report("engine", "frame", { why = "append", ms = 1.2 })
--
-- When nobody records it does nothing: one lookup.
return function(source, name, data)
  local chan = vim.g.rec_channel
  if not chan then return end
  if not pcall(vim.rpcnotify, chan, "rec", source, name, data, vim.uv.hrtime()) then vim.g.rec_channel = nil end
end
