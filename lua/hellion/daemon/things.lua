-- The things of a session as the daemon tells them, kept by its news. Plain data, no window.
local T = {}
T.__index = T

local function clean(v) -- (JSON's null is nothing)
  if v == vim.NIL then return nil end
  if type(v) ~= "table" then return v end
  for k, x in pairs(v) do v[k] = clean(x) end
  return v
end

function T.new() return setmetatable({ n = 0, order = {}, by = {}, changed = {} }, T) end
function T:get(id) return self.by[id] end

-- the answer to a "join"
function T:joined(a)
  if a.things then
    for id in pairs(self.by) do self.changed[id] = true end
    self.order, self.by, self.n = {}, {}, 0
  end
  for _, x in ipairs(a.things or a.news or {}) do self:take(x) end
  self.n = a.n or self.n
  self.epoch = a.epoch or self.epoch
end

-- one piece of news. false: known already. self.changed: the ids that are others than before, until somebody empties it
function T:take(x)
  if x.n then
    if x.n <= self.n then return false end
    self.n = x.n
  end
  local id, t = x.id, self.by[x.id]
  self.changed[id] = true
  if x.remove then
    self.by[id] = nil
    for i, o in ipairs(self.order) do if o == id then table.remove(self.order, i) break end end
    return true
  end
  if not t then
    t = { id = id, thing = x.thing }
    self.by[id] = t
    self.order[#self.order + 1] = id
  end
  if x.grow then
    local old = t[x.grow] or ""
    t[x.grow] = old .. x.text:sub(math.max(1, #old - x.at + 1))
  end
  for k, v in pairs(x.set or {}) do t[k] = clean(v) end
  return true
end

-- each of one kind, in order
function T:each(thing)
  local i = 0
  return function()
    while true do
      i = i + 1
      local id = self.order[i]
      if not id then return end
      if self.by[id].thing == thing then return self.by[id] end
    end
  end
end

return T
