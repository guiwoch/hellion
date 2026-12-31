-- The tints running in one flow: which rows are being coloured over time, and how far along.
local motion = require("engine.motion")
local T = {}
T.__index = T

function T.new(flow) return setmetatable({ flow = flow, of = {}, now = 0 }, T) end
function T:forget(n) self.of[n] = nil end

-- the node has other text from this row on, where `was` stood before
function T:grew(n, row, was)
  local name = n.data.motion
  if name == nil then name = motion.when.grow end
  local tint = name and motion.tints[name]
  if not tint then return end
  local now, col = self.flow:laid(n).text[row] or "", 0
  while col < #was and was:byte(col + 1) == now:byte(col + 1) do col = col + 1 end
  while col > 0 and (now:byte(col + 1) or 0) >= 0x80 and (now:byte(col + 1) or 0) < 0xC0 do col = col - 1 end
  local t = self.of[n] or {}
  self.of[n] = t
  -- what was newer than this place has been written again
  while #t > 0 and (t[#t].row > row or t[#t].row == row and t[#t].col >= col) do table.remove(t) end
  t[#t + 1] = { row = row, col = col, tint = tint, from = self.now }
end

-- to this time. Returns the rows to colour again as { { first, last } }, and if any tint is left.
function T:tick(now)
  local out, left = {}, false
  self.now = now
  for n, t in pairs(self.of) do
    local L = self.flow:laid(n)
    if not L then self.of[n] = nil
    else
      local first = math.huge
      for _, f in ipairs(t) do
        local p = math.min(1, (now - f.from) / f.tint.ms)
        if p ~= f.p then first = math.min(first, f.row) end
        f.p = p
      end
      while t[1] and t[1].p >= 1 do table.remove(t, 1) end
      if #t == 0 then self.of[n] = nil else left = true end
      if first < math.huge then
        local base = self.flow:first(n)
        out[#out + 1] = { base + first - 1, base + L.n }
      end
    end
  end
  return out, left
end

-- for a row of a node: { from, to, highlight, … }; to = -1: its end. nil when nothing runs there.
function T:spans(n, i)
  local t = self.of[n]
  if not t then return nil end
  local out, row, col = nil, math.huge, 0 -- newest last; each reaches to where the next begins
  for k = #t, 1, -1 do
    local f = t[k]
    if i >= f.row and (i < row or i == row and col > 0) then
      out = out or {}
      vim.list_extend(out, { i == f.row and f.col or 0, i == row and col or -1, f.tint.at(f.p or 0) })
    end
    row, col = f.row, f.col
  end
  return out
end
return T
