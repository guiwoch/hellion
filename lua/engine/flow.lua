-- One content at one width, as rows. Keeps what is laid out, knows which row belongs to
-- which node, and turns what happened into splices: { first, last, lines, margins } on the rows as
-- they were (0-based, last not included), in order; margins: cells before each line. Touches no window.
-- A splice also says with what it happened (act(kind), from outside) and how the rows that leave looked (looks(first, n)).
-- A node not laid out yet takes no rows; work() gets to it.
local blocks, content = require("engine.blocks"), require("engine.content")
local hr, margin, band = vim.uv.hrtime, blocks.margin, bit.band
local F = {}
F.__index = F

function F.new(c, width)
  local f = setmetatable({ content = c, width = width, lay = { [c.root] = { n = 0, sum = 0 } }, idx = {}, todo = {}, queued = setmetatable({}, { __mode = "k" }), acts = setmetatable({}, { __mode = "k" }), fresh = {}, splices = {}, recolour = {}, newest_first = true }, F)
  table.insert(c.listeners, f)
  for _, n in ipairs(c.root.kids) do f:added(n) end
  return f
end
function F:close() for i, l in ipairs(self.content.listeners) do if l == self then table.remove(self.content.listeners, i) return end end end

local function gap(n) return n.data.gap or 0 end
function F:total() return self.lay[self.content.root].sum end
function F:laid(n) return self.lay[n] end
function F:full(n) return n.wait and blocks.layout(n, content.text(n), self.width) or nil end

local function bit_add(t, i, by) local n = t.n while i <= n do t[i] = t[i] + by i = i + band(i, -i) end end
local function bit_sum(t, i) local s = 0 while i > 0 do s = s + t[i] i = i - band(i, -i) end return s end
local function bit_find(t, target)
  if target < 0 then return 1, 0 end
  local i, s, step = 0, 0, t.pow
  while step > 0 do
    local nxt = i + step
    if nxt <= t.n and s + t[nxt] <= target then i, s = nxt, s + t[nxt] end
    step = math.floor(step / 2)
  end
  return i + 1, s
end
local function index(self, p)
  local t = self.idx[p]
  if t then return t end
  local kids, lay, n, pow = p.kids, self.lay, #p.kids, 1
  while pow * 2 <= n do pow = pow * 2 end
  t = { n = n, pow = pow, pos = {} }
  for i = 1, n do t[i] = 0 end
  for i = 1, n do
    local k = kids[i]
    t.pos[k] = i
    local L = lay[k]
    if L and L.sum ~= 0 then bit_add(t, i, L.sum) end
  end
  self.idx[p] = t
  return t
end

local function delta(self, n, by)
  if by == 0 then return end
  while n and n.parent do
    local p = n.parent
    local t, P = self.idx[p], self.lay[p]
    if t then bit_add(t, t.pos[n], by) end
    if P then P.sum = P.sum + by end
    n = p
  end
end
local function grow(self, n, by) local L = self.lay[n] if L then L.sum = L.sum + by end delta(self, n, by) end

-- where the node begins, its gap included
function F:row(n)
  local at, lay = 0, self.lay
  while n.parent do
    local p = n.parent
    if p.parent then at = at + lay[p].n + lay[p].above end
    local t = index(self, p)
    at = at + bit_sum(t, t.pos[n] - 1)
    n = p
  end
  return at
end

-- its first own row
function F:first(n) return self:row(n) + self.lay[n].above end

local function each(self, n, base, a, b, fn)
  local L = self.lay[n]
  if n.parent then
    local own = L.above + L.n
    for r = math.max(a, base), math.min(b, base + own) - 1 do fn(n, r - base - L.above + 1, r) end
    base = base + own
  end
  if not n.open then return end
  local t = index(self, n)
  local i, pre = bit_find(t, a - base)
  base = base + pre
  local kids = n.kids
  for j = i, #kids do
    if base >= b then return end
    local k = kids[j]
    local K = self.lay[k]
    if K then
      if base + K.sum > a then each(self, k, base, a, b, fn) end
      base = base + K.sum
    end
  end
end
-- fn(node, i, row) for rows a to b-1; i counts the node's own rows, < 1 in its gap
function F:each(a, b, fn) each(self, self.content.root, 0, a, b, fn) end
function F:at(row)
  local n, i
  self:each(row, row + 1, function(x, k) n, i = x, k end)
  return n, i
end

-- rows to put in the window. An empty one with a margin holds a space: else nvim shows its cursor before the margin.
local function rows() return { lines = {}, margins = {} } end
local function add(t, line, margin)
  local n = #t.lines + 1
  t.lines[n], t.margins[n] = line == "" and margin > 0 and " " or line, margin
end
local function put(self, a, b, t, act, looks) self.splices[#self.splices + 1] = { a, b, t and t.lines or {}, t and t.margins or {}, act, looks } end
local function act(self, kind) return self.act and self.act(kind) end

local function forget(self, n)
  self.lay[n], self.idx[n] = nil, nil
  for _, k in ipairs(n.kids) do if self.lay[k] then forget(self, k) end end
end
local function queue(self, n)
  if not self.queued[n] then self.queued[n], self.todo[#self.todo + 1] = true, n end
end

local function lay_out(self, n)
  local L = blocks.layout(n, content.shown(n), self.width)
  L.above = gap(n)
  return L
end

local function gather(self, n, t, till)
  self.acts[n] = nil
  local L = lay_out(self, n)
  self.lay[n] = L
  L.sum = L.n + L.above
  for _ = 1, L.above do add(t, "", n.indent) end
  for i = 1, L.n do add(t, L.text[i], margin(L, i)) end
  if n.open then
    local late
    for i, k in ipairs(n.kids) do
      if not k.hidden then
        if hr() > till then late = i break end
        if self.acts[k] and self.acts[k] ~= t.act then queue(self, k) -- (it comes in a way of its own)
        else
          gather(self, k, t, till)
          L.sum = L.sum + self.lay[k].sum
        end
      end
    end
    if late then for i = #n.kids, late, -1 do queue(self, n.kids[i]) self.acts[n.kids[i]] = self.acts[n.kids[i]] or t.act end end
  end
end

-- rows from i on were `was` (up to `old`), laid out as O; write only what differs
local function redo(self, n, i, old, was, O, how, looks)
  local L = self.lay[n]
  local now, a, x, y = L.text, i, old, L.n
  local function same(j, k) return was[j] == now[k] and margin(O, j) == margin(L, k) end
  while a <= x and a <= y and same(a, a) do a = a + 1 end
  while x >= a and y >= a and same(x, y) do x, y = x - 1, y - 1 end
  local base = self:row(n) + L.above
  if L.n ~= old then grow(self, n, L.n - old) end
  if a <= x or a <= y then
    local t = rows()
    for k = a, y do add(t, now[k], margin(L, k)) end
    put(self, base + a - 1, base + x, t, how, looks and vim.list_slice(looks, a, x))
  end
  if i <= L.n then self.recolour[#self.recolour + 1] = { n, i } end
  return a
end

local function relay(self, n)
  local L = self.lay[n]
  local new, how = lay_out(self, n), act(self, "change")
  local looks = how and self.looks(self:first(n), L.n)
  if new.above ~= L.above or new.above > 0 and new.indent ~= L.indent then
    local at, t = self:row(n), rows()
    for _ = 1, new.above do add(t, "", new.indent) end
    put(self, at, at + L.above, t)
    grow(self, n, new.above - L.above)
  end
  new.sum, self.lay[n] = L.sum, new
  redo(self, n, 1, L.n, L.text, L, how, looks)
  if self.on_relay then self.on_relay(n, L) end
end

-- what content tells ---------------------------------------------------------------

function F:added(n)
  self.fresh[#self.fresh + 1], self.acts[n] = n, act(self, "rows")
  local t = self.idx[n.parent]
  if not t then return end
  if n.parent.kids[t.n + 1] ~= n then self.idx[n.parent] = nil return end
  local i = t.n + 1
  t.n, t.pos[n] = i, i
  if t.pow * 2 <= i then t.pow = t.pow * 2 end
  t[i] = bit_sum(t, i - 1) - bit_sum(t, i - band(i, -i))
end

function F:removing(n)
  local L = self.lay[n]
  if not L then self.idx[n.parent] = nil return end
  local at, how = self:row(n), act(self, "rows")
  local looks = how and self.looks(at, L.sum)
  delta(self, n, -L.sum)
  self.idx[n.parent] = nil
  if L.sum > 0 then put(self, at, at + L.sum, nil, how, looks) end
  forget(self, n)
end

function F:grew(n, text)
  local L = self.lay[n]
  if not L then return end
  local kind = blocks.kinds[n.kind]
  if type(kind) ~= "table" or L.failed then return relay(self, n) end
  local was, old_lead, old = {}, L.lead and {}, L.n
  for i = L.done + 1, old do was[i] = L.text[i] if old_lead then old_lead[i] = L.lead[i] end end
  local ok, from = pcall(kind.feed, L, text)
  if not ok then L.n = old return relay(self, n) end
  local a = redo(self, n, from, old, was, { indent = L.indent, lead = old_lead })
  if L.recolour then self.recolour[#self.recolour + 1] = { n, L.recolour } end
  if self.on_grew then self.on_grew(n, a, was[a] or "") end
end

function F:changed(n) if self.lay[n] then relay(self, n) end end

function F:folded(n)
  local L = self.lay[n]
  if not L then return end
  local how = act(self, "rows")
  if n.open then
    for i = #n.kids, 1, -1 do queue(self, n.kids[i]) self.acts[n.kids[i]] = how end
    return
  end
  local own = L.n + L.above
  local at, gone = self:row(n) + own, L.sum - own
  if gone > 0 then
    local looks = how and self.looks(at, gone)
    grow(self, n, -gone)
    put(self, at, at + gone, nil, how, looks)
  end
  self.idx[n] = nil
  for _, k in ipairs(n.kids) do if self.lay[k] then forget(self, k) end end
end

-- lays out what is waiting for it, for so many ns. True when nothing waits any more.
function F:work(ns)
  local new, todo = self.fresh, self.todo
  if #new > 0 then
    self.fresh = {}
    for i = 1, #new do queue(self, self.newest_first and new[i] or new[#new + 1 - i]) end
  end
  if #todo == 0 then return true end
  local from = hr()
  local till = from + ns
  repeat
    local n = table.remove(todo)
    self.queued[n] = nil
    local L, P = self.lay[n], n.parent and self.lay[n.parent]
    if n.gone or n.hidden then -- (nothing to show)
    elseif L then
      -- (changing rows costs the window about twice what adding them does)
      if L.w ~= self.width then relay(self, n) till = math.min(till, from + ns / 3) end
    elseif P and n.parent.open then
      local at, t = self:row(n), rows()
      t.act = self.acts[n]
      gather(self, n, t, till)
      delta(self, n, self.lay[n].sum)
      if #t.lines > 0 then put(self, at, at, t, t.act) end
    end
  until #todo == 0 or hr() > till
  return #todo == 0
end

-- another width: rows a to b at once, the others by work(). Old rows stay until then.
function F:resize(width, a, b)
  self.width = width
  local n, i = self:at(a)
  for _ = 1, 100 do
    local seen, some = {}, {}
    self:each(a, b, function(x) if not seen[x] and self.lay[x].w ~= width then seen[x] = true some[#some + 1] = x end end)
    if #some == 0 then break end
    for _, x in ipairs(some) do relay(self, x) end
    local h = b - a
    if self.newest_first then a = math.max(0, self:total() - h)
    elseif n then a = math.max(0, self:row(n) + self.lay[n].above + math.max(1 - self.lay[n].above, math.min(i, self.lay[n].n)) - 1) end
    b = a + h
  end
  local function walk(x)
    for _, k in ipairs(x.kids) do
      local L = self.lay[k]
      if L then
        if L.w ~= width then queue(self, k) end
        walk(k)
      end
    end
  end
  walk(self.content.root)
end

-- what happened since the last call
function F:take()
  local s, r = self.splices, self.recolour
  self.splices, self.recolour = {}, {}
  return s, r
end

return F
