-- What any kind does to one row: cut its colours, and carry it on to the right edge.
local W = require("engine.wrap")
local M = {}

-- the part of spans in bytes a to b, moved so that a is at `off`; added to out
function M.cut(spans, a, b, off, out)
  local n = #out
  for k = 1, #spans, 3 do
    local x, y = spans[k], spans[k + 1]
    if x < b and y > a then
      if x < a then x = a end
      if y > b then y = b end
      out[n + 1], out[n + 2], out[n + 3], n = x - a + off, y - a + off, spans[k + 2], n + 3
    end
  end
  return out
end

-- From where the text ends (a column) to the edge: a band, and at its end the parts of `right`, { text, highlight } each.
-- Added to over, or a new one; nil when there is nothing.
function M.edge(from, edge, band, right, over)
  local at = edge
  for _, p in ipairs(right or {}) do at = at - W.width(p[1]) end
  over = over or {}
  if band and at > from then vim.list_extend(over, { from, (" "):rep(at - from), band }) end
  for _, p in ipairs(right or {}) do
    vim.list_extend(over, { at, p[1], p[2] })
    at = at + W.width(p[1])
  end
  return #over > 0 and over or nil
end

return M
