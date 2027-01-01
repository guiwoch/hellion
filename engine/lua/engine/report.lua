-- Tells whoever records this nvim (rec) what happened. Does nothing when nobody does.
return function(source, name, data)
  local chan = vim.g.rec_channel
  if not chan then return end
  if not pcall(vim.rpcnotify, chan, "rec", source, name, data, vim.uv.hrtime()) then vim.g.rec_channel = nil end
end
