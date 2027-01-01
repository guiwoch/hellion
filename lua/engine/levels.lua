-- Which level of the tree is selected in a window: what the cursor's row is in, one further out each time.
-- Knows nodes, no window.
local L = {}
L.__index = L

function L.new() return setmetatable({}, L) end

-- what a row of this node is in, innermost first: all it is under that draws a line beside it
local function around(n)
  local t, p = {}, n.parent
  while p and p.parent do if p.data.guide then t[#t + 1] = p end p = p.parent end
  return t
end
function L:node() return self.at and self.levels[self.at] end
function L:drop() self.at, self.levels, self.from = nil, nil, nil end

-- one further out, from row i, column col of node n. False when there is none.
function L:out(n, i, col)
  if self.at then self.at = math.min(#self.levels, self.at + 1) return true end
  local levels = n and around(n) or {}
  if #levels == 0 then return false end
  self.at, self.levels, self.from = 1, levels, { n = n, i = i, col = col }
  return true
end

-- One further in. Returns false when none is selected; else the nodes inside that must be open to see where that is, and,
-- once out of the last level, the place it began at.
function L:back()
  if not self.at then return false end
  self.at = self.at - 1
  local shut, from = {}, nil
  for k = #self.levels, self.at + 1, -1 do if not self.levels[k].open then shut[#shut + 1] = self.levels[k].id end end
  if self.at == 0 then from = self.from self:drop() end
  return shut, from
end

-- The cursor is at node n now. Selected no more when that is outside. Returns: is the cursor beside the level's line?
function L:moved(n)
  local s = self:node()
  if not s then return false end
  if s.gone then self:drop() return false end
  local p = n
  while p and p ~= s do p = p.parent end
  if not p then self:drop() return false end
  return n ~= s
end

return L
