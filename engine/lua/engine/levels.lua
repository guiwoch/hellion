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
function L:drop() self.at, self.levels, self.from, self.walked = nil, nil, nil, nil end

-- one further out, from row i, column col of node n. False when there is none.
function L:out(n, i, col)
  if self.at then self.at = math.min(#self.levels, self.at + 1) return true end
  local levels = n and around(n) or {}
  if #levels == 0 then return false end
  self.at, self.levels, self.from, self.walked = 1, levels, { n = n, i = i, col = col }, false
  return true
end

-- One further in. Returns false when none is selected; else the nodes inside that must be open to see where that is, and,
-- once out of the last level, the place it began at (only when something was folded or the cursor never moved away).
function L:back()
  if not self.at then return false end
  self.at = self.at - 1
  local shut, from = {}, nil
  for k = #self.levels, self.at + 1, -1 do if not self.levels[k].open then shut[#shut + 1] = self.levels[k].id end end
  if self.at == 0 then
    if not self.walked or #shut > 0 then from = self.from end
    self:drop()
  end
  return shut, from
end

-- The cursor is at node n now (row i). Selected no more when that is outside (or on an open header itself).
-- Recomputes inner levels for n so stepping back in enters where the cursor actually is.
-- Returns: is the cursor beside the level's line?
function L:moved(n, i)
  local s = self:node()
  if not s then return false end
  if s.gone or not n then self:drop() return false end
  if n == s then
    if s.open then self:drop() end
    return false
  end
  for k = 1, self.at - 1 do
    if self.levels[k] == n and not n.open then return true end
  end
  local levels = around(n)
  local at
  for k, p in ipairs(levels) do if p == s then at = k break end end
  if not at then self:drop() return false end
  self.levels, self.at = levels, at
  if self.from and (n ~= self.from.n or (i and i ~= self.from.i)) then self.walked = true end
  return true
end

return L
